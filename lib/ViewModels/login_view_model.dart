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
import '../Services/wf_auth.dart';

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

  // ── Biometric state ───────────────────────────────────────────────────────
  var isBiometricEnabled = false.obs;
  var biometricModality  = BiometricModality.none.obs;

  // owner (19 Oct, MASVS auth): no password is kept in memory after sign-in (the old
  // _cachedPassword lived for the whole session)
  LoginStatus? _lastStatus;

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

  // ── Password login ────────────────────────────────────────────────────────

  /// D-147: [email] = email sign-in (default screen); without it the old-ID sign-in with
  /// [employeeId] and the verified company code.
  /// 28 Oct (Work-Force §5): while this phone waits for the admin's approval, the wait screen signs in
  /// again by itself; true here = approved and signed in (the sign-in screen then finishes as usual).
  Completer<bool>? _deviceWait;
  Future<bool>? get deviceWait => _deviceWait?.future;

  Future<bool> login(String employeeId, String password, {String? email, bool recheck = false}) async {
    if (!recheck && _deviceWait != null) {
      if (!_deviceWait!.isCompleted) _deviceWait!.complete(false);
      _deviceWait = null;
    }
    try {
      isLoading.value  = true;
      loginError.value = '';
      _lastStatus      = null;

      if (email == null && currentCompanyCode.value.isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        final fresh = prefs.getString(prefCompanyCode) ?? DBHelper.getCompanyCode();
        if (fresh != null && fresh.isNotEmpty) {
          currentCompanyCode.value = fresh;
        } else {
          loginError.value = 'Company code not set. Please go back and enter your company code.';
          return false;
        }
      }

      debugPrint('🔐 Login attempt | ${email != null ? 'email' : 'emp_id=$employeeId | company=${currentCompanyCode.value}'}');

      final result = await _loginRepository.getUserByCredentials(employeeId, password, email: email);
      _lastStatus = result.isSuccess ? null : result.status;

      if (result.isSuccess) {
        final employee = result.user!;
        currentUser.value = employee;

        final prefs = await SharedPreferences.getInstance();
        // D-147: employee code and company come from the sign-in reply (saved by the repository)
        employeeId = prefs.getString('wf_employee_code') ?? employeeId;
        currentCompanyCode.value = prefs.getString(prefCompanyCode) ?? currentCompanyCode.value;
        // v10.5 (audit 9): the code as the server knows it (not the typed text)
        await prefs.setString(prefUserId,          employeeId);
        if (email != null) {
          await WfSavedLogin.setLastEmail(email);   // D-147: filled in again after any sign-out
        } else {
          await WfSavedLogin.setLastCode(employeeId);   // v9.6: filled in again after any sign-out
        }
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
        // Contract (15 Oct): features.shops is dead on the server — removed.
        // ─────────────────────────────────────────────────────────────────

        debugPrint('✅ Login success: ${employee.emp_name} (${employee.job})');
        // owner (20 Oct): records kept from the old store app go out only for the same employee
        unawaited(WfWipe.afterSignInOnNewServer(prefs.getString(prefUserId) ?? employeeId));
        debugPrint('📦 end_time=${employee.end_time}  over_time=${employee.over_time}  shift=${employee.shift}');
        debugPrint('📦 allow_check_in_before_shift=${employee.allow_check_in_before_shift}  entry_time=${employee.entry_time}');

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
          loginError.value = result.errorMessage ?? (email != null ? 'Wrong email or password.' : 'Wrong employee code or password.');
          // v9.6: the remembered password is wrong (changed by HR / the employee) → removed at once
          if ((await WfSavedLogin.passwordFor(email ?? employeeId)) == password) {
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
          if (recheck) break;   // still waiting: the open wait screen tries again later
          final rejected = result.code == 'DEVICE_REJECTED';
          final wait = rejected ? null : (_deviceWait = Completer<bool>());
          // the credentials stay in this closure (memory only) while the wait screen is open
          Get.to<bool>(() => DeviceNotAuthorizedScreen(message: loginError.value, rejected: rejected,
                  recheck: rejected ? null : () => login(employeeId, password, email: email, recheck: true)),
              preventDuplicates: false)
              ?.then((ok) { if (wait != null && !wait.isCompleted) wait.complete(ok == true); });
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
  /// owner (19 Oct, MASVS auth): the side menu has no password to put in the vault — a plain
  /// remembered one ("Remember password" ticked) is moved in with one prompt; otherwise the
  /// employee is asked to sign in with the password, which offers fingerprint again.
  Future<String> enableBiometricLogin({BiometricModality? chosenModality}) async {
    biometricModality.value = chosenModality ?? await BiometricService.getPrimaryModality();
    final policy = await WfSignInPolicy.load();
    if (!policy.biometric || !policy.rememberPassword) return 'Your company does not allow fingerprint / face sign-in.';
    if (await WfSavedLogin.biometricKind() == null) {
      return 'This phone has no screen lock or no fingerprint / face enrolled. Set one up in the phone settings first.';
    }
    final err = await WfSavedLogin.enrollFromSaved(_enableReason);
    if (err == WfBioError.noPassword) {
      await WfAuth.secureDelete(WfSavedLogin.kBioAsked);   // the next password sign-in offers it
      return "Next time you sign in, type your password and tick 'Remember password' — "
          'the app will then offer $biometricLabel sign-in.';
    }
    if (err != WfBioError.none) return WfBioVault.messageFor(err, biometricLabel);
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
      // D-147: fingerprint / face sign-in is for the remembered email
      final code = await WfSavedLogin.lastEmail() ?? '';
      if (code.isEmpty || !await WfSavedLogin.biometricOn()) {
        await disableBiometricLogin();
        loginError.value = 'Please sign in with your password.';
        return false;
      }
      // owner (19 Oct, MASVS auth): the password exists in readable form only after the
      // fingerprint / face check (Keystore key + CryptoObject), and only for this call
      final r = await WfSavedLogin.unlockPassword(code, _authReason);
      if (r.error != WfBioError.none || r.password == null) {
        if (r.error == WfBioError.noPassword || WfBioVault.turnsOff(r.error)) isBiometricEnabled.value = false;
        loginError.value = WfBioVault.messageFor(r.error, _bioKind == 'both' ? 'Fingerprint / face' : biometricLabel);
        return false;
      }
      final ok = await login('', r.password!, email: code);   // the stored password goes only to /auth/sign-in
      if (!ok && _lastStatus == LoginStatus.wrongPassword) {
        // v9.6: the vault password is wrong (changed by HR / the employee) → removed at once
        await WfSavedLogin.forget();
        isBiometricEnabled.value = false;
        loginError.value = 'The saved password is no longer correct and was removed. Please type your password.';
      }
      return ok;
    } catch (_) {
      loginError.value = '$biometricLabel authentication failed. Please try again.';
      return false;
    }
  }

}