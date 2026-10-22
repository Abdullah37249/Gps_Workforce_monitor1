import '../../Services/wf_consent.dart';
import '../../Services/wf_company_demo.dart';
import '../../Services/wf_session_end.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_server_switch.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../Models/LoginModels/login_models.dart';

import '../../Services/remote_config_service.dart';
import '../../Services/wf_company_check.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_saved_login.dart';
import '../../Services/wf_company_logo.dart';
import '../../Services/wf_privacy.dart';
import '../../Services/wf_login_email_notice.dart';
import '../../Database/db_helper.dart';
import '../../constants.dart';

import '../../Services/wf_wipe.dart';

import '../../Services/wf_server.dart';
import '../../Services/wf_errors.dart';

class LoginRepository extends GetxService {

  static const String prefCachedEndTime = 'cached_end_time';
  static const String prefCachedOvertime = 'cached_overtime';
  static const String prefCachedShift = 'cached_shift';
  static const String prefCachedImageUrl = 'cached_image_url';
  static const String prefCachedDepId = 'cached_dep_id';
  static const String prefCachedAllowCheckInBeforeShift = 'cached_allow_check_in_before_shift';
  static const String prefCachedEntryTime = 'cached_entry_time';
  static const String prefCachedShiftType = 'cached_shift_type';
  static const String prefCachedWagers = 'cached_wagers';
  static const String prefCachedShiftSchedule = 'cached_shift_schedule';
  static const String prefCachedLeaveReports = 'cached_leave_reports';
  static const String currentAppVersion = "2.5";

  // ─────────────────────────────────────────────────────────────────────────
  // OFFLINE PREFETCH — Customers + Visits + Followups + Settings
  // ─────────────────────────────────────────────────────────────────────────

  // ── ✅ GPS Interval — persisted key, read by LocationBulkTracker on every tick ──
  static const String prefGpsIntervalSeconds = 'gps_post_interval_seconds';
  static const int _defaultGpsIntervalSeconds = 60;

  static String _gpsIntervalGetUrl(String empId, String companyCode) =>
      '${WfServer.mobile}/config';

  void _prefetchOfflineData(String empId, String empName, String companyCode) {
    // Fire-and-forget — login flow ka wait nahi karta
    unawaited(_prefetchGpsInterval(empId, companyCode));   // our server (/config)
    // v7: the next-phase modules still live on the old server (CRM visit list,
    // shops, TimeKeeper). Their data is preloaded ONLY for a company that has
    // the module switched on — nothing is sent to the old server otherwise.
    // v8.1: CRM, shops and TimeKeeper are hidden until built on our server —
    // nothing is preloaded for them (the old server is gone).
  }

  /// ✅ GPS interval prefetch — login ke waqt aur clock-in button pe call hota hai.
  /// Result SharedPreferences mein persist hota hai taake:
  ///   - App killed/background/foreground/recents — sab hालatों mein last-known
  ///     value se available rahe (native Kotlin service bhi isi key ko padh sake).
  ///   - Offline hone par jo value login ke waqt aayi thi wahi use ho.
  /// Fetch fail ho ya offline ho to EXISTING cached value ko chhera nahi jata —
  /// sirf tab default (60s) likha jata hai jab pehli baar koi value hi na ho.
  Future<int> _prefetchGpsInterval(String empId, String companyCode) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final uri = Uri.parse(_gpsIntervalGetUrl(empId, companyCode));
      debugPrint('📥 [PREFETCH] GPS interval GET: $uri');

      final response = await WfApi
          .legacyGet('gps_interval', uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final items = (data['items'] as List?) ?? [];

        int interval = _defaultGpsIntervalSeconds;
        if (items.isNotEmpty) {
          final j = items.first as Map<String, dynamic>;
          final raw = j['post_interval_seconds'] ?? j['POST_INTERVAL_SECONDS'];
          final parsed = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
          if (parsed != null && parsed >= 5) {
            interval = parsed;
          }
        }

        await prefs.setInt(prefGpsIntervalSeconds, interval);
        debugPrint('✅ [PREFETCH] GPS interval cached: ${interval}s');
        return interval;
      } else {
        debugPrint('⚠️ [PREFETCH] GPS interval GET failed: ${response.statusCode} — keeping cached value');
      }
    } catch (e) {
      debugPrint('❌ [PREFETCH] GPS interval prefetch error: $e — keeping cached value (offline-safe)');
    }

    // Offline / error → don't overwrite; ensure a value exists at least once
    final existing = prefs.getInt(prefGpsIntervalSeconds);
    if (existing == null) {
      await prefs.setInt(prefGpsIntervalSeconds, _defaultGpsIntervalSeconds);
      return _defaultGpsIntervalSeconds;
    }
    return existing;
  }

  /// ✅ Public — called from the Clock-In button. Reads current user's
  /// emp_id/company_code from SharedPreferences and re-fetches the interval.
  /// Safe to call even if offline — falls back to cached value internally.
  Future<int> refreshGpsIntervalForCurrentUser() async {
    final prefs = await SharedPreferences.getInstance();
    final empId = prefs.get('emp_id')?.toString() ??
        prefs.getString('flutter.emp_id') ??
        '';
    final companyCode = prefs.getString('company_code') ??
        prefs.getString('flutter.company_code') ??
        '';

    if (empId.isEmpty || companyCode.isEmpty) {
      debugPrint('⚠️ [GPS INTERVAL] Cannot refresh — empId/companyCode missing from prefs');
      return prefs.getInt(prefGpsIntervalSeconds) ?? _defaultGpsIntervalSeconds;
    }

    return _prefetchGpsInterval(empId, companyCode);
  }

  /// ✅ Customers prefetch

  /// ✅ Visits prefetch

  /// ✅ Followups prefetch

  /// ✅ Settings prefetch

  /// ✅ Shops prefetch — cached at login so Shop Visit works offline.

  // ─────────────────────────────────────────────────────────────────────────
  // LEAVE REPORTS CACHE
  // ─────────────────────────────────────────────────────────────────────────

  // ─────────────────────────────────────────────────────────────────────────
  // DEVICE TOKEN — Single Device Login
  // ─────────────────────────────────────────────────────────────────────────

  // ─────────────────────────────────────────────────────────────────────────
  // NIGHT / DAY SHIFT DETECTION HELPERS
  // ─────────────────────────────────────────────────────────────────────────

  Future<VersionCheckResult> isCompanyVersionValid(String companyCode) async {
    try {
      // POST /company { "companyCode": ... } (Mobile API v1 §4.1) — never GET.
      final result = await WfCompanyCheck.check(companyCode);
      if (!result.ok) {
        return VersionCheckResult.error(result.message);
      }
      final Map<String, dynamic> companyData = result.company!;

      dynamic versionValue = companyData['version'];
      String companyVersion = versionValue?.toString() ?? '';

      if (companyVersion.endsWith('.0')) {
        companyVersion = companyVersion.substring(0, companyVersion.length - 2);
      }

      // ── CRM flag ─────────────────────────────────────────────────────────
      final rawCrm = (companyData['crm'] ?? companyData['CRM'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final hasCrm = rawCrm == 'y' || rawCrm == 'yes' || rawCrm == '1' || rawCrm == 'true';
      // v8.1: CRM / shop visits come only from /config.features (WfModules.apply).
      debugPrint('🏷️ [CRM] company field ignored: $hasCrm');
      debugPrint('🏷️ [CRM] raw="$rawCrm"  enabled=$hasCrm');
      // ─────────────────────────────────────────────────────────────────────

      // ── SHOP VISIT flag ───────────────────────────────────────────────────
      // Mapped from DB column: SHOP_VISIT (VARCHAR2) on REGISTERED_COMPANIES.
      // ORDS returns it as lowercase key "shop_visit" in the JSON.
      // Truthy values: 'y', 'yes', '1', 'true' (case-insensitive).
      // Read back in LoginViewModel to show/hide the Add Shop / Shop Visit tabs.
      final rawShopVisit = (companyData['shop_visit'] ?? companyData['SHOP_VISIT'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final hasShopVisit = rawShopVisit == 'y' || rawShopVisit == 'yes' || rawShopVisit == '1' || rawShopVisit == 'true';
      // v8.1: ignored (WfModules.apply)
      debugPrint('🏬 [SHOP VISIT] raw="$rawShopVisit"  enabled=$hasShopVisit');
      // ─────────────────────────────────────────────────────────────────────

      // The new server sends no version field; it enforces the build itself
      // through X-App-Build / 426 (Mobile API v1 §11).
      // v8.1: no hard-coded app version here; the server enforces the minimum
      // build with 426 and /config.app (update_check_service.dart).
      final isValid = companyVersion.isEmpty;

      if (isValid) {
        return VersionCheckResult.valid();
      } else {
        return VersionCheckResult.mismatch(
          appVersion: currentAppVersion,
          requiredVersion: companyVersion,
        );
      }
    } catch (e) {
      return VersionCheckResult.error('Could not verify app version.');
    }
  }

  /// D-147: [email] = email sign-in (the company comes from the reply); without it the old
  /// company code + employee code sign-in of the legacy window ([userId] + the saved company).
  Future<LoginResult> getUserByCredentials(String userId, String password, {String? email}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var savedCompanyCode = email != null ? '' : prefs.getString(prefCompanyCode) ?? '';

      if (email == null) {
        if (savedCompanyCode.isEmpty) {
          return LoginResult.noCompany();
        }

        final versionCheck = await isCompanyVersionValid(savedCompanyCode);
        if (!versionCheck.isValid) {
          return LoginResult.versionMismatch(versionCheck.message);
        }
      }

      // ── POST /auth/sign-in (Mobile API v1 §4.2) ─────────────────────────
      // The server checks the password and returns a token; the phone no
      // longer downloads employees or compares passwords.
      final signIn = await WfAuth.signIn(
        email: email,
        companyCode: savedCompanyCode,
        employeeCode: userId,
        password: password,
      );

      if (!signIn.ok) {
        // v7: this phone is not (or no longer) authorized for the employee
        if (signIn.code == 'DEVICE_NOT_AUTHORIZED' || signIn.code == 'DEVICE_REJECTED') {
          return LoginResult.deviceConflict(signIn.message, signIn.code);
        }
        // v10.5 (audit 9, D-96): a wrong code / password is its own result (a remembered password is removed)
        if (signIn.code == 'INVALID_CREDENTIALS') return LoginResult.wrongPassword();
        if (signIn.code == 'PASSWORD_INCORRECT') return LoginResult.wrongPassword(signIn.message);   // D-147
        return LoginResult.serverMessage(signIn.message);
      }

      // D-147: the company and employee code come from the reply — stored where the company-code
      // step stored them, so every record keeps its company tag
      final reply = signIn.reply;
      if (reply.employeeCode != null) userId = reply.employeeCode!;
      if (reply.companyCode != null) savedCompanyCode = reply.companyCode!;
      await saveCompanyFromReply(prefs, reply, oldId: email == null);

      final emp = signIn.employee!;

      // v10.10 (D-86): with consent outstanding nothing is recorded until it is accepted. Set
      // before any other call: while it is set the app sends nothing but the consent calls
      // (Work-Force finding #2: /config and /attendance/verify went out and got 409s).
      if (signIn.consentRequired) {
        await WfConsent.markRequired(prefs);
      } else {
        await prefs.setBool(WfConsent.kRequired, false);
        unawaited(WfConsent.applyCrashReporting(prefs));   // owner (19 Oct, MASVS privacy)
      }

      // GET /config right after sign-in (guide B.3.5): shift, overtime,
      // geofencing, tracking — written to the old cached_* prefs as well.
      final cfg = await WfConfig.load(force: true);
      final cfgEmail = WfSignInReply.loginEmailOfConfig(cfg);   // D-147: /config employee.loginEmail
      if (cfgEmail != null) await prefs.setString(kLoginEmail, cfgEmail);
      final Map<String, dynamic> legacy = cfg != null
          ? WfConfig.legacyItems('employee', cfg).first
          : <String, dynamic>{};
      String? nz(dynamic v) => (v == null || v.toString().isEmpty) ? null : v.toString();

      // v10.5 (audit 9): the old numeric id field is filled from the server's code (EMP-0007 → 7),
      // so code reading the int `emp_id` never sees 0; the real identity is wf_employee_id / _code.
      final codeDigits = int.tryParse((emp['code']?.toString() ?? userId).replaceAll(RegExp(r'[^0-9]'), ''));
      final user = LoginModels(
        emp_id: codeDigits,
        emp_name: emp['name']?.toString(),
        job: emp['designation']?.toString(),
        company_code: savedCompanyCode,
        image_url: emp['photoUrl']?.toString(),
        geo_fencing: nz(legacy['geo_fencing']) ?? 'yes',
        end_time: nz(legacy['END_TIME']),
        entry_time: nz(legacy['ENTRY_TIME']),
        over_time: nz(legacy['OVER_TIME']) ?? 'no',
        shift: nz(legacy['SHIFT']),
        allow_check_in_before_shift: nz(legacy['ALLOW_CHECK_IN_BEFORE_SHIFT']) ?? 'no',
        timekeeper: 'no',
      );
      await prefs.remove(WfApi.kAuthExpired);
      await WfApi.clearPendingSignOut(prefs);
      await WfServerSwitch.settle();   // 22 Oct: this sign-in belongs to this server (read at the next start)

      await prefs.setString('wf_employee_id', emp['id']?.toString() ?? '');
      await prefs.setString('wf_employee_code', emp['code']?.toString() ?? userId);
      await prefs.setString('wf_employee_department', emp['department']?.toString() ?? '');
      await prefs.setBool('wf_must_change_password', signIn.mustChangePassword);
      if (user.image_url != null && user.image_url!.isNotEmpty) {
        await prefs.setString(prefCachedImageUrl, user.image_url!);
      }
      debugPrint('✅ [LOGIN] Signed in on new server: ${user.emp_name}');

      // ── Refresh location cache at every successful login ──────────────
      fetchAndCacheLocations(userId, savedCompanyCode);
      _fetchAndCacheShiftSchedule(userId, savedCompanyCode);

      // ── ✅ Prefetch Customers + Visits + Followups + Settings + Leave Reports ──────────
      _prefetchOfflineData(userId, user.emp_name ?? '', savedCompanyCode);

      return LoginResult.success(user);
    } catch (e, st) {
      // Not a network problem: show the real reason instead of "could not connect".
      debugPrint('❌ [LOGIN] Unexpected error: $e\n$st');
      if (e is SocketException || e is TimeoutException) return LoginResult.networkError();
      // owner (19 Oct, errors): the exception stays in the log; the screen gets the mapper's words.
      return LoginResult.serverMessage(WfErrors.text(e));
    }
  }

  /// D-147: company code / id / name of the sign-in reply into the company-code step's places,
  /// then (email sign-in) POST /company once for the sign-in choices, logo and privacy link.
  /// After an old-ID sign-in the login email (or that it is missing) is noted for Home.
  Future<void> saveCompanyFromReply(SharedPreferences prefs, WfSignInReply reply, {required bool oldId}) async {
    final code = reply.companyCode;
    if (code != null) {
      if (!oldId) await WfSavedLogin.companyChosen(code);   // no sign-in carried over from another company
      await prefs.setString(prefCompanyCode, code);
      await prefs.setString('company_code', code);   // read by older screens / services
      await prefs.setString(prefWorkspaceName, 'gps_workforce');
      DBHelper.setCompanyCode(code);
    }
    if (reply.companyName != null) await prefs.setString(prefCompanyName, reply.companyName!);
    if (reply.companyId != null) await prefs.setString(kCompanyId, reply.companyId!);
    if (reply.demo != null) await WfCompanyDemo.set(reply.demo!);   // §33
    if (reply.loginEmail != null) await prefs.setString(kLoginEmail, reply.loginEmail!);
    if (oldId) {
      await WfLoginEmailNotice.note(prefs, reply);
    } else if (code != null) {
      try {
        final r = await WfCompanyCheck.check(code);   // saves the sign-in choices (WfSignInPolicy)
        if (r.ok && r.company != null) {
          await WfCompanyLogo.noteCompany(r.company!, code);
          await WfPrivacy.note(r.company!);
          if (reply.demo == null) await WfCompanyDemo.note(r.company!);   // §33
          if (reply.companyName == null && r.company!['name'] != null) {
            await prefs.setString(prefCompanyName, '${r.company!['name']}');
          }
        }
      } catch (_) {}
    }
  }

  /// D-147: company.id of the sign-in reply, and the email the employee signs in with.
  static const kCompanyId = 'wf_company_id';
  static const kLoginEmail = 'wf_login_email';

  Future<void> fetchAndCacheLocations(String empId, String companyCode) async {
    try {
      final locationUrl = '${WfServer.mobile}/config';

      final response = await WfApi.legacyGet('geofence', Uri.parse(locationUrl),
        headers: {'Content-Type': 'application/json'},
      ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final items = (data['items'] ?? []) as List<dynamic>;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('cached_locations', jsonEncode(items));
        await prefs.setString('cached_locations_emp_id', empId);
      }
    } catch (e) {
      debugPrint('⚠️ [LOCATION CACHE] Failed: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // DAY-WISE SHIFT SCHEDULE
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> refreshShiftSchedule(String empId, String companyCode) =>
      _fetchAndCacheShiftSchedule(empId, companyCode);

  String _extractFirstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k]?.toString().trim() ?? '';
      if (v.isNotEmpty && v != 'null') return v;
    }
    return '';
  }

  Future<void> _fetchAndCacheShiftSchedule(
      String empId, String companyCode) async {
    try {
      // Audit 2: no emp_id / company_code — the token identifies the employee
      final uri = Uri.parse('${WfServer.mobile}/config');

      debugPrint('📡 [SHIFT SCHEDULE] Fetching: $uri');

      final response = await WfApi
          .legacyGet('shift', uri)
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [SHIFT SCHEDULE] Non-200: ${response.statusCode} — old times unchanged');
        return;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];

      if (items.isEmpty) {
        debugPrint('⚠️ [SHIFT SCHEDULE] No shift data for emp=$empId — using old flat times');
        return;
      }

      const Map<String, String> dayMap = {
        'MON': 'Monday', 'TUE': 'Tuesday', 'WED': 'Wednesday',
        'THU': 'Thursday', 'FRI': 'Friday', 'SAT': 'Saturday',
        'SUN': 'Sunday',
      };

      final Map<String, dynamic> scheduleMap = {};

      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      debugPrint('[SHIFT SCHEDULE] 🔍 Raw API keys (first row): ${items.isNotEmpty ? (items[0] as Map).keys.toList() : "N/A"}');

      for (final item in items) {
        final map = item as Map<String, dynamic>;
        final String raw = (map['DAY_OF_WEEK'] ?? map['day_of_week'] ?? '')
            .toString().toUpperCase().trim();
        final String day = dayMap[raw] ?? raw;
        if (day.isEmpty) continue;

        final String bStart = _extractFirstNonEmpty(map, const [
          'break_start', 'BREAK_START',
        ]);
        final String bEnd = _extractFirstNonEmpty(map, const [
          'break_end', 'BREAK_END',
        ]);

        scheduleMap[day] = {
          'working': (map['IS_WORKING_DAY'] ?? map['is_working_day'] ?? 'Yes').toString(),
          'start_time': (map['START_TIME'] ?? map['start_time'] ?? '').toString(),
          'end_time': (map['END_TIME'] ?? map['end_time'] ?? '').toString(),
          'spans_midnight': (map['SPANS_MIDNIGHT'] ?? map['spans_midnight'] ?? 'No').toString(),
          'break_start': bStart,
          'break_end': bEnd,
        };

        debugPrint('[SHIFT SCHEDULE] 📅 $day'
            ' | shift: ${scheduleMap[day]!['start_time']}–${scheduleMap[day]!['end_time']}'
            ' | break: ${bStart.isNotEmpty ? bStart : "N/A"}–${bEnd.isNotEmpty ? bEnd : "N/A"}'
            ' | working: ${scheduleMap[day]!['working']}');
      }
      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefCachedShiftSchedule, jsonEncode(scheduleMap));
      debugPrint('✅ [SHIFT SCHEDULE] Cached ${scheduleMap.length} days for emp=$empId');
      debugPrint('[SHIFT SCHEDULE] 🗓️ Full cached schedule: ${jsonEncode(scheduleMap)}');
    } catch (e) {
      debugPrint('⚠️ [SHIFT SCHEDULE] Failed (offline?): $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // FULL EMPLOYEE DATA LIVE REFRESH
  // ─────────────────────────────────────────────────────────────────────────
  /// Returns the fresh [LoginModels] for the employee, or null when the
  /// request failed / employee not found (existing local data is left intact).
  /// Existing `await` callers keep working unchanged; FcmService uses the value.
  Future<LoginModels?> refreshEmployeeDataIfOnline(String userId, String companyCode) async {
    try {
      final apiUrl = '${WfServer.mobile}/me';
      debugPrint('📡 [EMP REFRESH] Fetching: $apiUrl');

      final response = await WfApi
          .legacyGet('employee', Uri.parse(apiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [EMP REFRESH] Non-200: ${response.statusCode}');
        return null;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];
      final int? userIdInt = int.tryParse(userId);

      // owner (19 Oct, MASVS): the plaintext `cached_employees_<company>` copy of whole employee rows
      // (old rows carried portal_password) is no longer written. Nothing reads it any more —
      // getUserByCredentials signs in on the server (POST /auth/sign-in), no offline password
      // check — and the fields the app needs are saved one by one below. An old copy is removed.
      {
        final p = await SharedPreferences.getInstance();
        await p.remove('cached_employees_$companyCode');
      }

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final user = LoginModels.fromJson(map);

        // Run 2 (F66): the rows come from this phone's own /config (WfConfig.legacyItems) — one
        // row, the signed-in employee, with no numeric emp_id. The old numeric match never hit.
        final bool idMatches = map['emp_id'] == null ||
            (userIdInt != null
                ? user.emp_id == userIdInt
                : user.emp_id.toString() == userId) ||
            (map['emp_code']?.toString() == userId);

        if (!idMatches) continue;

        final prefs = await SharedPreferences.getInstance();

        if (user.end_time != null && user.end_time!.isNotEmpty) {
          await prefs.setString(prefCachedEndTime, user.end_time!);
        }
        await prefs.setString(
          prefCachedOvertime,
          (user.over_time != null && user.over_time!.isNotEmpty)
              ? user.over_time!
              : 'no',
        );
        if (user.shift != null && user.shift!.isNotEmpty) {
          await prefs.setString(prefCachedShift, user.shift!);
        }
        if (user.image_url != null && user.image_url!.isNotEmpty) {
          await prefs.setString(prefCachedImageUrl, user.image_url!);
        }
        if (user.dep_id != null && user.dep_id!.isNotEmpty) {
          await prefs.setString(prefCachedDepId, user.dep_id!);
        }
        await prefs.setString(
          prefCachedAllowCheckInBeforeShift,
          user.allow_check_in_before_shift ?? 'no',
        );
        debugPrint('📦 [EMP REFRESH] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
        if (user.entry_time != null && user.entry_time!.isNotEmpty) {
          await prefs.setString(prefCachedEntryTime, user.entry_time!);
        }
        debugPrint('📦 [EMP REFRESH] entry_time: ${user.entry_time}');

        debugPrint('✅ [EMP REFRESH] All fields updated for emp=$userId');
        return user;
      }

      debugPrint('⚠️ [EMP REFRESH] Employee $userId not found in response');
      return null;
    } catch (e) {
      debugPrint('⚠️ [EMP REFRESH] Failed (offline?): $e');
      return null;
    }
  }

  Future<String?> refreshOvertimeIfOnline(String userId, String companyCode) async {
    try {
      final apiUrl = '${WfServer.mobile}/me';
      debugPrint('📡 [OVERTIME REFRESH] Fetching: $apiUrl');

      final response = await WfApi
          .legacyGet('employee', Uri.parse(apiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [OVERTIME REFRESH] Non-200 status: ${response.statusCode}');
        return null;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];
      final int? userIdInt = int.tryParse(userId);

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final user = LoginModels.fromJson(map);

        // Run 2 (F66): the rows come from this phone's own /config (WfConfig.legacyItems) — one
        // row, the signed-in employee, with no numeric emp_id. The old numeric match never hit.
        final bool idMatches = map['emp_id'] == null ||
            (userIdInt != null
                ? user.emp_id == userIdInt
                : user.emp_id.toString() == userId) ||
            (map['emp_code']?.toString() == userId);

        if (!idMatches) continue;

        final String newOvertime =
        (user.over_time != null && user.over_time!.isNotEmpty)
            ? user.over_time!
            : 'no';

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(prefCachedOvertime, newOvertime);
        debugPrint('✅ [OVERTIME REFRESH] Saved latest overtime: $newOvertime');
        return newOvertime;
      }

      debugPrint('⚠️ [OVERTIME REFRESH] Employee $userId not found in API response');
      return null;
    } catch (e) {
      debugPrint('⚠️ [OVERTIME REFRESH] Failed (offline?): $e');
      return null;
    }
  }

  Future<void> checkServerLogout(String empId, String companyCode) async {
    // v7: the server signed this phone out (another authorized phone signed in,
    // or the administrator revoked this phone) — sign out here WITHOUT a clock-out.
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(WfApi.kDeviceSignedOut);
      if (raw != null) {
        await prefs.remove(WfApi.kDeviceSignedOut);
        final m = jsonDecode(raw) as Map;
        await performDeviceSignOut(m['message']?.toString() ?? 'You were signed out on this phone.');
        return;
      }
    } catch (e) {
      debugPrint('⚠️ [DEVICE SIGN-OUT] $e');
    }
    try {
      final uri = Uri.parse(
        '${WfServer.mobile}/heartbeat',
      );

      final response = await WfApi
          .legacyLogoutCheck(uri)
          .timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [LOGOUT CHECK] Non-200 — skipping');
        return;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];

      debugPrint('📡 [LOGOUT CHECK] Items count: ${items.length}');

      if (items.isEmpty) {
        debugPrint('📡 [LOGOUT CHECK] No records found — no logout');
        return;
      }

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        debugPrint('📡 [LOGOUT CHECK] Record: $map');
      }

      Map<String, dynamic>? latestRecord;
      DateTime? latestTimestamp;

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final tsRaw = (map['REQUEST_TIMESTAMP'] ?? map['request_timestamp'] ?? '').toString().trim();
        if (tsRaw.isEmpty) continue;
        try {
          final ts = DateTime.parse(tsRaw);
          if (latestTimestamp == null || ts.isAfter(latestTimestamp)) {
            latestTimestamp = ts;
            latestRecord = map;
          }
        } catch (_) {
          debugPrint('⚠️ [LOGOUT CHECK] Could not parse timestamp: $tsRaw');
        }
      }

      if (latestRecord == null) {
        debugPrint('⚠️ [LOGOUT CHECK] No valid timestamp found — no logout');
        return;
      }

      final latestStatus = (latestRecord['STATUS'] ?? latestRecord['status'] ?? '').toString().trim().toLowerCase();
      debugPrint('📡 [LOGOUT CHECK] Latest REQUEST_TIMESTAMP: $latestTimestamp');
      debugPrint('📡 [LOGOUT CHECK] Latest STATUS value: "$latestStatus"');

      if (latestStatus == 'requested') {
        // One-shot: a logout request is acted on ONCE. If the PUT that marks
        // it Completed fails, the same record must not log the user out on
        // every launch. Also ignore requests made before the current login.
        final prefs = await SharedPreferences.getInstance();
        final String tsKey = latestTimestamp!.toIso8601String();
        final String? handled = prefs.getString(prefHandledLogoutTs);
        final DateTime? lastLogin = DateTime.tryParse(prefs.getString('last_login_at') ?? '');
        if (handled == tsKey) {
          debugPrint('📡 [LOGOUT CHECK] Request $tsKey already handled — ignoring');
          return;
        }
        if (lastLogin != null && !latestTimestamp.isAfter(lastLogin)) {
          debugPrint('📡 [LOGOUT CHECK] Request $tsKey is older than current login ($lastLogin) — ignoring');
          await prefs.setString(prefHandledLogoutTs, tsKey);
          return;
        }
        debugPrint('🔒 [LOGOUT CHECK] Latest STATUS=Requested — logging out emp=$empId');
        await prefs.setString(prefHandledLogoutTs, tsKey);
        await _updateLogoutRecord(latestRecord);
        // Owner (17 Oct) + Work-Force: NO clock-out from this phone — send everything unsent, then sign out
        await _performForcedLogout();
      } else {
        debugPrint('📡 [LOGOUT CHECK] Latest STATUS is not Requested — no logout');
      }
    } catch (e) {
      debugPrint('⚠️ [LOGOUT CHECK] Exception: $e');
    }
  }

  Future<void> _updateLogoutRecord(Map<String, dynamic> record) async {
    try {
      final id = record['ID'] ?? record['id'];
      final companyCode = record['COMPANY_CODE'] ?? record['company_code'];
      if (id == null) {
        debugPrint('⚠️ [LOGOUT UPDATE] ID not found in record — skipping PUT');
        return;
      }

      final uri = Uri.parse(
        '${WfServer.mobile}/heartbeat',
      );

      final body = jsonEncode({
        'id': id,
        'status': 'Completed',
        'company_code': companyCode,
      });

      debugPrint('📡 [LOGOUT UPDATE] PUT calling: $uri');
      debugPrint('📡 [LOGOUT UPDATE] Body: $body');

      final response = await WfApi
          .legacyLogoutAck(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: body,
      )
          .timeout(const Duration(seconds: 10));

      debugPrint('📡 [LOGOUT UPDATE] Response code: ${response.statusCode}');
      debugPrint('📡 [LOGOUT UPDATE] Response body: ${response.body}');

      if (response.statusCode == 200 || response.statusCode == 204) {
        debugPrint('✅ [LOGOUT UPDATE] STATUS=Completed aur ACTUAL_TIMESTAMP updated for ID=$id');
      } else {
        debugPrint('⚠️ [LOGOUT UPDATE] Failed — status: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('⚠️ [LOGOUT UPDATE] Exception: $e');
    }
  }

  static const String prefHandledLogoutTs = 'handled_logout_request_ts';

  /// §9.3 SIGN_OUT / SIGNED_IN_ELSEWHERE (owner, 17 Oct): no clock-out — send everything unsent
  /// first (retried), then end the token on the server with what is still on the phone; anything
  /// that still could not go is kept for the send-only pass.
  Future<void> _performForcedLogout() async => WfWipe.signOutAndWipe(
      // D-132 (19 Oct): the server's own reason and "ended your shift at …" when it clocked out
      message: await WfSessionEnd.keptMessage() ?? 'Your administrator signed you out on this phone.',
      tellServer: true, askUnsent: false,
      reason: 'pending sign-out: ${(await SharedPreferences.getInstance()).getString(WfApi.kPendingSignOutWhy) ?? 'server request'}');

  /// v7: the server ended this phone's session (401 SIGNED_IN_ELSEWHERE /
  /// DEVICE_REVOKED). Tracking stops and the phone signs out locally; NO
  /// clock-out is sent — the attendance session belongs to the employee and
  /// continues on the other phone (or is closed by HR).
  static Future<void> performDeviceSignOut(String message) =>
      // v9.3 (§19.8): stop everything and delete everything of the employee, then the message
      WfWipe.signOutAndWipe(message: message, reason: 'device signed out (401 SIGNED_IN_ELSEWHERE / DEVICE_REVOKED / APP_ACCESS_OFF)');
}

enum LoginStatus { success, notInCompany, wrongPassword, noCompany, networkError, versionMismatch, deviceConflict, serverMessage }

class LoginResult {
  final LoginStatus status;
  final LoginModels? user;
  final String? companyCode;
  final String? errorMessage;
  final String? code;   // server error code (v7: DEVICE_NOT_AUTHORIZED / DEVICE_REJECTED)

  LoginResult._({required this.status, this.user, this.companyCode, this.errorMessage, this.code});

  factory LoginResult.success(LoginModels user) =>
      LoginResult._(status: LoginStatus.success, user: user);

  factory LoginResult.notInCompany(String code) =>
      LoginResult._(status: LoginStatus.notInCompany, companyCode: code);

  factory LoginResult.wrongPassword([String? message]) =>
      LoginResult._(status: LoginStatus.wrongPassword, errorMessage: message);

  factory LoginResult.noCompany() =>
      LoginResult._(status: LoginStatus.noCompany);

  factory LoginResult.networkError() =>
      LoginResult._(status: LoginStatus.networkError);

  factory LoginResult.versionMismatch([String? message]) =>
      LoginResult._(status: LoginStatus.versionMismatch, errorMessage: message);

  /// v7: DEVICE_NOT_AUTHORIZED / DEVICE_REJECTED with the server's message.
  factory LoginResult.deviceConflict([String? message, String? code]) =>
      LoginResult._(status: LoginStatus.deviceConflict, errorMessage: message, code: code);

  /// Error text from the new server (Mobile API v1 §4.2).
  factory LoginResult.serverMessage(String message) =>
      LoginResult._(status: LoginStatus.serverMessage, errorMessage: message);

  bool get isSuccess => status == LoginStatus.success;
}

class VersionCheckResult {
  final bool isValid;
  final String message;

  VersionCheckResult._({required this.isValid, required this.message});

  factory VersionCheckResult.valid() =>
      VersionCheckResult._(isValid: true, message: '');

  factory VersionCheckResult.mismatch({
    required String appVersion,
    required String requiredVersion,
  }) =>
      VersionCheckResult._(
        isValid: false,
        message: 'App version mismatch. Please update the app.',
      );

  factory VersionCheckResult.error(String reason) =>
      VersionCheckResult._(isValid: false, message: reason);
}