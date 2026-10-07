import 'dart:async';
import '../Screens/device_not_authorized_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../Database/db_helper.dart';
import '../Models/LoginModels/login_models.dart';
import '../Repositories/LoginRepositories/login_repository.dart';
import '../Services/biometric_service.dart';
import '../Services/fcm_service.dart';
import '../constants.dart';
import '../ViewModels/attendance_view_model.dart';
import '../Services/wf_wipe.dart';
import '../Services/wf_saved_login.dart';

class LoginViewModel extends GetxController {
  final LoginRepository _loginRepository = Get.find<LoginRepository>();

  var isLoading             = false.obs;
  var currentUser           = Rx<LoginModels?>(null);
  var loginError            = ''.obs;
  var currentCompanyCode    = ''.obs;

  // ── TimeKeeper role ───────────────────────────────────────────────────────
  // Mapped from DB column: TIMEKEEPER (VARCHAR2)
  // ORDS returns it as lowercase key "timekeeper" in the JSON.
  // Accepted truthy values: 'yes', '1', 'true' (case-insensitive)
  var isTimekeeper = false.obs;

  // ── CRM flag (company-level) ────────────────────────────────────────────
  // Mapped from DB column: CRM (VARCHAR2) on REGISTEREDCOMPANIES table.
  // Set by LoginRepository.isCompanyVersionValid() during login, and read
  // here to show/hide the Customers / Visits / Follow-ups tabs.
  var isCrmEnabled = false.obs;

  // ── Shop Visit flag (company-level) ─────────────────────────────────────
  // Mapped from DB column: SHOP_VISIT (VARCHAR2) on REGISTERED_COMPANIES table.
  // Set by LoginRepository.isCompanyVersionValid() during login, and read
  // here to show/hide the Add Shop / Shop Visit tabs.
  var isShopVisitEnabled = false.obs;

  // ── Biometric state ───────────────────────────────────────────────────────
  var isBiometricEnabled = false.obs;
  var biometricModality  = BiometricModality.none.obs;

  String _cachedEmpId    = '';
  String _cachedPassword = '';

  // ─────────────────────────────────────────────────────────────────────────
  @override
  void onInit() {
    super.onInit();
    // v9.6 (D-96): earlier versions kept the biometric password in plain preferences — removed
    SharedPreferences.getInstance().then((p) { p.remove(prefBiometricPassword); p.remove(prefBiometricUserId); });
    _loadCurrentCompany();
    _loadBiometricState();
    _loadTimekeeperState();
    _loadCrmState();
    _loadShopVisitState();
  }

  // ── TimeKeeper state ──────────────────────────────────────────────────────

  Future<void> _loadTimekeeperState() async {
    final prefs = await SharedPreferences.getInstance();
    isTimekeeper.value = prefs.getBool(prefIsTimekeeper) ?? false;
    debugPrint('⏱️ [TIMEKEEPER] Role restored from prefs: ${isTimekeeper.value}');
  }

  // ── CRM state ──────────────────────────────────────────────────────────────

  Future<void> _loadCrmState() async {
    final prefs = await SharedPreferences.getInstance();
    isCrmEnabled.value = prefs.getBool('is_crm_enabled') ?? false;
    debugPrint('🏷️ [CRM] Flag restored from prefs: ${isCrmEnabled.value}');
  }

  // ── Shop Visit state ────────────────────────────────────────────────────────

  Future<void> _loadShopVisitState() async {
    final prefs = await SharedPreferences.getInstance();
    isShopVisitEnabled.value = prefs.getBool('is_shop_visit_enabled') ?? false;
    debugPrint('🏬 [SHOP VISIT] Flag restored from prefs: ${isShopVisitEnabled.value}');
  }

  // ── Company loading ───────────────────────────────────────────────────────

  Future<void> _loadCurrentCompany() async {
    final prefs = await SharedPreferences.getInstance();

    String? code = prefs.getString(prefCompanyCode);
    if (code == null || code.isEmpty) code = DBHelper.getCompanyCode();
    if (code == null || code.isEmpty) {
      code = prefs.getString('cached_employees_company');
    }

    currentCompanyCode.value = code ?? '';

    if (currentCompanyCode.value.isNotEmpty) {
      DBHelper.setCompanyCode(currentCompanyCode.value);
      debugPrint('🏢 Company loaded: ${currentCompanyCode.value}');
    } else {
      debugPrint('⚠️ No company code found anywhere');
    }
  }

  Future<void> refreshCompanyCode() async {
    await _loadCurrentCompany();
    debugPrint('🔄 Company code refreshed: ${currentCompanyCode.value}');
  }

  // ── Password login ────────────────────────────────────────────────────────

  Future<bool> login(String employeeId, String password) async {
    try {
      isLoading.value  = true;
      loginError.value = '';

      if (currentCompanyCode.value.isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        final fresh = prefs.getString(prefCompanyCode) ?? DBHelper.getCompanyCode();
        if (fresh != null && fresh.isNotEmpty) {
          currentCompanyCode.value = fresh;
        } else {
          loginError.value = 'Company code not set. Please go back and enter your company code.';
          return false;
        }
      }

      debugPrint('🔐 Login attempt | emp_id=$employeeId | company=${currentCompanyCode.value}');

      final result = await _loginRepository.getUserByCredentials(employeeId, password);

      if (result.isSuccess) {
        final employee = result.user!;
        currentUser.value = employee;

        final prefs = await SharedPreferences.getInstance();
        // v10.5 (audit 9): the code as the server knows it (not the typed text)
        await prefs.setString(prefUserId,          prefs.getString('wf_employee_code') ?? employeeId);
        await WfSavedLogin.setLastCode(employeeId);   // v9.6: filled in again after any sign-out
        await prefs.setString(prefUserName,        employee.emp_name ?? '');
        await prefs.setString(prefUserDesignation, employee.job ?? '');
        await prefs.setInt('emp_id',               employee.emp_id ?? 0);
        // v10.5 (audit 8): isAuthenticated is set when the consent notice is accepted (LocationConsentDialog)
        await prefs.setString('last_login_at', DateTime.now().toIso8601String());
        await prefs.setString('geoFencing',        employee.geo_fencing ?? '');

        await prefs.setString('cached_end_time',                    employee.end_time ?? '');
        await prefs.setString('cached_overtime',                    employee.over_time ?? '');
        await prefs.setString('cached_shift',                       employee.shift ?? '');
        await prefs.setString('cached_allow_check_in_before_shift', employee.allow_check_in_before_shift ?? 'no');
        await prefs.setString('cached_entry_time',                  employee.entry_time ?? '');

        // ── TIMEKEEPER role ───────────────────────────────────────────────
        // DB column: TIMEKEEPER VARCHAR2(100)
        // ORDS JSON key: "timekeeper"
        // Truthy values: 'yes', '1', 'true'
        final rawTk  = (employee.timekeeper ?? '').toString().trim().toLowerCase();
        final hasTk  = rawTk == 'yes' || rawTk == '1' || rawTk == 'true';
        // v8.1: TimeKeeper comes only from /config.features.timekeeper (WfModules.apply).
        debugPrint('⏱️ [TIMEKEEPER] employee field ignored: $hasTk');
        debugPrint('⏱️ [TIMEKEEPER] raw="$rawTk"  granted=$hasTk');
        // ─────────────────────────────────────────────────────────────────

        // ── CRM flag ─────────────────────────────────────────────────────
        // Already written to prefs by LoginRepository.isCompanyVersionValid()
        // (called inside getUserByCredentials above). Just re-read it here
        // so the navbar updates immediately for this session.
        isCrmEnabled.value = prefs.getBool('is_crm_enabled') ?? false;
        debugPrint('🏷️ [CRM] enabled=${isCrmEnabled.value}');
        // ─────────────────────────────────────────────────────────────────

        // ── SHOP VISIT flag ──────────────────────────────────────────────
        // Already written to prefs by LoginRepository.isCompanyVersionValid()
        // (called inside getUserByCredentials above). Re-read here so the
        // navbar updates immediately for this session.
        isShopVisitEnabled.value = prefs.getBool('is_shop_visit_enabled') ?? false;
        debugPrint('🏬 [SHOP VISIT] enabled=${isShopVisitEnabled.value}');
        // ─────────────────────────────────────────────────────────────────

        debugPrint('✅ Login success: ${employee.emp_name} (${employee.job})');
        debugPrint('📦 end_time=${employee.end_time}  over_time=${employee.over_time}  shift=${employee.shift}');
        debugPrint('📦 allow_check_in_before_shift=${employee.allow_check_in_before_shift}  entry_time=${employee.entry_time}');

        _cachedEmpId    = employeeId;
        _cachedPassword = password;

        // ── FCM: register this device's token for the logged-in employee ──
        // Fire-and-forget: never blocks or fails login. Uses USER_ID/EMP_ID/
        // EMP_NAME/COMPANY_CODE from the data stored above (GET-2 response).
        // DEVICE_TOKEN (single-device login) is untouched — FCM_TOKEN is separate.
        if (FcmService.isRegistered) {
          unawaited(FcmService.instance.registerTokenAfterLogin());
        }

        final attendanceVM = Get.find<AttendanceViewModel>();
        final wasRestored  = await attendanceVM.checkAndRestoreAttendanceState(
          empId: employeeId,
          companyCode: currentCompanyCode.value,
        );

        if (wasRestored) {
          debugPrint('🔄 [LoginVM] Attendance state restored for returning employee');
        } else {
          debugPrint('✨ [LoginVM] New employee - will start fresh');
          await attendanceVM.initSerialCounter();
        }

        _loginRepository
            .fetchAndCacheLocations(employeeId, currentCompanyCode.value)
            .catchError((e) {
          debugPrint('⚠️ Background location cache failed: $e');
          return null;
        });

        // ── Fetch & cache wager detail at login time ───────────────────────
        // So WagersDetailScreen can show data even with no internet later.
        // v8.1: no wager cache (TimeKeeper hidden until built on our server)
        Future<bool>.value(false)
            .then((ok) => debugPrint(ok
            ? '✅ [LoginVM] Wager detail cached for offline use'
            : '⚠️ [LoginVM] Wager detail cache skipped (no response/offline)'))
            .catchError((e) {
          debugPrint('⚠️ Background wager cache failed: $e');
          return null;
        });

        return true;
      }

      switch (result.status) {
        case LoginStatus.notInCompany:
          loginError.value = 'Employee ID "$employeeId" does not belong to this company.\n'
              'Please check your Employee ID or contact your administrator.';
          break;
        case LoginStatus.wrongPassword:
          loginError.value = 'Wrong employee code or password.';
          // v9.6: the remembered password is wrong (changed by HR / the employee) → removed at once
          if ((await WfSavedLogin.passwordFor(employeeId)) == password) {
            await WfSavedLogin.forget();
            isBiometricEnabled.value = false;
            loginError.value = 'The saved password is no longer correct and was removed. Please type your password.';
          }
          break;
        case LoginStatus.noCompany:
          loginError.value = 'Company code not set. Please go back and enter your company code.';
          break;
        case LoginStatus.versionMismatch:
          loginError.value = result.errorMessage?.isNotEmpty == true
              ? result.errorMessage!
              : 'App version mismatch. Please update the app to continue.';
          break;
        case LoginStatus.networkError:
          loginError.value = 'Could not connect to the server. Please check your internet connection and try again.';
          break;
        case LoginStatus.deviceConflict:
          // v7: this phone is not authorized — a clear screen with what to tell the administrator
          loginError.value = result.errorMessage ??
              'This phone is not authorized for your account. Ask your administrator to authorize this phone.';
          Get.to(() => DeviceNotAuthorizedScreen(message: loginError.value, rejected: result.code == 'DEVICE_REJECTED'), preventDuplicates: false);
          break;
        case LoginStatus.serverMessage:
          loginError.value = result.errorMessage ?? 'Login failed. Please try again.';
          break;
        default:
          loginError.value = 'Login failed. Please try again.';
      }

      return false;
    } catch (e) {
      loginError.value = 'An unexpected error occurred. Please try again.';
      debugPrint('❌ Login exception: $e');
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  // ── Routing & logout ──────────────────────────────────────────────────────

  String getHomeRoute() => routeHome;

  Future<void> logout() async {
    // v9.3 (§19.8): one full sign-out for every path (ends the server session, deletes
    // everything of the employee, re-creates the controllers, opens the company-code screen)
    await WfWipe.signOutAndWipe(tellServer: true);
  }

  // ══════════════════════════════════════════════════════════════════════════
  // Biometric helpers
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _loadBiometricState() async {
    isBiometricEnabled.value = await WfSavedLogin.biometricOn();   // v9.6: secure storage
    biometricModality.value  = await BiometricService.getPrimaryModality();
    debugPrint('🔏 Biometric enabled: ${isBiometricEnabled.value}');
    debugPrint('🔏 Biometric modality: ${biometricModality.value}');
  }

  String get biometricLabel {
    switch (biometricModality.value) {
      case BiometricModality.face:        return 'Face ID';
      case BiometricModality.fingerprint: return 'Fingerprint';
      case BiometricModality.none:        return 'Biometric';
    }
  }

  /// 'both' = Android phone with face and fingerprint (see WfSavedLogin.biometricKind).
  String? _bioKind;

  String get _authReason {
    if (_bioKind == 'both') return 'Use your fingerprint or face to sign in';
    switch (biometricModality.value) {
      case BiometricModality.face:        return 'Look at your phone to sign in';
      case BiometricModality.fingerprint: return 'Scan your fingerprint to sign in';
      case BiometricModality.none:        return 'Authenticate to sign in';
    }
  }

  String get _enableReason {
    switch (biometricModality.value) {
      case BiometricModality.face:        return 'Verify your face to enable Face ID login';
      case BiometricModality.fingerprint: return 'Verify your fingerprint to enable biometric login';
      case BiometricModality.none:        return 'Verify your identity to enable biometric login';
    }
  }

  /// v9.6: fingerprint / face unlocks the password kept in secure storage (never preferences).
  Future<String> enableBiometricLogin({BiometricModality? chosenModality}) async {
    biometricModality.value = chosenModality ?? await BiometricService.getPrimaryModality();
    final policy = await WfSignInPolicy.load();
    if (!policy.biometric || !policy.rememberPassword) return 'Your company does not allow fingerprint / face sign-in.';
    if (await WfSavedLogin.biometricKind() == null) {
      return 'This phone has no screen lock or no fingerprint / face enrolled. Set one up in the phone settings first.';
    }
    if (_cachedEmpId.isEmpty || _cachedPassword.isEmpty) {
      return 'Session credentials unavailable. Please log out and sign in with your password once, then try again.';
    }
    if (!await WfSavedLogin.unlock(_enableReason)) {
      return biometricModality.value == BiometricModality.face
          ? 'Face verification failed or was cancelled.'
          : 'Fingerprint verification failed or was cancelled.';
    }
    await WfSavedLogin.save(_cachedEmpId, _cachedPassword);
    await WfSavedLogin.setBiometric(true);
    isBiometricEnabled.value = true;
    return '';
  }

  Future<void> disableBiometricLogin() async {
    await WfSavedLogin.setBiometric(false);
    isBiometricEnabled.value = false;
  }

  Future<bool> loginWithBiometric() async {
    try {
      loginError.value        = '';
      biometricModality.value = await BiometricService.getPrimaryModality();
      _bioKind = await WfSavedLogin.biometricKind();
      final code = await WfSavedLogin.lastCode() ?? '';
      final password = code.isEmpty ? null : await WfSavedLogin.passwordFor(code);
      if (password == null || !await WfSavedLogin.biometricOn()) {
        await disableBiometricLogin();
        loginError.value = 'Please sign in with your password.';
        return false;
      }
      if (!await WfSavedLogin.unlock(_authReason)) {
        loginError.value = _bioKind == 'both'
            ? 'Fingerprint / face authentication was cancelled or failed.'
            : biometricModality.value == BiometricModality.face
            ? 'Face authentication was cancelled or failed.'
            : 'Fingerprint authentication was cancelled or failed.';
        return false;
      }
      return await login(code, password);   // the stored password goes only to /auth/sign-in
    } catch (_) {
      loginError.value = '$biometricLabel authentication failed. Please try again.';
      return false;
    }
  }

}