import '../ui/app_strings.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../Services/wf_location_settings.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Models/short_break_model.dart';
import '../Repositories/short_break_repository.dart';
import '../Services/wf_api.dart';
import '../Services/wf_breaks.dart';
import '../Services/wf_break_limits.dart';
import '../Services/wf_geo_fence.dart';

import '../ui/app_toast.dart';
import '../Services/wf_policy.dart';
import '../Services/wf_short_break_reminders.dart';

/// Run 1 (B3): the countdown / elapsed pair from the wall clock, so it can never
/// freeze or drift (a cancelled timer, a sleeping phone).
({int remaining, int elapsed}) shortBreakClock(DateTime start, int maxSeconds, DateTime now) {
  var elapsed = now.difference(start).inSeconds;
  if (elapsed < 0) elapsed = 0;
  final remaining = maxSeconds - elapsed;
  return (remaining: remaining < 0 ? 0 : remaining, elapsed: elapsed > maxSeconds ? maxSeconds : elapsed);
}

/// Run 1 (#18): the screen shows a short break as running, but the break queue
/// (WfBreaks, which the app-wide "expire if due" also ends) has none — the break
/// was ended elsewhere and the screen must close it too.
bool shortBreakEndedElsewhere({required bool screenOnBreak, required bool ending, required Map<String, dynamic>? queueCurrent}) {
  if (!screenOnBreak || ending) return false;
  if (queueCurrent == null) return true;
  return '${queueCurrent['type'] ?? ''}' != 'short';
}

class ShortBreakViewModel extends GetxController {
  // ── Repository ─────────────────────────────────────────────────────────────
  final _repo = ShortBreakRepository();

  // ── Observable state ───────────────────────────────────────────────────────
  final RxList<ShortBreakModel> breakPolicies    = <ShortBreakModel>[].obs;
  final RxBool   isLoading                       = false.obs;
  final RxBool   isOnShortBreak                  = false.obs;
  final RxBool   isEndingBreak                   = false.obs;
  /// E2E 21 Nov: the break being started (location check + fix take ~4 s; the card said "Start"
  /// all that time) — its card shows "Starting…". Null when none.
  final RxnString startingType = RxnString();

  /// Countdown remaining (formatted "MM:SS")
  final RxString timerDisplay                    = ''.obs;
  /// Elapsed since break started (formatted "MM:SS")
  final RxString elapsedDisplay                  = ''.obs;

  final RxString activeBreakType                 = ''.obs;
  final RxString statusMessage                   = ''.obs;

  // ── Internal break session data ────────────────────────────────────────────
  ShortBreakModel? _activeBreak;
  DateTime?        _breakStartTime;
  String?          _startTimestamp;
  double?          _startLat;
  double?          _startLng;

  Timer?   _countdownTimer;
  Timer?   _geofenceTimer;
  int      _remainingSeconds = 0;
  int      _elapsedSeconds   = 0;

  // ── Cached user info ───────────────────────────────────────────────────────
  String _empId       = '';
  String _empName     = '';
  String _companyCode = '';
  String _depId       = '';

  // ── Geo-fence settings ─────────────────────────────────────────────────────
  bool   _geofenceEnabled = false;
  double _fenceLat        = 0;
  double _fenceLng        = 0;
  double _fenceRadius     = WfPolicy.shortBreakRadiusM.toDouble(); // metres (/config shortBreak.radiusM, else 100)

  // ── SharedPrefs keys for active session persistence ────────────────────────
  // These keys survive app kill/background so the timer can resume correctly.
  static const String _kSessionActive     = 'sb_session_active';
  static const String _kSessionBreakType  = 'sb_session_break_type';
  static const String _kSessionStartTs    = 'sb_session_start_ts';
  static const String _kSessionMaxSeconds = 'sb_session_max_seconds';
  static const String _kSessionStartLat   = 'sb_session_start_lat';
  static const String _kSessionStartLng   = 'sb_session_start_lng';

  // ── Lifecycle ──────────────────────────────────────────────────────────────
  @override
  void onInit() {
    super.onInit();
    _loadUserData().then((_) => _loadTodayBreaks());
  }

  @override
  void onClose() {
    _countdownTimer?.cancel();
    _geofenceTimer?.cancel();
    super.onClose();
  }

  // ── Load user data from SharedPreferences ─────────────────────────────────
  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();

    debugPrint('');
    debugPrint('════════════════════════════════════════════════════════');
    debugPrint('🔑 [SB-VM] _loadUserData() — reading SharedPreferences');

    // ── emp_id: try every possible key ──────────────────────────────────────
    _empId = _firstNonEmpty(prefs, [
      'emp_id', 'userId', 'empId', 'user_id',
      'employee_id', 'employeeId', 'EMP_ID',
    ]);
    debugPrint('🔑 [SB-VM] emp_id resolved      = "$_empId"');

    // ── emp_name ─────────────────────────────────────────────────────────────
    _empName = _firstNonEmpty(prefs, [
      'emp_name', 'userName', 'empName', 'name',
      'user_name', 'fullName', 'full_name',
    ]);
    debugPrint('🔑 [SB-VM] emp_name resolved     = "$_empName"');

    // ── company_code: try every possible key ─────────────────────────────────
    _companyCode = _firstNonEmpty(prefs, [
      'company_code', 'companyCode', 'CompanyCode',
      'COMPANY_CODE', 'company', 'comp_code',
    ]);
    debugPrint('🔑 [SB-VM] company_code resolved = "$_companyCode"');

    // ── dep_id: try every possible key ───────────────────────────────────────
    _depId = _firstNonEmpty(prefs, [
      'cached_dep_id', 'dep_id', 'depId', 'DEP_ID',
      'department_id', 'departmentId', 'dept_id', 'deptId',
    ]);
    debugPrint('🔑 [SB-VM] dep_id resolved       = "$_depId"');

    // ── Diagnosis ────────────────────────────────────────────────────────────
    debugPrint('');
    // Run 2 (F66): dep_id is no longer used (the break policy comes from /config) — not an error
    if (_companyCode.isEmpty) {
      debugPrint('❌ [SB-VM] company_code is EMPTY — none of the known keys matched');
      debugPrint('   → Look at the ALL key-value dump above and find the correct key');
      debugPrint('   → Add it to the _firstNonEmpty list for company_code');
    }
    if (_depId.isNotEmpty && _companyCode.isNotEmpty) {
      debugPrint('✅ [SB-VM] Both depId and companyCode resolved — will fetch policy');
    }
    debugPrint('════════════════════════════════════════════════════════');
    debugPrint('');

    _loadGeoFenceSettings(prefs);

    // ── Restore active break session if app was killed/backgrounded ──────────
    await _restoreActiveSession(prefs);

    // v7.1: the break policy comes from OUR server's /config (the sign-in token
    // identifies the employee) — no dep_id / company_code needed any more.
    fetchBreakPolicy();
  }

  /// Returns the first non-empty string value found among the given [keys].
  /// Uses prefs.get() (not getString) to safely handle keys stored as int/bool.
  String _firstNonEmpty(SharedPreferences prefs, List<String> keys) {
    for (final key in keys) {
      final raw = prefs.get(key); // works for String, int, bool, double
      if (raw == null) continue;
      final val = raw.toString().trim();
      if (val.isNotEmpty) {
        debugPrint('   ✅ key "$key" = "$val" (type: ${raw.runtimeType})');
        return val;
      }
    }
    return '';
  }

  void _loadGeoFenceSettings(SharedPreferences prefs) {
    try {
      final cached = prefs.getString('cached_locations');
      if (cached == null || cached.isEmpty) return;

      final items = jsonDecode(cached) as List<dynamic>;
      if (items.isEmpty) return;

      final loc = items.first as Map<String, dynamic>;

      final lat = double.tryParse(
        (loc['latitude'] ?? loc['LATITUDE'] ?? loc['lat'] ?? '0').toString(),
      );
      final lng = double.tryParse(
        (loc['longitude'] ?? loc['LONGITUDE'] ?? loc['lng'] ?? '0').toString(),
      );
      final radius = double.tryParse(
        (loc['radius'] ?? loc['RADIUS'] ?? '100').toString(),
      );

      final geofenceFlag =
      (loc['geofence_enabled'] ?? loc['GEOFENCE_ENABLED'] ?? '').toString().toLowerCase();

      if (lat != null && lng != null && lat != 0 && lng != 0) {
        _fenceLat        = lat;
        _fenceLng        = lng;
        _fenceRadius     = radius ?? WfPolicy.shortBreakRadiusM.toDouble();   // the site's radius, else /config, else 100
        _geofenceEnabled =
            geofenceFlag == 'yes' || geofenceFlag == 'true' || geofenceFlag == '1';
        debugPrint('📍 [SB-VM] GeoFence: enabled=$_geofenceEnabled '
            'lat=$_fenceLat lng=$_fenceLng radius=$_fenceRadius');
      }
    } catch (e) {
      debugPrint('⚠️ [SB-VM] Could not load geo-fence settings: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // FETCH BREAK POLICY
  // ═══════════════════════════════════════════════════════════════════════════
  Future<void> fetchBreakPolicy() async {
    isLoading.value = true;
    statusMessage.value = '';

    debugPrint('🟢 [SB-VM] fetchBreakPolicy → depId="$_depId" companyCode="$_companyCode"');

    final policies = await _repo.fetchBreakPolicy(
      depId: _depId,
      companyCode: _companyCode,
    );

    // ── Restore usedCount from previous session (same day) ───────────────────
    final prefs = await SharedPreferences.getInstance();
    final today = _today();

    // ── Re-resolve _empId in case it was empty at onInit time ────────────────
    // endBreak() saves with the resolved empId; we must use the same key here.
    if (_empId.isEmpty) {
      _empId = _firstNonEmpty(prefs, [
        'emp_id', 'userId', 'empId', 'user_id',
        'employee_id', 'employeeId', 'EMP_ID',
      ]);
      debugPrint('🔄 [SB-VM] fetchBreakPolicy: re-resolved empId="$_empId"');
    }

    debugPrint('🔄 [SB-VM] Restoring usedCounts for empId="$_empId" date="$today"');
    for (final p in policies) {
      final key   = 'sb_cnt_${_empId}_${p.breakType}_$today';
      final saved = prefs.getInt(key) ?? 0;
      p.usedCount = saved;
      debugPrint('🔄 [SB-VM]   "${p.breakType}" → key="$key" restored=$saved');
    }

    // Audit 23 Oct (CO-03): a break restored before the policy loaded runs on a stub — re-bind it
    // to the real policy so its usedCount++ lands where it is persisted
    final ab = _activeBreak;
    if (ab != null && !policies.contains(ab)) {
      for (final p in policies) {
        if (p.breakType == ab.breakType) { _activeBreak = p; break; }
      }
    }

    breakPolicies.assignAll(policies);
    isLoading.value = false;

    if (policies.isEmpty) {
      // D-157 (Work-Force 21 Oct): the day says no break → a quiet note, no policy breaks
      statusMessage.value = ShortBreakRepository.noBreakToday
          ? 'No break today'
          : ShortBreakRepository.lastLoadOk
          ? "No short breaks in your company's break policy."
          : 'Could not load your break policy. Check your internet and pull down to retry.';
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // START BREAK  ← ✅ MODIFIED: clock-in check added
  // ═══════════════════════════════════════════════════════════════════════════
  /// v10.5 (audit 11): one action at a time (a double tap used to start / end twice).
  bool _actionBusy = false;

  Future<void> startBreak(ShortBreakModel breakModel) async {
    if (_actionBusy) return;
    final tappedAt = DateTime.now();   // build 97 (owner 23 Nov): the break starts at the tap
    _actionBusy = true;
    startingType.value = breakModel.breakType;
    try {
      await _startBreak(breakModel, tappedAt: tappedAt);
    } finally {
      _actionBusy = false;
      startingType.value = null;
    }
  }

  Future<void> endBreak({bool captureSelfiee = true}) async {
    if (_actionBusy) return;
    final tappedAt = DateTime.now();   // build 97 (owner 23 Nov): the break ends at the tap, not after the selfie
    _actionBusy = true;
    try {
      await _endBreak(captureSelfiee: captureSelfiee, tappedAt: tappedAt);
    } finally {
      _actionBusy = false;
    }
  }

  /// Run 1 (B4): whether the employee is clocked in (Start buttons look disabled when not).
  final RxBool clockedIn = true.obs;

  Future<void> refreshClockedIn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      clockedIn.value = prefs.getBool('isClockedIn') ?? false;
    } catch (_) {}
  }

  /// Run 1 (B5): the quick start rules, checked BEFORE the "Start break?" dialog
  /// (it used to open first and stay behind the "Clock in first" message).
  /// Shows the reason and returns false when the break cannot start.
  Future<bool> canStart(ShortBreakModel breakModel) async {
    // v10.5: lunch and short breaks never overlap
    if (!isOnShortBreak.value && await WfBreaks.onBreak()) {
      AppToast.getSnackbar('Already on a break', 'End your current break first.', snackPosition: SnackPosition.BOTTOM);
      return false;
    }
    if (isOnShortBreak.value) {
      AppToast.getSnackbar('Already on Break',
          'Please end your current break before starting a new one.',
          snackPosition: SnackPosition.BOTTOM);
      return false;
    }
    if (!breakModel.canTakeBreak) {
      AppToast.getSnackbar('Limit Reached',
          'You have used all ${breakModel.countLimit} ${breakModel.breakType}(s) for today.',
          snackPosition: SnackPosition.BOTTOM);
      return false;
    }
    // §18.11: the company's limit for all breaks of the day together
    final int? dayMax = ShortBreakRepository.maxBreaksPerDay;
    if (dayMax != null) {
      final used = breakPolicies.fold<int>(0, (n, p) => n + p.usedCount);
      // Build 97 (A16 23 Nov, C1): today's lunches count too (all breaks together)
      final lunches = WfBreakLimits.lunchesTaken(
          (await SharedPreferences.getInstance()).getStringList(WfBreakLimits.kLunchList), _today());
      if (WfBreakLimits.dayLimitReached(lunches: lunches, shortTaken: used, dayMax: dayMax)) {
        AppToast.getSnackbar('Limit Reached', 'You have taken all $dayMax break(s) allowed today.', snackPosition: SnackPosition.BOTTOM);
        return false;
      }
    }

    // ──────────────────────────────────────────────────────────────────────────
    // ✅ NEW: Clock-in check — without clock-in, break cannot start
    // ──────────────────────────────────────────────────────────────────────────
    final prefs = await SharedPreferences.getInstance();
    final bool isClockedIn = prefs.getBool('isClockedIn') ?? false;
    clockedIn.value = isClockedIn;

    if (!isClockedIn) {
      AppToast.getSnackbar(
        AppStrings.clockInRequiredTitle,
        'You must clock in before starting a break.',
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 4),
        backgroundColor: const Color(0xFFB42318).withOpacity(0.93),
        colorText: Colors.white,
        icon: const Icon(Icons.login_rounded, color: Colors.white),
      );
      debugPrint('❌ [SB-VM] startBreak BLOCKED — user is not clocked in');
      return false;
    }
    return true;
  }

  Future<void> _startBreak(ShortBreakModel breakModel, {DateTime? tappedAt}) async {
    if (!await canStart(breakModel)) return;
    // ──────────────────────────────────────────────────────────────────────────

    // ── Location validation: user must be inside the assigned work location ──
    statusMessage.value = 'Verifying your location…';
    final bool locationOk = await _isInsideAssignedLocation();
    statusMessage.value = '';
    if (!locationOk) {
      AppToast.getSnackbar(
        'Outside Work Location',
        'You are not in the assigned work location.',
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 5),
        backgroundColor: const Color(0xFFB42318).withOpacity(0.93),
        colorText: Colors.white,
        icon: const Icon(Icons.location_off_rounded, color: Colors.white),
      );
      debugPrint('❌ [SB-VM] startBreak BLOCKED — user is outside assigned location');
      return;
    }
    // ────────────────────────────────────────────────────────────────────────

    // ── Get current GPS ────────────────────────────────────────────────────
    final pos = await _getCurrentPosition();
    _startLat = pos?.latitude  ?? 0;
    _startLng = pos?.longitude ?? 0;

    final startedAt = WfBreaks.stampFor(tappedAt, DateTime.now());   // build 97: the Start tap
    // v10.5 (§7.3, audit 13): BREAK_START through the break queue (stable clientRef, offline-safe);
    // attendance stays open, the tracker pauses during the break
    // v10.10 (audit P17): the screen shows the break only when it really started
    final started = await WfBreaks.start(type: 'short', name: breakModel.breakType,
        plannedEnd: startedAt.add(breakModel.maxDuration), at: pos, breakId: breakModel.breakId, tappedAt: tappedAt);
    if (!started) {
      statusMessage.value = WfBreaks.lastStartOverLimit ? 'Daily break limit reached — no more breaks today.'
          : 'A break is already running — end it first.';
      return;
    }

    _activeBreak       = breakModel;
    _breakStartTime    = startedAt;
    _startTimestamp    = _breakStartTime!.toIso8601String();
    _remainingSeconds  = breakModel.maxDuration.inSeconds;
    unawaited(WfShortBreakReminders.schedule(startedAt.add(breakModel.maxDuration)));   // run 2 (F26)
    _elapsedSeconds    = 0;

    isOnShortBreak.value  = true;
    activeBreakType.value = breakModel.breakType;
    statusMessage.value   = '';

    // ── Persist session so timer survives app kill / background ───────────────
    await _saveActiveSession();

    // ── Start countdown timer ──────────────────────────────────────────────
    _startCountdownTimer();

    // ── Start geo-fence watch (if enabled) ────────────────────────────────
    if (_geofenceEnabled && _fenceLat != 0 && _fenceLng != 0) {
      _startGeofenceWatch();
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // END BREAK  (manual or auto)
  // ═══════════════════════════════════════════════════════════════════════════
  Future<void> _endBreak({bool captureSelfiee = true, DateTime? tappedAt}) async {
    if (!isOnShortBreak.value || _activeBreak == null) return;

    // Run 1 (#18): already ended elsewhere (expired, clock-out) — no selfie for a break that is over
    try {
      if (shortBreakEndedElsewhere(screenOnBreak: true, ending: false, queueCurrent: await WfBreaks.current())) {
        await _closeEndedElsewhere();
        return;
      }
    } catch (_) {}

    // ── Location check: user must be at break-start location ─────────────────
    // Check BEFORE cancelling timers so break continues if location is wrong.
    if (_startLat != null && _startLng != null &&
        _startLat != 0       && _startLng != 0) {
      statusMessage.value = 'Verifying your location…';
      final checkPos = await _getCurrentPosition();
      if (checkPos != null) {
        final dist = WfGeoFence.metres(
          checkPos.latitude, checkPos.longitude,
          _startLat!, _startLng!,
        );
        debugPrint('📍 [SB-VM] endBreak location check: '
            'dist=${dist.toStringAsFixed(1)} m from break-start point '
            '(startLat=$_startLat, startLng=$_startLng)');
        if (dist > 20) {
          // v10.10 (audit S3, spec §12): ending a break away from where it started is FLAGGED for
          // the manager, never blocked — blocking kept the employee "on break" with tracking paused
          debugPrint('⚠️ [SB-VM] endBreak ${dist.toStringAsFixed(0)} m from the start point — flagged, not blocked');
          unawaited(WfApi.sendEvents([{
            'type': 'BREAK_END_AWAY', 'at': DateTime.now(), 'lat': _startLat, 'lng': _startLng,
            'seed': 'break-away|$_startTimestamp', 'data': {'distanceM': dist.round()},
          }]).then((_) {}, onError: (_) {}));
        }
      }
      statusMessage.value = '';
    }
    // ── Location OK — proceed to end break ───────────────────────────────────

    _countdownTimer?.cancel();
    _geofenceTimer?.cancel();
    isEndingBreak.value = true;
    statusMessage.value = 'Ending break…';
    // Phase 0 (17 Oct audit, "UI stuck"): any error below used to leave "Ending break…" up and
    // every break card disabled until the app restarted. The flag is now always cleared; once
    // the end is queued the break is over on this phone, otherwise the employee can try again.
    var endQueued = false;
    try {

    // ── Capture selfie ─────────────────────────────────────────────────────
    String selfieBase64 = '';
    if (captureSelfiee) {
      statusMessage.value = 'Please take a selfie to confirm return.';
      selfieBase64 = await _captureSelfie() ?? '';

      // Selfie is required — break cannot end without it
      if (selfieBase64.isEmpty) {
        isEndingBreak.value = false;
        statusMessage.value = '';
        // Run 1 (B3): the timers were stopped above; without this the countdown froze
        _resumeTimers();
        AppToast.getSnackbar(
          'Selfie Required',
          'A selfie is required to end your break. Please try again.',
          snackPosition: SnackPosition.BOTTOM,
          duration: const Duration(seconds: 4),
          backgroundColor: const Color(0xFFB42318).withOpacity(0.93),
          colorText: Colors.white,
          icon: const Icon(Icons.camera_alt_rounded, color: Colors.white),
        );
        debugPrint('❌ [SB-VM] endBreak BLOCKED — selfie not captured');
        return; // break end nahi hogi
      }
    }

    // ── Get end GPS ────────────────────────────────────────────────────────
    statusMessage.value = 'Recording location…';
    final endPos = await _getCurrentPosition();

    // ── Re-validate critical user fields (they may have been empty at init) ──
    if (_empId.isEmpty || _empName.isEmpty || _companyCode.isEmpty) {
      debugPrint('⚠️  [SB-VM] endBreak: some user fields empty — re-reading prefs');
      final prefs = await SharedPreferences.getInstance();
      if (_empId.isEmpty) {
        _empId = _firstNonEmpty(prefs, [
          'emp_id', 'userId', 'empId', 'user_id', 'employee_id', 'employeeId', 'EMP_ID',
        ]);
      }
      if (_empName.isEmpty) {
        _empName = _firstNonEmpty(prefs, [
          'emp_name', 'userName', 'empName', 'name', 'user_name', 'fullName', 'full_name',
        ]);
      }
      if (_companyCode.isEmpty) {
        _companyCode = _firstNonEmpty(prefs, [
          'company_code', 'companyCode', 'CompanyCode', 'COMPANY_CODE', 'company', 'comp_code',
        ]);
      }
      debugPrint('🔑 [SB-VM] endBreak re-resolved: '
          'empId="$_empId" empName="$_empName" companyCode="$_companyCode"');
    }

    // ── Calculate total break time as "MM:SS" ─────────────────────────────
    final totalMins = _elapsedSeconds ~/ 60;
    final totalSecs = _elapsedSeconds  % 60;
    final totalBreakTime =
        '${totalMins.toString().padLeft(2, '0')}:${totalSecs.toString().padLeft(2, '0')}';
    debugPrint('⏱️  [SB-VM] totalBreakTime="$totalBreakTime" (_elapsedSeconds=$_elapsedSeconds)');

    // v10.5 (audit 13): BREAK_END (+ the JPEG selfie) through the break queue
    await WfBreaks.end(selfie: selfieBase64.isEmpty ? null : base64Decode(selfieBase64), at: endPos, tappedAt: tappedAt);
    endQueued = true;

    // ── Update used count & persist ────────────────────────────────────────
    final ab = _activeBreak;   // null when the break expired meanwhile
    if (ab != null) ab.usedCount++;
    await _persistUsedCounts();
    await _noteTodayBreak(_breakStartTime == null ? _elapsedSeconds : DateTime.now().difference(_breakStartTime!).inSeconds);   // run 2 (F26): overrun included
    breakPolicies.refresh();

    // ── Reset state ────────────────────────────────────────────────────────
    isOnShortBreak.value    = false;
    isEndingBreak.value     = false;
    activeBreakType.value   = '';
    timerDisplay.value      = '';
    elapsedDisplay.value    = '';
    statusMessage.value     = 'Break ended successfully ✓';
    _activeBreak            = null;
    _breakStartTime         = null;
    _startTimestamp         = null;
    _startLat               = null;
    _startLng               = null;

    // ── Clear persisted session ────────────────────────────────────────────
    await _clearActiveSession();

    Future.delayed(const Duration(seconds: 3),
            () => statusMessage.value = '');
    } catch (e) {
      debugPrint('❌ [SB-VM] endBreak failed: $e');
      if (endQueued) {
        // the end is queued (the break queue sends it): the break is over on this phone
        isOnShortBreak.value  = false;
        activeBreakType.value = '';
        timerDisplay.value    = '';
        elapsedDisplay.value  = '';
        _activeBreak          = null;
        _breakStartTime       = null;
        _startTimestamp       = null;
        _startLat             = null;
        _startLng             = null;
        try { await _clearActiveSession(); } catch (_) {}
        statusMessage.value = 'Break ended ✓';
        Future.delayed(const Duration(seconds: 3), () => statusMessage.value = '');
      } else {
        statusMessage.value = '';
        _resumeTimers();
        AppToast.getSnackbar('Break not ended', 'Something went wrong. Please try again.',
            snackPosition: SnackPosition.BOTTOM, duration: const Duration(seconds: 4));
      }
    } finally {
      isEndingBreak.value = false;
    }
  }

  /// v10.10 (audit P4): the countdown reached 0. The break ends at its planned end with no selfie
  /// and no distance check — those apply to an employee ending it by hand. Before, a camera cancel
  /// or being >20 m away returned early after the timer had already stopped: stuck "on break".
  /// Run 2 (F26, owner's ruling): this runs 5 min past the limit (reminders rang at −2 min and
  /// at the limit); the break ends at that moment, marked as ended by the app.
  Future<void> _expireBreak() async {
    final started = _breakStartTime;
    final model = _activeBreak;
    final planned = started == null || model == null
        ? DateTime.now()
        : shortBreakAutoEndAt(started.add(model.maxDuration));
    _geofenceTimer?.cancel();
    try {
      await WfBreaks.end(when: planned.isAfter(DateTime.now()) ? DateTime.now() : planned, autoEnded: true);
    } catch (e) {
      debugPrint('⚠️ [SB-VM] _expireBreak: BREAK_END not queued: $e');
    }
    if (_activeBreak != null) {
      _activeBreak!.usedCount++;
      await _persistUsedCounts();
      await _noteTodayBreak(started == null ? _elapsedSeconds : planned.difference(started).inSeconds);
      breakPolicies.refresh();
    }
    isOnShortBreak.value  = false;
    isEndingBreak.value   = false;
    activeBreakType.value = '';
    timerDisplay.value    = '';
    elapsedDisplay.value  = '';
    statusMessage.value   = 'Your break was ended by the app (5 minutes past its time)';
    _activeBreak    = null;
    _breakStartTime = null;
    _startTimestamp = null;
    _startLat       = null;
    _startLng       = null;
    await _clearActiveSession();
    Future.delayed(const Duration(seconds: 3), () => statusMessage.value = '');
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ACTIVE SESSION PERSISTENCE — survives app kill & background
  // ═══════════════════════════════════════════════════════════════════════════

  /// Save all break session fields to SharedPreferences.
  Future<void> _saveActiveSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool  (_kSessionActive,     true);
      await prefs.setString(_kSessionBreakType,  _activeBreak!.breakType);
      await prefs.setString(_kSessionStartTs,    _startTimestamp!);
      await prefs.setInt   (_kSessionMaxSeconds, _activeBreak!.maxDuration.inSeconds);
      await prefs.setDouble(_kSessionStartLat,   _startLat ?? 0);
      await prefs.setDouble(_kSessionStartLng,   _startLng ?? 0);
      debugPrint('💾 [SB-VM] Active session saved: '
          'type="${_activeBreak!.breakType}" startTs="$_startTimestamp"');
    } catch (e) {
      debugPrint('⚠️ [SB-VM] _saveActiveSession error: $e');
    }
  }

  /// Clear the persisted session (called when break ends normally).
  Future<void> _clearActiveSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kSessionActive);
      await prefs.remove(_kSessionBreakType);
      await prefs.remove(_kSessionStartTs);
      await prefs.remove(_kSessionMaxSeconds);
      await prefs.remove(_kSessionStartLat);
      await prefs.remove(_kSessionStartLng);
      debugPrint('🗑️ [SB-VM] Active session cleared');
    } catch (e) {
      debugPrint('⚠️ [SB-VM] _clearActiveSession error: $e');
    }
  }

  /// On app reopen: if a session was active, calculate how much time has
  /// elapsed since startTimestamp and resume the timer from that point.
  Future<void> _restoreActiveSession(SharedPreferences prefs) async {
    try {
      final active = prefs.getBool(_kSessionActive) ?? false;
      if (!active) return;

      final breakType  = prefs.getString(_kSessionBreakType) ?? '';
      final startTsStr = prefs.getString(_kSessionStartTs)   ?? '';
      final maxSeconds = prefs.getInt   (_kSessionMaxSeconds) ?? 0;
      final startLat   = prefs.getDouble(_kSessionStartLat)  ?? 0;
      final startLng   = prefs.getDouble(_kSessionStartLng)  ?? 0;

      if (breakType.isEmpty || startTsStr.isEmpty || maxSeconds == 0) {
        debugPrint('⚠️ [SB-VM] _restoreActiveSession: incomplete data — clearing');
        await _clearActiveSession();
        return;
      }

      final startTime = DateTime.tryParse(startTsStr);
      if (startTime == null) {
        debugPrint('⚠️ [SB-VM] _restoreActiveSession: bad startTs "$startTsStr" — clearing');
        await _clearActiveSession();
        return;
      }

      // Run 1 (#18): the break was already ended in the break queue (expired on another
      // path, or a clock-out) — do not show it again
      final queued = await WfBreaks.current();
      if (queued == null || '${queued['type'] ?? ''}' != 'short') {
        debugPrint('🔄 [SB-VM] session saved but the break queue has no short break — clearing');
        final today = _today();
        final key = 'sb_cnt_${_empId}_${breakType}_$today';
        await prefs.setInt(key, (prefs.getInt(key) ?? 0) + 1);   // the break was taken
        await _clearActiveSession();
        return;
      }

      // ── Calculate real elapsed time since break started ──────────────────
      final elapsedSinceStart = DateTime.now().difference(startTime).inSeconds;
      final remaining         = maxSeconds - elapsedSinceStart;

      debugPrint('');
      debugPrint('🔄 [SB-VM] Restoring active session...');
      debugPrint('🔄 [SB-VM]   breakType     = "$breakType"');
      debugPrint('🔄 [SB-VM]   startTs       = "$startTsStr"');
      debugPrint('🔄 [SB-VM]   maxSeconds    = $maxSeconds');
      debugPrint('🔄 [SB-VM]   elapsedSince  = ${elapsedSinceStart}s');
      debugPrint('🔄 [SB-VM]   remaining     = ${remaining}s');

      final autoEnd = shortBreakAutoEndAt(startTime.add(Duration(seconds: maxSeconds)));
      if (!DateTime.now().isBefore(autoEnd)) {
        // Break ran past its limit + 5 min while the app was closed — the app ends it at that
        // moment (run 2, F26; P18: before, the server never got BREAK_END)
        debugPrint('⚠️ [SB-VM] Break overran while app was closed — ending at limit + 5 min');
        await WfBreaks.end(when: autoEnd, autoEnded: true);
        final key = 'sb_cnt_${_empId}_${breakType}_${_today()}';
        await prefs.setInt(key, (prefs.getInt(key) ?? 0) + 1);   // Run 1: the break was taken
        await _clearActiveSession();
        return;
      }

      // ── Find the matching policy in breakPolicies ────────────────────────
      // breakPolicies may not be loaded yet — reconstruct a minimal model
      ShortBreakModel? model;
      try {
        model = breakPolicies.firstWhere((p) => p.breakType == breakType);
      } catch (_) {
        // Policy not loaded yet; build a stub from saved data
        model = ShortBreakModel(
          breakType:      breakType,
          countLimit:     99,
          shortBreakTime: '${maxSeconds ~/ 60}:${(maxSeconds % 60).toString().padLeft(2, '0')}',
        );
        // Audit 23 Oct (CO-03): start from today's saved count so a stub's ++ is saved right
        model.usedCount = prefs.getInt('sb_cnt_${_empId}_${breakType}_${_today()}') ?? 0;
      }

      // ── Resume state ─────────────────────────────────────────────────────
      _activeBreak      = model;
      _breakStartTime   = startTime;
      _startTimestamp   = startTsStr;
      _startLat         = startLat;
      _startLng         = startLng;
      _remainingSeconds = remaining < 0 ? 0 : remaining;   // run 2 (F26): may be past the limit
      _elapsedSeconds   = elapsedSinceStart;

      isOnShortBreak.value  = true;
      activeBreakType.value = breakType;
      statusMessage.value   = '';

      _startCountdownTimer();

      if (_geofenceEnabled && _fenceLat != 0 && _fenceLng != 0) {
        _startGeofenceWatch();
      }

      debugPrint('✅ [SB-VM] Session restored — timer resumed with ${remaining}s remaining');
      debugPrint('');
    } catch (e, stack) {
      debugPrint('❌ [SB-VM] _restoreActiveSession error: $e');
      debugPrint('❌ [SB-VM] Stack: $stack');
      await _clearActiveSession();
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // COUNTDOWN TIMER
  // ═══════════════════════════════════════════════════════════════════════════
  void _startCountdownTimer() {
    _countdownTimer?.cancel();
    _tickClock();
    _updateTimerDisplay();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      _tickClock();
      final start = _breakStartTime;
      final model = _activeBreak;
      final autoEnd = start == null || model == null ? null : shortBreakAutoEndAt(start.add(model.maxDuration));
      _updateTimerDisplay();
      // Run 1 (#18): every 10 s, close the screen's break if it was ended elsewhere
      if (t.tick % 10 == 0) unawaited(syncWithBreakQueue());
      if (_remainingSeconds > 0) return;
      // Run 2 (F26): time is up — the employee ends it (with the selfie); the app ends it 5 min later
      if (autoEnd != null && DateTime.now().isBefore(autoEnd)) {
        if (!isEndingBreak.value) {
          final left = autoEnd.difference(DateTime.now());
          statusMessage.value = 'Break time is over — please end your break '
              '(ends by itself in ${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')})';
        }
        return;
      }
      t.cancel();
      if (isEndingBreak.value) return;   // the employee is ending it right now
      _expireBreak();
    });
  }

  /// Run 1 (B3): remaining / elapsed from the wall clock (it counted ticks, so a stopped
  /// timer froze the display and a sleeping phone made it drift).
  void _tickClock() {
    final start = _breakStartTime;
    final model = _activeBreak;
    if (start == null || model == null) return;
    final c = shortBreakClock(start, model.maxDuration.inSeconds, DateTime.now());
    _remainingSeconds = c.remaining;
    _elapsedSeconds = c.elapsed;
  }

  /// Run 1 (B3): restarts the countdown (and the geofence watch) after an end attempt
  /// that did not end the break.
  void _resumeTimers() {
    if (!isOnShortBreak.value || _activeBreak == null) return;
    _startCountdownTimer();
    if (_geofenceEnabled && _fenceLat != 0 && _fenceLng != 0) {
      _geofenceTimer?.cancel();
      _startGeofenceWatch();
    }
  }

  /// Run 1 (#18): the app-wide "expire if due" (WfApi on resume / heartbeat) or a clock-out
  /// can end the break in the break queue; this screen kept showing it open. Closes the
  /// screen's break when the queue has none. Sends nothing (BREAK_END was already queued).
  Future<void> syncWithBreakQueue() async {
    Map<String, dynamic>? cur;
    try {
      cur = await WfBreaks.current();
    } catch (_) {
      return;
    }
    if (!shortBreakEndedElsewhere(screenOnBreak: isOnShortBreak.value, ending: isEndingBreak.value || _actionBusy, queueCurrent: cur)) {
      return;
    }
    await _closeEndedElsewhere();
  }

  Future<void> _closeEndedElsewhere() async {
    debugPrint('🔄 [SB-VM] the break queue has no short break — closing the screen\'s break');
    _countdownTimer?.cancel();
    _geofenceTimer?.cancel();
    if (_activeBreak != null) {
      _activeBreak!.usedCount++;
      await _persistUsedCounts();
      await _noteTodayBreak(_breakStartTime == null ? _elapsedSeconds : DateTime.now().difference(_breakStartTime!).inSeconds);
      breakPolicies.refresh();
    }
    isOnShortBreak.value  = false;
    isEndingBreak.value   = false;
    activeBreakType.value = '';
    timerDisplay.value    = '';
    elapsedDisplay.value  = '';
    statusMessage.value   = 'Your break has ended';
    _activeBreak    = null;
    _breakStartTime = null;
    _startTimestamp = null;
    _startLat       = null;
    _startLng       = null;
    await _clearActiveSession();
    Future.delayed(const Duration(seconds: 4), () => statusMessage.value = '');
  }

  void _updateTimerDisplay() {
    final m = _remainingSeconds ~/ 60;
    final s = _remainingSeconds  % 60;
    timerDisplay.value = '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';

    final em = _elapsedSeconds ~/ 60;
    final es = _elapsedSeconds  % 60;
    elapsedDisplay.value =
    '${em.toString().padLeft(2, '0')}:${es.toString().padLeft(2, '0')}';
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // GEO-FENCE WATCHER
  // ═══════════════════════════════════════════════════════════════════════════
  void _startGeofenceWatch() {
    debugPrint('🗺️ [SB-VM] Starting geo-fence watch '
        '(center=$_fenceLat,$_fenceLng  radius=$_fenceRadius m)');

    _geofenceTimer = Timer.periodic(Duration(seconds: WfPolicy.shortBreakCheckSec), (_) async {   // v10.10: /config shortBreak.checkSec, else 30
      if (!isOnShortBreak.value) return;
      final pos = await _getCurrentPosition();
      if (pos == null) return;

      final dist = WfGeoFence.metres(
        pos.latitude, pos.longitude,
        _fenceLat, _fenceLng,
      );
      debugPrint('📍 [SB-VM] Distance from fence center: ${dist.toStringAsFixed(1)} m');

      if (dist <= _fenceRadius) {
        debugPrint('✅ [SB-VM] Employee inside geo-fence → auto-ending break');
        _geofenceTimer?.cancel();
        statusMessage.value = 'You have returned to your area. Ending break…';
        await endBreak();
      }
    });
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // HELPERS
  // ═══════════════════════════════════════════════════════════════════════════

  // ═══════════════════════════════════════════════════════════════════════════
  // LOCATION VALIDATION — checks if user is inside the assigned work location
  // Reads the location selected in LocationSelectionScreen (via SharedPrefs).
  // Supports both circle-radius and polygon geofences, mirroring the logic
  // in GeofenceViolationViewModel without touching any other module.
  // ═══════════════════════════════════════════════════════════════════════════
  Future<bool> _isInsideAssignedLocation() async {
    try {
      // ── 1. Read the selected location from SharedPreferences ───────────────
      final prefs = await SharedPreferences.getInstance();

      final assignedLat    = prefs.getDouble('selected_lat');
      final assignedLng    = prefs.getDouble('selected_lng');
      final assignedRadius = prefs.getDouble('selected_radius');
      final shapeType      = prefs.getString('selected_shape_type');
      final shapeCoords    = prefs.getString('selected_shape_coords');
      final locationName   = prefs.getString('selected_location_name') ?? 'Work Location';

      debugPrint('');
      debugPrint('════════════════════════════════════════════════════════');
      debugPrint('📍 [SB-VM] _isInsideAssignedLocation() — break start check');
      debugPrint('📍 [SB-VM] assignedLat    = $assignedLat');
      debugPrint('📍 [SB-VM] assignedLng    = $assignedLng');
      debugPrint('📍 [SB-VM] assignedRadius = $assignedRadius m');
      debugPrint('📍 [SB-VM] shapeType      = "$shapeType"');
      debugPrint('📍 [SB-VM] locationName   = "$locationName"');

      // ── 2. If no location was ever selected, allow break (fail-open) ───────
      if (assignedLat == null || assignedLng == null ||
          assignedLat == 0.0  || assignedLng == 0.0) {
        debugPrint('⚠️  [SB-VM] No assigned location found in prefs — allowing break (fail-open)');
        debugPrint('════════════════════════════════════════════════════════');
        return true;
      }

      // ── 3. Get the current GPS position ────────────────────────────────────
      final pos = await _getCurrentPosition();
      if (pos == null) {
        debugPrint('⚠️  [SB-VM] Could not get GPS position — allowing break (fail-open)');
        debugPrint('════════════════════════════════════════════════════════');
        return true; // GPS unavailable → fail-open so break is not wrongly blocked
      }

      debugPrint('📍 [SB-VM] Current GPS: lat=${pos.latitude}  lng=${pos.longitude}  '
          'accuracy=${pos.accuracy.toStringAsFixed(1)} m');

      // ── 4. Shape-aware inside check ────────────────────────────────────────
      bool isInside;

      // v10.10: the shared check (wf_geo_fence.dart). As before: a readable polygon is used as is;
      // anything else (a circle, a rectangle, broken coords) is the radius round the point, 100 m
      // when none is saved.
      final polygon = (shapeType == 'polygon' && shapeCoords != null && shapeCoords.isNotEmpty)
          ? WfGeoFence.points(WfGeoFence.decodeCoords(shapeCoords)?['coordinates'])
          : null;
      if (polygon != null && polygon.isNotEmpty) {
        isInside = WfGeoFence.rayCast(pos.latitude, pos.longitude, polygon);
        debugPrint('🔷 [SB-VM] Polygon check: inside=$isInside');
      } else {
        final dist = WfGeoFence.metres(pos.latitude, pos.longitude, assignedLat, assignedLng);
        isInside = dist <= (assignedRadius ?? 100);
        debugPrint('📏 [SB-VM] Radius check: '
            'dist=${dist.toStringAsFixed(1)} m  radius=${assignedRadius ?? 100} m  inside=$isInside');
      }

      debugPrint('${isInside ? "✅" : "❌"} [SB-VM] Inside "$locationName" = $isInside');
      debugPrint('════════════════════════════════════════════════════════');
      debugPrint('');
      return isInside;
    } catch (e, stack) {
      debugPrint('❌ [SB-VM] _isInsideAssignedLocation error: $e');
      debugPrint('❌ [SB-VM] Stack: $stack');
      return true; // fail-open on unexpected errors
    }
  }

  Future<Position?> _getCurrentPosition() async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return null;

      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) return null;
      }
      if (perm == LocationPermission.deniedForever) return null;

      return await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high)).timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('⚠️ [SB-VM] GPS error: $e');
      return null;
    }
  }

  Future<String?> _captureSelfie() async {
    try {
      // ── Step 1: Capture from front camera ─────────────────────────────────
      final picker = ImagePicker();
      final XFile? photo = await picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        imageQuality: 100, // capture full quality — we compress manually below
        maxWidth: 1280,
      );
      if (photo == null) return null;

      final originalBytes = await File(photo.path).readAsBytes();
      debugPrint('📸 [SB-VM] Original size : ${(originalBytes.length / 1024).toStringAsFixed(1)} KB');

      // ── Step 2: Compress ───────────────────────────────────────────────────
      final compressed = await FlutterImageCompress.compressWithList(
        originalBytes,
        minWidth:  400,
        minHeight: 400,
        quality:   40,           // 0-100 — lower = smaller file
        format:    CompressFormat.jpeg,
        autoCorrectionAngle: true,
      );

      final savedKB = ((originalBytes.length - compressed.length) / 1024).toStringAsFixed(1);
      debugPrint('📸 [SB-VM] Compressed to: ${(compressed.length / 1024).toStringAsFixed(1)} KB  (saved $savedKB KB)');

      return base64Encode(compressed);
    } catch (e) {
      debugPrint('⚠️ [SB-VM] Selfie capture error: $e');
      return null;
    }
  }

  // ── Run 2 (F45): today's short breaks for the Breaks summary card ─────────
  final RxInt todayShortCount = 0.obs;
  final RxInt todayShortSeconds = 0.obs;

  String _todayKey() => 'sb_today_${_empId}_${_today()}';

  /// Run 2 (F20): short-break seconds today, the running break included ("Worked today").
  int get breakSecondsToday {
    final start = _breakStartTime;
    final running = isOnShortBreak.value && start != null ? DateTime.now().difference(start).inSeconds : 0;
    return todayShortSeconds.value + (running < 0 ? 0 : running);
  }

  Future<void> _loadTodayBreaks() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Audit (15 Oct): drop earlier days' sb_today_ keys so they don't pile up
      final todaySuffix = '_${_today()}';
      for (final k in prefs.getKeys().toList()) {
        if (k.startsWith('sb_today_') && !k.endsWith(todaySuffix)) await prefs.remove(k);
      }
      final m = jsonDecode(prefs.getString(_todayKey()) ?? '{}') as Map;
      todayShortCount.value = (m['count'] as num?)?.toInt() ?? 0;
      todayShortSeconds.value = (m['seconds'] as num?)?.toInt() ?? 0;
    } catch (_) {}
  }

  Future<void> _noteTodayBreak(int seconds) async {
    todayShortCount.value += 1;
    todayShortSeconds.value += seconds < 0 ? 0 : seconds;
    try {
      await (await SharedPreferences.getInstance())
          .setString(_todayKey(), jsonEncode({'count': todayShortCount.value, 'seconds': todayShortSeconds.value}));
    } catch (_) {}
  }

  Future<void> _persistUsedCounts() async {
    final prefs = await SharedPreferences.getInstance();
    final today = _today();
    debugPrint('💾 [SB-VM] Saving usedCounts for empId="$_empId" date="$today"');
    for (final p in breakPolicies) {
      final key = 'sb_cnt_${_empId}_${p.breakType}_$today';
      await prefs.setInt(key, p.usedCount);
      debugPrint('💾 [SB-VM]   "${p.breakType}" → key="$key" saved=${p.usedCount}');
    }
    // Audit 23 Oct (CO-03): a restored stub break (policy not loaded yet) is saved too
    final ab = _activeBreak;
    if (ab != null && !breakPolicies.contains(ab)) {
      await prefs.setInt('sb_cnt_${_empId}_${ab.breakType}_$today', ab.usedCount);
    }
  }


  String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

}