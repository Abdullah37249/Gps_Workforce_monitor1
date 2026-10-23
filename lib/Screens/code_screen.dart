import 'SelfService/self_service_ui.dart' show errorText;
import '../Services/wf_company_demo.dart';
import '../Services/wf_saved_login.dart';
import '../Services/wf_company_logo.dart';
import '../Services/wf_privacy.dart';
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants.dart';
import '../AppColors.dart';
import '../ui/auth_flow.dart';
import '../Database/db_helper.dart';
import '../Services/wf_company_check.dart';

import '../ui/app_toast.dart';
import 'login_screen.dart';
/// Company code input: upper-case, no spaces, no automatic dashes.
class CompanyCodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue,
      TextEditingValue newValue,
      ) {
    // Upper-case only, no spaces. No automatic dashes: the code is sent
    // exactly as typed (e.g. METAX1).
    final text = newValue.text.replaceAll(' ', '').toUpperCase();
    final removed = newValue.text.length - text.length;
    final offset = (newValue.selection.baseOffset - removed).clamp(0, text.length).toInt();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
  }
}

/// D-147 (email sign-in): the app's first screen when signed out — no company-code step any more.
/// The three permission screens when something is not allowed yet, then the email sign-in.
class SignInStart extends StatefulWidget {
  const SignInStart({super.key});

  @override
  State<SignInStart> createState() => _SignInStartState();
}

class _SignInStartState extends State<SignInStart> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool allGranted = false;
      try {
        allGranted = await Permission.location.isGranted &&
            await Permission.camera.isGranted &&
            await Permission.notification.isGranted;
      } catch (_) {}
      if (!mounted) return;
      allGranted ? Get.offAllNamed(routeLogin) : Get.offAllNamed(routePermissions);
    });
  }

  @override
  Widget build(BuildContext context) => const AuthBackdrop(child: SizedBox.expand());
}

/// D-147: the company-code step of the OLD-ID sign-in (legacy window), opened from the
/// "Use old ID" link on the email sign-in screen.
class CodeScreen extends StatefulWidget {
  const CodeScreen({super.key});

  @override
  State<CodeScreen> createState() => _CodeScreenState();
}

class _CodeScreenState extends State<CodeScreen>
    with SingleTickerProviderStateMixin {
  late final TextEditingController companyCodeController;
  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  final _formKey = GlobalKey<FormState>();
  bool isLoading = false;
  bool isButtonDisabled = false;
  String? errorMessage;

  StreamSubscription<List<ConnectivityResult>>? connectivitySubscription;
  bool isOffline = false;

  @override
  void initState() {
    super.initState();
    companyCodeController = TextEditingController();

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.1),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeOutCubic,
    ));

    _animationController.forward();
    _loadSavedCompanyCode();

    connectivitySubscription = Connectivity()
        .onConnectivityChanged
        .listen((results) {
      if (mounted) {
        setState(() => isOffline = !results.any((r) => r != ConnectivityResult.none));   // v10.5: any connection counts
      }
    });
  }

  Future<void> _loadSavedCompanyCode() async {
    final prefs = await SharedPreferences.getInstance();
    final savedCode = prefs.getString(prefCompanyCode);
    if (savedCode != null && savedCode.isNotEmpty) {
      companyCodeController.text = savedCode;
    }
  }

  @override
  void dispose() {
    companyCodeController.dispose();
    connectivitySubscription?.cancel();
    _animationController.dispose();
    super.dispose();
  }

  void _showSnackBar(String message, {bool isError = false}) {
    AppToast.show(message, tone: isError ? ToastTone.error : null);
  }

  void _resetLoadingState() {
    if (mounted) {
      setState(() {
        isLoading = false;
        isButtonDisabled = false;
      });
    }
  }

  Future<void> _validateCompanyCode() async {
    if (isLoading) return;   // v10.12 (P1 feedback): duplicate-tap guard
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      isLoading = true;
      isButtonDisabled = true;
      errorMessage = null;
    });

    // v10.12 (P1 feedback): the shared online-only gate (popup) instead of a toast.
    if (!await OnlineGate.require(context)) {
      _resetLoadingState();
      return;
    }

    try {
      final companyCode = companyCodeController.text.trim().toUpperCase();

      if (companyCode.isEmpty) {
        throw const CompanyCodeError('Please enter a valid company code');
      }

      debugPrint('🔍 Validating company: $companyCode');

      // POST /company { "companyCode": ... } (Mobile API v1 §4.1)
      if (!mounted) return;
      final result = await WfWait.run(context, () => WfCompanyCheck.check(companyCode), what: WfWait.connecting);
      if (!result.ok) {
        throw CompanyCodeError(result.message);
      }
      final Map<String, dynamic> company = result.company!;

      // Save company data
      final prefs = await SharedPreferences.getInstance();
      final String companyName = company['name']?.toString() ?? 'Unknown';
      const String workspaceName = 'gps_workforce';

      await WfSavedLogin.companyChosen(companyCode);   // v10.10: no sign-in carried over from another company
      await prefs.setBool(LoginScreen.kOldIdMode, true);   // D-147: the sign-in screen asks for the old ID
      await prefs.setString(prefCompanyCode, companyCode);
      await prefs.setString('company_code', companyCode);   // read by older screens / services
      await prefs.setString(prefCompanyName, companyName);
      await WfCompanyLogo.noteCompany(company, companyCode);   // 16 Oct: logo on the sign-in screen
      await WfCompanyDemo.set(WfCompanyDemo.demoOf(company) ?? false);   // §33: kept with the company
      await WfPrivacy.note(company);   // Phase 0: the privacy-policy link (when Work-Force sends one)
      await prefs.setString(prefWorkspaceName, workspaceName);

      DBHelper.setCompanyCode(companyCode);

      debugPrint('✅ Company validated: $companyName ($companyCode)');

      // v10.5: no employee list is downloaded any more (the server checks the sign-in)

      _showSnackBar('Welcome to $companyName!');
      await Future.delayed(const Duration(milliseconds: 700));
      // Skip the three permission screens when location, camera and notifications
      // are all allowed already (e.g. after "Switch company"); otherwise as before.
      final bool allGranted = await Permission.location.isGranted &&
          await Permission.camera.isGranted &&
          await Permission.notification.isGranted;
      if (!mounted) return;
      if (allGranted) {
        Get.offAllNamed('/login');
      } else {
        Get.toNamed('/permissions');
      }

    } catch (e) {
      // Audit (core): only our own messages are shown as is; anything else in plain words
      final errorMsg = e is CompanyCodeError ? e.message : errorText(e);
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() => errorMessage = errorMsg);
      _showSnackBar(errorMsg, isError: true);
    } finally {
      _resetLoadingState();
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isSmallScreen = size.height < 680;

    return AuthBackdrop(
      child: Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          const AuthHero(
            stepIndex: 0,
            title: 'Find your workspace',
            subtitle: 'Enter your company code from HR, e.g. METAX1',   // D-147; 23 Oct: old Oracle IDs are not sign-in keys (server)
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: AuthHero.gap),
              child: FadeTransition(
                opacity: _fadeAnimation,
                child: SlideTransition(
                  position: _slideAnimation,
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 60),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AppCard(
                          lifted: true,
                          padding: EdgeInsets.fromLTRB(20, isSmallScreen ? 18 : 22, 20, 22),
                          child: Form(
                                key: _formKey,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _buildLabel('COMPANY CODE'),
                                    const SizedBox(height: 8),
                                    TextFormField(
                                      controller: companyCodeController,
                                      textCapitalization: TextCapitalization.characters,
                                      inputFormatters: [CompanyCodeFormatter()],
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 2.5,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: 'e.g. ACME2024',
                                        hintStyle: TextStyle(
                                          color: AppColors.textSecondary.withOpacity(0.5),
                                          letterSpacing: 1,
                                        ),
                                        filled: true,
                                        fillColor: AppColors.inputFill,
                                        prefixIcon: Icon(
                                          Icons.business_rounded,
                                          color: AppColors.cyan,
                                        ),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(16),
                                          borderSide: BorderSide(
                                            color: AppColors.divider,
                                            width: 1.3,
                                          ),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(16),
                                          borderSide: BorderSide(
                                            color: AppColors.divider,
                                            width: 1.3,
                                          ),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(16),
                                          borderSide: BorderSide(
                                            color: AppColors.cyan,
                                            width: 2.2,
                                          ),
                                        ),
                                        errorBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(16),
                                          borderSide: BorderSide(
                                            color: AppColors.error,
                                            width: 1.8,
                                          ),
                                        ),
                                        errorText: errorMessage,
                                        errorMaxLines: 3,
                                        contentPadding: const EdgeInsets.symmetric(
                                          horizontal: 18,
                                          vertical: 18,
                                        ),
                                      ),
                                      validator: (value) =>
                                      (value == null || value.trim().isEmpty)
                                          ? 'Company code is required'
                                          : null,
                                    ),
                                    const SizedBox(height: 22),
                                    SizedBox(
                                      width: double.infinity,
                                      height: 56,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: isOffline
                                              ? null
                                              : AppColors.brandGradient,
                                          color: isOffline
                                              ? AppColors.neutralBg
                                              : null,
                                          borderRadius: BorderRadius.circular(999),
                                          boxShadow: isOffline
                                              ? []
                                              : [
                                            BoxShadow(
                                              color: AppColors.bannerEnd.withOpacity(0.40),
                                              blurRadius: 22,
                                              spreadRadius: -8,
                                              offset: const Offset(0, 10),
                                            ),
                                          ],
                                        ),
                                        child: ElevatedButton(
                                          onPressed: (isButtonDisabled || isOffline)
                                              ? null
                                              : _validateCompanyCode,
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: Colors.transparent,
                                            shadowColor: Colors.transparent,
                                            foregroundColor: isOffline
                                                ? AppColors.textSecondary
                                                : AppColors.textOnDark,
                                            shape: const StadiumBorder(),
                                          ),
                                          child: isLoading
                                              ? const SizedBox(
                                            width: 24,
                                            height: 24,
                                            child: CircularProgressIndicator(
                                              color: AppColors.textOnDark,
                                              strokeWidth: 2.8,
                                            ),
                                          )
                                              : Row(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Text(
                                                isOffline ? 'Offline Mode' : 'Continue',
                                                style: const TextStyle(
                                                  fontSize: 17,
                                                  fontWeight: FontWeight.w700,
                                                  letterSpacing: 0.4,
                                                ),
                                              ),
                                              if (!isOffline) ...[
                                                const SizedBox(width: 10),
                                                const Icon(Icons.arrow_forward_rounded, size: 20),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 20),
                                    Center(
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.lock_outline_rounded,
                                            size: 14,
                                            color: AppColors.textSecondary.withOpacity(0.6),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            'Secured, encrypted connection',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: AppColors.textSecondary.withOpacity(0.6),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                        ),
                        if (isOffline) ...[
                          const SizedBox(height: 12),
                          const AppInfoBanner(
                            icon: Icons.wifi_off_rounded,
                            tone: InfoTone.info,
                            message: 'No internet connection. Connect to Wi-Fi or mobile data to verify.',
                          ),
                        ],
                        const SizedBox(height: 8),
                        // D-147: back to the email sign-in
                        Center(
                          child: TextButton(
                            onPressed: () async {
                              try { (await SharedPreferences.getInstance()).remove(LoginScreen.kOldIdMode); } catch (_) {}
                              Get.offAllNamed(routeLogin);
                            },
                            child: const Text('Use email instead', textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textOnDark)),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            'Your company code links this app to your organization’s attendance policies and work sites.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, height: 1.5, color: AppColors.textOnDark.withOpacity(0.7)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ));
  }

  Widget _buildLabel(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        color: AppColors.textSecondary.withOpacity(0.85),
        letterSpacing: 1.5,
      ),
    );
  }
}



/// Audit (core): a message written for the user by the company check.
class CompanyCodeError implements Exception {
  final String message;
  const CompanyCodeError(this.message);
  @override
  String toString() => message;
}
