import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../ui/app_ui.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants.dart';
import '../AppColors.dart';
import '../Database/db_helper.dart';
import '../Repositories/LoginRepositories/login_repository.dart';
import '../../Services/remote_config_service.dart';

/// Auto-formats company code input as: XX-XXX-XXX-...
/// e.g. PK-PUN-SKT-MX04
class CompanyCodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue,
      TextEditingValue newValue,
      ) {
    // Detect if user is deleting (backspace)
    final isDeleting = newValue.text.length < oldValue.text.length;

    // Strip dashes + spaces, force uppercase
    final rawText = newValue.text
        .replaceAll('-', '')
        .replaceAll(' ', '')
        .toUpperCase();

    // Rebuild with auto dashes at positions 2, 5, 8 in raw text
    // Result pattern: XX-XXX-XXX-...
    final buffer = StringBuffer();
    for (int i = 0; i < rawText.length; i++) {
      if (i == 2 || i == 5 || i == 8) {
        buffer.write('-');
      }
      buffer.write(rawText[i]);
    }

    // Auto-append trailing dash right after boundary (only while typing, not deleting)
    if (!isDeleting &&
        (rawText.length == 2 || rawText.length == 5 || rawText.length == 8)) {
      buffer.write('-');
    }

    final formattedText = buffer.toString();

    return TextEditingValue(
      text: formattedText,
      selection: TextSelection.collapsed(offset: formattedText.length),
    );
  }
}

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
      final result = results.isNotEmpty ? results.first : ConnectivityResult.none;
      if (mounted) {
        setState(() => isOffline = result == ConnectivityResult.none);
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

  Future<bool> _hasInternet() async {
    try {
      final result = await InternetAddress.lookup('google.com')
          .timeout(const Duration(seconds: 5));
      return result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _showSnackBar(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: isError ? AppColors.error : AppColors.primary,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
        duration: const Duration(seconds: 3),
      ),
    );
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
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      isLoading = true;
      isButtonDisabled = true;
      errorMessage = null;
    });

    if (!await _hasInternet()) {
      _showSnackBar('No internet connection. Please check your network.', isError: true);
      _resetLoadingState();
      return;
    }

    try {
      final companyCode = companyCodeController.text.trim().toUpperCase();

      if (companyCode.isEmpty) {
        throw Exception('Please enter a valid company code');
      }

      // ✅ UPDATED: Using Remote Config for company validation URL
      final companyApiUrl = RemoteConfigService.getCompanyValidationUrl(companyCode);
      debugPrint('🔍 Validating company: $companyCode | URL: $companyApiUrl');

      final companyResponse = await http
          .get(Uri.parse(companyApiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (companyResponse.statusCode != 200) {
        throw Exception('Server unreachable. Please try again later.');
      }

      final Map<String, dynamic> companyData = json.decode(companyResponse.body);
      final List<dynamic> companies = companyData['items'] ?? [];

      final company = companies.firstWhere(
            (c) => (c['company_code']?.toString().toUpperCase() ?? '') == companyCode,
        orElse: () => null,
      );

      if (company == null) {
        throw Exception('Company code "$companyCode" not found.');
      }

      // Save company data
      final prefs = await SharedPreferences.getInstance();
      final String companyName = company['company_name'] ?? 'Unknown';
      final String workspaceName = company['workspace_name'] ?? 'gps_workforce';

      await prefs.setString(prefCompanyCode, companyCode);
      await prefs.setString(prefCompanyName, companyName);
      await prefs.setString(prefWorkspaceName, workspaceName);
      await prefs.setString('company_api_url', companyApiUrl);
      // ✅ UPDATED: Using Remote Config for login API URL
      await prefs.setString('login_api_url', RemoteConfigService.getLoginApiUrl(companyCode));

      DBHelper.setCompanyCode(companyCode);

      debugPrint('✅ Company validated: $companyName ($companyCode)');

      // Pre-fetch employees
      final loginRepository = Get.find<LoginRepository>();
      await loginRepository.fetchAndCacheEmployeesForCompany(companyCode);

      _showSnackBar('Welcome to $companyName!');
      await Future.delayed(const Duration(milliseconds: 700));
      if (mounted) Get.toNamed('/permissions');

    } catch (e) {
      final errorMsg = e.toString().replaceAll('Exception: ', '');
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

    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: AppColors.surface,
      body: Column(
        children: [
          AppBanner(
            eyebrow: 'Step 1 of 2 · Company',
            title: 'Find your workspace',
            subtitle: 'Enter the code from your administrator',
            leading: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 34, height: 34,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Image.asset('assets/images/applogo.png', fit: BoxFit.contain),
              ),
              const SizedBox(width: 8),
              const Text('GPS Workforce Monitor',
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
            ]),
          ),
          Expanded(
            child: Transform.translate(
              offset: const Offset(0, -36),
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
                                    Text(
                                      'Company code',
                                      style: TextStyle(
                                        fontSize: isSmallScreen ? 21 : 24,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      'Enter the unique code provided by your company',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: AppColors.textSecondary.withOpacity(0.85),
                                        height: 1.4,
                                      ),
                                    ),
                                    const SizedBox(height: 32),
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
                                        fillColor: const Color(0xFFF4F6F5),
                                        prefixIcon: const Icon(
                                          Icons.business_rounded,
                                          color: AppColors.cyan,
                                        ),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: BorderSide(
                                            color: AppColors.divider,
                                            width: 1.3,
                                          ),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: BorderSide(
                                            color: AppColors.divider,
                                            width: 1.3,
                                          ),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: const BorderSide(
                                            color: AppColors.cyan,
                                            width: 2.2,
                                          ),
                                        ),
                                        errorBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: const BorderSide(
                                            color: AppColors.error,
                                            width: 1.8,
                                          ),
                                        ),
                                        errorText: errorMessage,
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
                                    const SizedBox(height: 40),
                                    SizedBox(
                                      width: double.infinity,
                                      height: 56,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: isOffline
                                              ? null
                                              : AppColors.brandGradient,
                                          color: isOffline
                                              ? const Color(0xFFE1E9FB)
                                              : null,
                                          borderRadius: BorderRadius.circular(16),
                                          boxShadow: isOffline
                                              ? []
                                              : [
                                            BoxShadow(
                                              color: AppColors.cyan.withOpacity(0.45),
                                              blurRadius: 20,
                                              offset: const Offset(0, 8),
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
                                                : Colors.white,
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(16),
                                            ),
                                          ),
                                          child: isLoading
                                              ? const SizedBox(
                                            width: 24,
                                            height: 24,
                                            child: CircularProgressIndicator(
                                              color: Colors.white,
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
                        const SizedBox(height: 12),
                        const AppInfoBanner(
                          icon: Icons.info_outline_rounded,
                          tone: InfoTone.success,
                          message: 'Your company code links this app to your organization’s attendance policies and work sites.',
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
    );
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


