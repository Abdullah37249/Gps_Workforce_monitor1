import 'package:flutter/material.dart';
import '../ui/demo_pill.dart';
import '../ui/secure_screen.dart';   // owner (19 Oct, MASVS): no screenshots here
import '../Services/wf_company_logo.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import '../ui/privacy_link.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Services/biometric_service.dart';
import '../ViewModels/login_view_model.dart';
import '../constants.dart';
import '../AppColors.dart';
import '../ui/auth_flow.dart';
import 'location_consent_dialog.dart';
import 'package:flutter/services.dart';
import '../Services/wf_auth.dart';
import '../Services/wf_saved_login.dart';

import '../ui/app_toast.dart';
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  /// D-147: set by the old-ID company-code step; the sign-in screen then asks for the old ID.
  static const kOldIdMode = 'wf_signin_old_id';

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin, SecureScreenMixin<LoginScreen> {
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
  final Future<List<int>?> _logo = WfCompanyLogo.bytes();

  /// D-147: false = email + password (default); true = the old company code + employee code
  /// sign-in of the legacy window (chosen with "Use old ID", company verified on the code screen).
  bool _oldId = false;
  static const kOldIdMode = LoginScreen.kOldIdMode;

  late AnimationController _animationController;
  late Animation<double>   _fadeAnimation;
  late Animation<Offset>   _slideAnimation;

  @override
  void initState() {
    super.initState();
    // Display only: which company this sign-in is for (saved by the company-code step).
    SharedPreferences.getInstance().then((p) {
      if (mounted && (p.getBool(kOldIdMode) ?? false)) setState(() => _oldId = true);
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
    // D-147: the last EMAIL (an employee code remembered by an older version is not offered)
    _policy = await WfSignInPolicy.load();
    _oldId = (await SharedPreferences.getInstance()).getBool(kOldIdMode) ?? false;
    final code = _oldId ? null : await WfSavedLogin.lastEmail();
    if (code != null && code.isNotEmpty) _userIdController.text = code;
    // owner (19 Oct, MASVS auth): a password in the fingerprint vault counts as remembered too
    final saved = code != null && _policy.rememberPassword && await WfSavedLogin.hasPasswordFor(code);
    if (!mounted) return;
    setState(() {
      _hasSaved = saved;
      isChecked = saved;
      // Phase 0 (17 Oct audit H2): the remembered password is NEVER put in the field — the eye icon
      // showed it to anyone holding the phone. An empty field + Sign In uses it (with the
      // fingerprint / face prompt when that is turned on); a typed password always wins.
    });
    _codeFocus.addListener(() {
      if (!_codeFocus.hasFocus && _oldId) {
        // D-147: an old numeric id ("1", "4711") stays as typed
        final n = EmployeeCodeFormatter.normalize(_userIdController.text, _policy.prefix, _policy.digits, oldId: true);
        if (n != _userIdController.text) _userIdController.value = TextEditingValue(text: n, selection: TextSelection.collapsed(offset: n.length));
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
    // owner (19 Oct, MASVS auth): one prompt that moves the password into the vault
    if (yes == true) {
      await WfSavedLogin.enrollFromSaved(both ? 'Confirm your fingerprint or face' : face ? 'Confirm your face' : 'Confirm your fingerprint');
    }
  }

  Future<void> _login() async {
    if (isLoading) return;   // v10.12 (P1 feedback): duplicate-tap guard
    if (_isBiometricLoading) return;   // Phase 0: one sign-in at a time (two tokens, Home twice)
    // Phase 0 (audit H2): empty field + fingerprint / face on → the saved password only after it
    if (_passwordController.text.isEmpty && _biometricEnabled) {
      await _loginWithBiometric();
      return;
    }
    if (!_formKey.currentState!.validate()) return;

    if (_oldId && companyCode.isEmpty) {
      _showSnackbar(
        title:   'Error',
        message: 'Company not verified. Please go back and enter company code.',
        isError: true,
      );
      return;
    }

    // v10.12 (P1 feedback): signing in is online-only.
    if (!await OnlineGate.begin(context, isLoading, (v) => setState(() => isLoading = v))) return;

    try {
      // D-147: the email (trimmed, lower-case) or, on the old-ID path, the old id as typed
      final code = _oldId
          ? EmployeeCodeFormatter.normalize(_userIdController.text, _policy.prefix, _policy.digits, oldId: true)
          : WfSavedLogin.normalizeEmail(_userIdController.text);
      _userIdController.text = code;
      // v10.5: the server does not trim passwords. Phase 0 (audit H2): an empty field uses the
      // password remembered for THIS code (never shown); none remembered → it is required.
      final typed = _passwordController.text;
      final password = typed.isNotEmpty ? typed : (_policy.rememberPassword && !_oldId ? await WfSavedLogin.passwordFor(code) ?? '' : '');
      if (password.isEmpty) {
        _showSnackbar(title: 'Password required', message: 'Please type your password.', isError: true);
        return;
      }
      if (!mounted) return;
      final success = await WfWait.run(context,
          () => _oldId ? loginViewModel.login(code, password) : loginViewModel.login('', password, email: code),
          what: WfWait.connecting);

      if (success) {
        // D-147: the next sign-in is the email screen again
        await (await SharedPreferences.getInstance()).remove(kOldIdMode);
        // v9.6: remembered only when the company allows it and the employee ticked it
        // D-147: remembered for the email only (the old-ID path remembers nothing)
        if (!_oldId) {
          _policy = await WfSignInPolicy.load();   // first sign-in on this phone: just saved
          if (isChecked && _policy.rememberPassword) {
            await WfSavedLogin.save(code, password);
          } else {
            await WfSavedLogin.forget();
          }
          await _offerBiometric(code);
        }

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
      } else if (loginViewModel.deviceWait != null) {
        // 28 Oct (§5): the wait screen is open — when the admin approves, it signs in and comes back
        final approved = await loginViewModel.deviceWait!;
        if (approved && mounted) {
          await (await SharedPreferences.getInstance()).remove(kOldIdMode);
          if (!_oldId) {
            _policy = await WfSignInPolicy.load();
            if (isChecked && _policy.rememberPassword) {
              await WfSavedLogin.save(code, password);
            } else {
              await WfSavedLogin.forget();
            }
          }
          final route = loginViewModel.getHomeRoute();
          if (!mounted) return;
          await LocationConsentDialog.show(context, onConsentGranted: () => Get.offAllNamed(route));
        }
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
    final oldId   = (await SharedPreferences.getInstance()).getBool(kOldIdMode) ?? false;
    final code    = await WfSavedLogin.lastEmail() ?? '';   // D-147: for the email only
    final enabled = !oldId && code.isNotEmpty && policy.biometric && policy.rememberPassword && _bioKind != null &&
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
    if (isLoading) return;   // Phase 0: the password sign-in is running (one sign-in at a time)
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _isBiometricLoading, (v) => setState(() => _isBiometricLoading = v))) return;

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
            subtitle: !_oldId
                ? 'Sign in with your work email'
                : _companyLabel.isEmpty
                    ? 'Sign in to start your workday'
                    : 'Signing in to $_companyLabel',
          ),
          // §33: a demo company says so once the company is known
          if (_companyLabel.isNotEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: DemoPill()),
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

  // ── Phone Layout ──────────────────────────────────────────────────────────

  // ── Tablet Layout ─────────────────────────────────────────────────────────

  // ── Header ────────────────────────────────────────────────────────────────


  // ── Main Form ─────────────────────────────────────────────────────────────
  Widget _buildForm(bool isSmallScreen) {
    return AutofillGroup(child: Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 16 Oct: the company's own logo (GET /company/:code/logo), when it has one
          FutureBuilder<List<int>?>(
            future: _logo,
            builder: (_, snap) => snap.data == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(bottom: 18),
                    child: Center(
                      child: Image.memory(Uint8List.fromList(snap.data!),
                          height: 64, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                    ),
                  ),
          ),

          // D-147: Email (default) or, on the old-ID path, the old employee ID
          if (_oldId) ...[
            _buildLabel('OLD EMPLOYEE ID'),
            const SizedBox(height: 8),
            _buildTextField(
              controller: _userIdController,
              hint:       'e.g. 1',
              icon:       Icons.person_outline_rounded,
              focusNode:  _codeFocus,
              inputFormatters: [EmployeeCodeFormatter(_policy.prefix)],   // digits stay as typed
              validator:  (v) =>
              (v == null || v.trim().isEmpty) ? 'Employee ID is required' : null,
            ),
          ] else ...[
            _buildLabel('EMAIL'),
            const SizedBox(height: 8),
            _buildTextField(
              controller: _userIdController,
              hint:       'name@company.com',
              icon:       Icons.alternate_email_rounded,
              focusNode:  _codeFocus,
              email:      true,
              validator:  (v) => (v == null || v.trim().isEmpty)
                  ? 'Email is required'
                  : WfSavedLogin.looksLikeEmail(v) ? null : 'Enter a valid email',
            ),
          ],

          const SizedBox(height: 18),

          // Password
          _buildLabel('PASSWORD'),
          const SizedBox(height: 8),
          _buildTextField(
            controller: _passwordController,
            hint:       _hasSaved ? 'Saved password — just tap Sign In' : 'Enter password',
            icon:       Icons.lock_outline_rounded,
            obscure:    !isPasswordVisible,
            password:   true,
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
            // Phase 0 (audit H2): with a remembered password the field may stay empty
            validator: (v) =>
            (v == null || v.isEmpty) && !_hasSaved ? 'Password is required' : null,
          ),

          const SizedBox(height: 16),

          // v9.6: "Remember password" only when the company allows it (off by default)
          if (_policy.rememberPassword && !_oldId)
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
                  AppButton(kind: AppButtonKind.ghost, height: 36, label: 'Forget', onPressed: _forgetPassword),   // UI (15 Oct)
              ],
            ),

          const SizedBox(height: 24),

          // Sign In Button — UI (15 Oct): the shared AppButton
          AppButton(
            label: 'Sign In',
            icon: Icons.arrow_forward_rounded,
            height: isSmallScreen ? 52 : 56,
            loading: isLoading,
            onPressed: _login,
          ),

          // ── Biometric login button (face or fingerprint) ──────────────────
          if (_biometricEnabled) ...[
            const SizedBox(height: 20),
            _buildBiometricButton(isSmallScreen),
          ],
          // ─────────────────────────────────────────────────────────────────

          const SizedBox(height: 20),

          // D-147: the old-ID sign-in (legacy window) ↔ back to the email
          if (_oldId) ...[
            Center(
              child: AppButton(   // UI (15 Oct)
                kind: AppButtonKind.ghost,
                height: 40,
                icon: Icons.swap_horiz_rounded,
                label: 'Switch company',
                onPressed: () => Get.offAllNamed(routeCodeScreen),
              ),
            ),
            _textLink('Use email instead', _useEmail),
          ] else
            _textLink('Signed in with an old ID before? Use old ID', () => Get.offAllNamed(routeCodeScreen)),

          // Phase 0 (17 Oct audit, Play policy): the privacy policy, when its address is known
          const Center(child: PrivacyPolicyLink()),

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
    ));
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
        AppButton(   // UI (15 Oct)
          kind: AppButtonKind.secondary,
          height: isSmallScreen ? 52 : 56,
          icon: _biometricIcon,
          label: _biometricButtonLabel,
          loading: _isBiometricLoading,
          onPressed: _loginWithBiometric,
        ),
      ],
    );
  }

  // ── Helper Widgets ────────────────────────────────────────────────────────

  /// D-147: back from the old-ID path to the email sign-in.
  Future<void> _useEmail() async {
    await (await SharedPreferences.getInstance()).remove(kOldIdMode);
    _userIdController.clear();
    _passwordController.clear();
    if (mounted) setState(() => _oldId = false);
    await _loadSavedCredentials();
    await _loadBiometricState();
  }

  /// D-147: a small text link that wraps on narrow phones / large text.
  Widget _textLink(String text, VoidCallback onTap) => Center(
    child: TextButton(
      onPressed: onTap,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.tealLight),
      ),
    ),
  );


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
    bool password = false,
    bool email = false,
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
      // owner (19 Oct, MASVS): the keyboard must not learn or suggest the password
      enableSuggestions: !password,
      keyboardType: password ? TextInputType.visiblePassword : email ? TextInputType.emailAddress : null,
      // D-147: the password manager fills email + password
      autofillHints: password ? const [AutofillHints.password] : email ? const [AutofillHints.email, AutofillHints.username] : null,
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