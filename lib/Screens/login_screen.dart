import 'package:flutter/material.dart';
import '../ui/app_ui.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../Services/biometric_service.dart';
import '../../ViewModels/login_view_model.dart';
import '../../constants.dart';
import '../AppColors.dart';
import '../ui/auth_flow.dart';
import 'location_consent_dialog.dart';
import 'package:flutter/services.dart';
import '../Services/wf_auth.dart';
import '../Services/wf_saved_login.dart';

import '../ui/app_toast.dart';
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _userIdController    = TextEditingController();
  final TextEditingController _passwordController  = TextEditingController();
  final LoginViewModel loginViewModel              = Get.find<LoginViewModel>();

  final _formKey = GlobalKey<FormState>();

  bool isChecked           = false;   // v9.6: "Remember password" (off by default)
  // v9.6 (D-96): company sign-in choices, remembered password and biometric availability
  WfSignInPolicy _policy   = const WfSignInPolicy();
  bool _hasSaved           = false;
  String _companyLabel     = '';      // company shown in the header (display only)    // the password field holds the remembered password
  String? _bioKind;                    // 'face' | 'fingerprint' | 'both' | null (no secure lock / none enrolled)
  final FocusNode _codeFocus = FocusNode();
  bool isPasswordVisible   = false;
  bool isLoading           = false;

  // ── Biometric state ───────────────────────────────────────────────────────
  bool _biometricEnabled    = false;
  bool _isBiometricLoading  = false;

  /// Resolved once in [_loadBiometricState]; drives icon & label.
  BiometricModality _modality = BiometricModality.none;
  // ─────────────────────────────────────────────────────────────────────────

  String companyCode = '';

  late AnimationController _animationController;
  late Animation<double>   _fadeAnimation;
  late Animation<Offset>   _slideAnimation;

  @override
  void initState() {
    super.initState();
    // Display only: which company this sign-in is for (saved by the company-code step).
    SharedPreferences.getInstance().then((p) {
      final name = (p.getString(prefCompanyName) ?? '').trim();
      final code = (p.getString(prefCompanyCode) ?? '').trim();
      final label = name.isNotEmpty ? name : code;
      if (mounted && label.isNotEmpty) setState(() => _companyLabel = label);
    });
    _loadCompanyInfo();
    _loadSavedCredentials();
    _loadBiometricState();

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeOutCubic,
    ));

    _animationController.forward();
  }

  // ── Existing helpers ──────────────────────────────────────────────────────

  Future<void> _loadCompanyInfo() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() {
      companyCode = prefs.getString(prefCompanyCode) ?? '';
    });
  }

  Future<void> _loadSavedCredentials() async {
    // v9.6: the last employee code used on this phone, and the remembered password for it
    _policy = await WfSignInPolicy.load();
    final code = await WfSavedLogin.lastCode();
    if (code != null && code.isNotEmpty) _userIdController.text = code;
    final saved = code == null || !_policy.rememberPassword ? null : await WfSavedLogin.passwordFor(code);
    if (!mounted) return;
    setState(() {
      _hasSaved = saved != null;
      isChecked = saved != null;
      if (saved != null) _passwordController.text = saved;   // shown masked
    });
    _codeFocus.addListener(() {
      if (!_codeFocus.hasFocus) {
        final n = EmployeeCodeFormatter.normalize(_userIdController.text, _policy.prefix, _policy.digits);
        if (n != _userIdController.text) _userIdController.value = TextEditingValue(text: n, selection: TextSelection.collapsed(offset: n.length));
      }
    });
    _passwordController.addListener(() {
      if (_hasSaved && mounted && !isLoading) {
        WfSavedLogin.passwordFor(_userIdController.text).then((v) { if (mounted && v != _passwordController.text) setState(() => _hasSaved = false); });
      }
    });
  }

  Future<void> _forgetPassword() async {
    await WfSavedLogin.forget();
    if (!mounted) return;
    setState(() { _hasSaved = false; isChecked = false; _biometricEnabled = false; _passwordController.clear(); });
  }

  /// After the first successful password sign-in: ask once "Use fingerprint / face next time?"
  Future<void> _offerBiometric(String code) async {
    if (!_policy.biometric || !_policy.rememberPassword || _bioKind == null) return;
    if (await WfSavedLogin.biometricOn() || !await WfSavedLogin.hasPasswordFor(code)) return;
    if (await WfAuth.secureRead('wf_saved_bio_asked') == '1') return;
    await WfAuth.secureWrite('wf_saved_bio_asked', '1');
    final face = _bioKind == 'face';
    final both = _bioKind == 'both';
    final yes = await Get.dialog<bool>(AlertDialog(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        both
            ? const Row(mainAxisSize: MainAxisSize.min, children: [
                IconTile(icon: Icons.fingerprint_rounded, size: 56),
                SizedBox(width: 8),
                IconTile(icon: Icons.face_unlock_rounded, size: 56),
              ])
            : IconTile(icon: face ? Icons.face_unlock_rounded : Icons.fingerprint_rounded, size: 56),
        const SizedBox(height: 12),
        Text(both ? 'Use fingerprint or face next time?' : face ? 'Use face next time?' : 'Use fingerprint next time?'),
      ]),
      content: const Text('Sign in without typing your password. Your password stays protected on this phone.'),
      actions: [
        Row(children: [
          Expanded(child: AppButton(label: 'Not now', kind: AppButtonKind.secondary, height: 48, onPressed: () => Get.back(result: false))),
          const SizedBox(width: 10),
          Expanded(child: AppButton(label: 'Use it', height: 48, onPressed: () => Get.back(result: true))),
        ]),
      ],
    ));
    if (yes == true && await WfSavedLogin.unlock(both ? 'Confirm your fingerprint or face' : face ? 'Confirm your face' : 'Confirm your fingerprint')) {
      await WfSavedLogin.setBiometric(true);
    }
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;

    if (companyCode.isEmpty) {
      _showSnackbar(
        title:   'Error',
        message: 'Company not verified. Please go back and enter company code.',
        isError: true,
      );
      return;
    }

    setState(() => isLoading = true);

    try {
      final code = EmployeeCodeFormatter.normalize(_userIdController.text, _policy.prefix, _policy.digits);
      _userIdController.text = code;
      final password = _passwordController.text;   // v10.5: the server does not trim passwords
      final success = await loginViewModel.login(code, password);

      if (success) {
        // v9.6: remembered only when the company allows it and the employee ticked it
        if (isChecked && _policy.rememberPassword) {
          await WfSavedLogin.save(code, password);
        } else {
          await WfSavedLogin.forget();
        }
        await _offerBiometric(code);

        _showSnackbar(
          title:   'Welcome Back!',
          message: 'Signed in successfully',
          isError: false,
        );

        final route = loginViewModel.getHomeRoute();
        await Future.delayed(const Duration(milliseconds: 600));
        if (!mounted) return;

        // Show the one-time location consent dialog before entering the
        // app. Does nothing (jumps straight to onConsentGranted) if the
        // user already consented in a previous session.
        await LocationConsentDialog.show(
          context,
          onConsentGranted: () => Get.offAllNamed(route),
        );
      } else {
        _showSnackbar(
          title:   'Sign-in failed',
          message: loginViewModel.loginError.value,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => isLoading = false);
    }
  }

  void _showSnackbar({
    required String title,
    required String message,
    required bool isError,
  }) {
    if (Get.isSnackbarOpen) Get.closeCurrentSnackbar();

    AppToast.getSnackbar(
      title,
      message,
      backgroundColor: isError ? AppColors.error : AppColors.primary,
      colorText:       Colors.white,
      snackPosition:   SnackPosition.TOP,
      duration:        const Duration(seconds: 4),
      margin:          const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      borderRadius:    12,
      icon: Icon(
        isError
            ? Icons.error_outline_rounded
            : Icons.check_circle_outline_rounded,
        color: Colors.white,
        size:  24,
      ),
    );
  }

  // ── Biometric helpers ─────────────────────────────────────────────────────

  /// Reads the persisted biometric flag, detects face vs fingerprint, and
  /// schedules an auto-prompt after the entrance animation finishes.
  Future<void> _loadBiometricState() async {
    // v9.6: shown only when the company allows it, the phone has a secure lock with an enrolled
    // fingerprint / face, the employee opted in and a password is remembered for the last code
    final policy  = await WfSignInPolicy.load();
    _bioKind      = await WfSavedLogin.biometricKind();
    final code    = await WfSavedLogin.lastCode() ?? '';
    final enabled = policy.biometric && policy.rememberPassword && _bioKind != null &&
        await WfSavedLogin.biometricOn() && await WfSavedLogin.hasPasswordFor(code);

    // Detect face vs fingerprint so we can show the right icon & label
    final modality = _bioKind == 'face' ? BiometricModality.face : BiometricModality.fingerprint;

    if (mounted) {
      setState(() {
        _biometricEnabled = enabled;
        _modality         = modality;
      });
    }

    if (enabled) {
      // Wait for the entrance animation before prompting the OS sheet
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await Future.delayed(const Duration(milliseconds: 900));
        if (mounted) await _loginWithBiometric();
      });
    }
  }

  /// Triggers the biometric prompt (face or fingerprint) and navigates home
  /// on success.
  Future<void> _loginWithBiometric() async {
    if (_isBiometricLoading) return;
    setState(() => _isBiometricLoading = true);

    try {
      final success = await loginViewModel.loginWithBiometric();

      if (success) {
        _showSnackbar(
          title:   'Welcome Back!',
          message: '${loginViewModel.biometricLabel} login successful',
          isError: false,
        );
        final route = loginViewModel.getHomeRoute();
        await Future.delayed(const Duration(milliseconds: 600));
        if (!mounted) return;

        await LocationConsentDialog.show(
          context,
          onConsentGranted: () => Get.offAllNamed(route),
        );
      } else if (loginViewModel.loginError.value.isNotEmpty) {
        _showSnackbar(
          title:   'Authentication failed',
          message: loginViewModel.loginError.value,
          isError: true,
        );
        // If the stored password was removed (wrong / revoked), refresh our local state
        final stillEnabled = await WfSavedLogin.biometricOn() && await WfSavedLogin.hasPasswordFor(_userIdController.text);
        if (!stillEnabled && mounted) setState(() { _hasSaved = false; _passwordController.clear(); });
        if (mounted) setState(() => _biometricEnabled = stillEnabled);
      }
    } finally {
      if (mounted) setState(() => _isBiometricLoading = false);
    }
  }

  // ── Adaptive icon & label helpers ─────────────────────────────────────────

  /// Returns the correct icon for the active biometric modality.
  IconData get _biometricIcon {
    switch (_modality) {
      case BiometricModality.face:
        return Icons.face_unlock_rounded;       // face icon
      case BiometricModality.fingerprint:
      case BiometricModality.none:
        return Icons.fingerprint_rounded;
    }
  }

  /// Returns "Sign In with Face ID" or "Sign In with Fingerprint".
  String get _biometricButtonLabel {
    if (_bioKind == 'both') return 'Sign in with fingerprint or face';
    switch (_modality) {
      case BiometricModality.face:
        return 'Sign in with face';
      case BiometricModality.fingerprint:
      case BiometricModality.none:
        return 'Sign in with fingerprint';
    }
  }

  // ─────────────────────────────────────────────────────────────────────────

  @override
  void dispose() {
    _userIdController.dispose();
    _passwordController.dispose();
    _codeFocus.dispose();
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size          = MediaQuery.of(context).size;
    final isSmallScreen = size.height < 680;
    final isTablet      = size.width > 600;

    return AuthBackdrop(
      child: Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          AuthHero(
            stepIndex: 4,
            title: 'Welcome back',
            subtitle: _companyLabel.isEmpty
                ? 'Sign in to start your workday'
                : 'Signing in to $_companyLabel',
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: AuthHero.gap),
              child: FadeTransition(
                opacity: _fadeAnimation,
                child: SlideTransition(
                  position: _slideAnimation,
                  child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 60),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: isTablet ? 520 : double.infinity),
                        child: AppCard(
                          lifted: true,
                          padding: EdgeInsets.fromLTRB(20, isSmallScreen ? 18 : 22, 20, 22),
                          child: _buildForm(isSmallScreen),
                        ),
                      ),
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

  Widget _brandMark() {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 34, height: 34,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF8FE3C6).withOpacity(0.55)),
        ),
        child: const Icon(Icons.radar_rounded, color: Color(0xFF8FE3C6), size: 18),
      ),
      const SizedBox(width: 8),
      const Text('GPS Workforce Monitor',
          style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
    ]);
  }

  // ── Phone Layout ──────────────────────────────────────────────────────────

  // ── Tablet Layout ─────────────────────────────────────────────────────────

  // ── Header ────────────────────────────────────────────────────────────────


  // ── Main Form ─────────────────────────────────────────────────────────────
  Widget _buildForm(bool isSmallScreen) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [

          // Employee ID
          _buildLabel('EMPLOYEE CODE'),
          const SizedBox(height: 8),
          _buildTextField(
            controller: _userIdController,
            hint:       'e.g. ${_policy.prefix}-${'7'.padLeft(_policy.digits, '0')}',
            icon:       Icons.person_outline_rounded,
            focusNode:  _codeFocus,
            inputFormatters: [EmployeeCodeFormatter(_policy.prefix)],   // v9.6: EMP-0007 while typing
            validator:  (v) =>
            (v == null || v.trim().isEmpty) ? 'Employee ID is required' : null,
          ),

          const SizedBox(height: 18),

          // Password
          _buildLabel('PASSWORD'),
          const SizedBox(height: 8),
          _buildTextField(
            controller: _passwordController,
            hint:       'Enter password',
            icon:       Icons.lock_outline_rounded,
            obscure:    !isPasswordVisible,
            suffix: IconButton(
              icon: Icon(
                isPasswordVisible
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                color: AppColors.textSecondary,
              ),
              onPressed: () =>
                  setState(() => isPasswordVisible = !isPasswordVisible),
            ),
            validator: (v) =>
            (v == null || v.isEmpty) ? 'Password is required' : null,
          ),

          const SizedBox(height: 16),

          // v9.6: "Remember password" only when the company allows it (off by default)
          if (_policy.rememberPassword)
            Row(
              children: [
                SizedBox(
                  width: 24, height: 24,
                  child: Checkbox(
                    value:       isChecked,
                    onChanged:   (val) => setState(() => isChecked = val ?? false),
                    activeColor: AppColors.tealLight,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6)),
                    side: BorderSide(color: AppColors.divider, width: 1.6),
                  ),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Remember password',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                ),
                if (_hasSaved)
                  TextButton(onPressed: _forgetPassword, child: const Text('Forget')),
              ],
            ),

          const SizedBox(height: 24),

          // Sign In Button
          SizedBox(
            width: double.infinity,
            height: isSmallScreen ? 52 : 56,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient:     AppColors.brandGradient,
                borderRadius: BorderRadius.circular(999),
                boxShadow: [
                  BoxShadow(
                    color:        AppColors.bannerEnd.withOpacity(0.40),
                    blurRadius:   22,
                    spreadRadius: -8,
                    offset:       const Offset(0, 10),
                  ),
                ],
              ),
              child: ElevatedButton(
                onPressed: isLoading ? null : _login,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor:     Colors.transparent,
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                ),
                child: isLoading
                    ? const SizedBox(
                  width: 24, height: 24,
                  child: CircularProgressIndicator(
                      color: Colors.white, strokeWidth: 3),
                )
                    : const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'Sign In',
                      style: TextStyle(
                        fontSize:      16.5,
                        fontWeight:    FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                    SizedBox(width: 10),
                    Icon(Icons.arrow_forward_rounded, size: 20),
                  ],
                ),
              ),
            ),
          ),

          // ── Biometric login button (face or fingerprint) ──────────────────
          if (_biometricEnabled) ...[
            const SizedBox(height: 20),
            _buildBiometricButton(isSmallScreen),
          ],
          // ─────────────────────────────────────────────────────────────────

          const SizedBox(height: 20),

          // Switch Company
          Center(
            child: TextButton(
              onPressed: () => Get.offAllNamed(routeCodeScreen),
              style: TextButton.styleFrom(
                backgroundColor: AppColors.tealSurface.withOpacity(0.6),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                shape: const StadiumBorder(),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.swap_horiz_rounded,
                      size: 17, color: AppColors.mintText),
                  const SizedBox(width: 6),
                  Text(
                    'Switch company',
                    style: TextStyle(
                      fontSize:   13,
                      color:      AppColors.mintText,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),

          // Security Footer
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline_rounded,
                    size: 14,
                    color: AppColors.textSecondary.withOpacity(0.6)),
                const SizedBox(width: 6),
                Text(
                  'Secured, encrypted connection',
                  style: TextStyle(
                    fontSize: 12.5,
                    color:    AppColors.textSecondary.withOpacity(0.6),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Biometric button widget ───────────────────────────────────────────────
  //  Automatically shows a face icon for Face ID devices and a fingerprint
  //  icon for everything else — no manual configuration required.

  Widget _buildBiometricButton(bool isSmallScreen) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: Divider(color: AppColors.divider, thickness: 1)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'or',
                style: TextStyle(
                  fontSize:   12.5,
                  color:      AppColors.textSecondary.withOpacity(0.6),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Expanded(child: Divider(color: AppColors.divider, thickness: 1)),
          ],
        ),
        const SizedBox(height: 16),
        SizedBox(
          width:  double.infinity,
          height: isSmallScreen ? 52 : 56,
          child: OutlinedButton(
            onPressed: _isBiometricLoading ? null : _loginWithBiometric,
            style: OutlinedButton.styleFrom(
              backgroundColor: AppColors.tealDarkLt,
              side: BorderSide(color: AppColors.tealTint, width: 1),
              shape: const StadiumBorder(),
              foregroundColor: AppColors.mintText,
            ),
            child: _isBiometricLoading
                ? SizedBox(
              width: 22, height: 22,
              child: CircularProgressIndicator(
                  color: AppColors.mintText, strokeWidth: 2.5),
            )
                : Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // ── Adaptive icon: face or fingerprint ────────────────
                Icon(_biometricIcon, size: 26, color: AppColors.mintText),
                if (_bioKind == 'both') ...[
                  const SizedBox(width: 4),
                  Icon(Icons.face_unlock_rounded, size: 26, color: AppColors.mintText),
                ],
                const SizedBox(width: 10),
                // ── Adaptive label ────────────────────────────────────
                Text(
                  _biometricButtonLabel,
                  style: TextStyle(
                    fontSize:      15,
                    fontWeight:    FontWeight.w700,
                    color:         AppColors.mintText,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ── Helper Widgets ────────────────────────────────────────────────────────


  Widget _buildLabel(String text) => Text(
    text,
    style: TextStyle(
      fontSize:      10,
      fontWeight:    FontWeight.w700,
      color:         AppColors.textSecondary.withOpacity(0.85),
      letterSpacing: 1.5,
    ),
  );

  Widget _buildTextField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffix,
    String? Function(String?)? validator,
    FocusNode? focusNode,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return TextFormField(
      controller:  controller,
      obscureText: obscure,
      focusNode:   focusNode,
      inputFormatters: inputFormatters,
      textCapitalization: inputFormatters != null ? TextCapitalization.characters : TextCapitalization.none,
      autocorrect: false,
      style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        hintText:  hint,
        hintStyle: TextStyle(
          color:    AppColors.textSecondary.withOpacity(0.5),
          fontSize: 14.5,
        ),
        filled:      true,
        fillColor:   AppColors.inputFill,
        prefixIcon:  Icon(icon, color: AppColors.tealLight, size: 22),
        suffixIcon:  suffix,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide:   BorderSide(color: AppColors.divider, width: 1.3),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide:   BorderSide(color: AppColors.divider, width: 1.3),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide:   BorderSide(color: AppColors.tealLight, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide:   BorderSide(color: AppColors.error, width: 1.6),
        ),
        contentPadding:
        const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      ),
      validator: validator,
    );
  }
}