
import '../Services/wf_engine.dart';
import '../Services/wf_engine_fixes.dart';
import 'package:permission_handler/permission_handler.dart';
import 'dart:io';
import 'dart:async';
import '../Services/wf_usage.dart';
import 'dart:convert';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../Services/wf_api.dart';
import '../Services/wf_fresh_fix.dart';
import '../Services/wf_auth.dart';
import '../Services/wf_shift_clock.dart';
import 'package:connectivity_plus/connectivity_plus.dart'; // ✅ FIX #8

import '../Database/db_helper.dart';
import '../Models/attendance_Model.dart';
import '../Repositories/attendance_repository.dart';
import '../Repositories/attendance_out_repository.dart';
import '../constants.dart';
import '../Services/attendance_sync_service.dart';
import '../Services/session_beacon_service.dart';
import 'attendance_out_view_model.dart';
import 'location_view_model.dart';
import '../Services/background_tracker.dart';

import '../ui/app_toast.dart';
import '../Services/wf_sync_scheduler.dart';
import '../Services/wf_policy.dart';
import '../Services/wf_background_sync.dart';
import '../Services/wf_today.dart';
import '../Services/wf_clock_in_window.dart';
import '../Services/wf_clock_state.dart';
import '../Services/wf_loc_off_grace.dart';

/// Pure (owner 23 Nov): the clock-in time to save — the moment the employee confirmed. Never in the
/// future of [now] (a clock changed meanwhile), and never more than 10 min before it (a confirm
/// that old is not this clock-in's — the save time is used then).
DateTime clockInStampFor(DateTime confirmedAt, DateTime now) {
  if (confirmedAt.isAfter(now)) return now;
  if (now.difference(confirmedAt) > const Duration(minutes: 10)) return now;
  return confirmedAt;
}

class AttendanceViewModel extends GetxController {
  final AttendanceRepository _repo = AttendanceRepository();
  final LocationViewModel _locationVM = Get.put(LocationViewModel());
  final Connectivity _connectivity = Connectivity(); // ✅ FIX #8

  var allAttendance = <AttendanceModel>[].obs;
  var isClockedIn = false.obs;
  var elapsedTime = '00:00:00'.obs;
  var isLoading = false.obs;

  DateTime? _clockInTime;
  Timer? _timer;
  Timer? _periodicInSyncTimer;   // ✅ FIX #7: level-triggered retry for attendance IN
  bool _isSyncingIn = false;     // ✅ FIX #7: concurrent-sync guard
  bool _clockInBusy = false;     // re-entrancy guard for clockIn()

  int _serialCounter = 1;

  final Map<String, Uint8List> _uploadBytesCache = {};

  /// v10.10 (audit M8): the repo drops an entry when its row posts, but rows that ended as
  /// rejected/permanent (or synced elsewhere, e.g. the Sync dialog) kept their selfie bytes in RAM
  /// for the whole session. After each sync keep only ids still unposted (the disk copy remains).
  Future<void> _syncUnpostedAndPrune() async {
    await _repo.syncUnpostedWithBytes(_uploadBytesCache);
    if (_uploadBytesCache.isEmpty) return;
    try {
      final pending = (await _repo.getUnposted())
          .map((m) => m.attendance_in_id?.toString() ?? '')
          .toSet();
      _uploadBytesCache.removeWhere((id, _) => !pending.contains(id));
    } catch (_) {}
  }

  static const String _keyClockInTime = 'clockInTime';
  static const String _keyCurrentId = 'currentAttendanceId';
  static const String _keyAttendanceId = 'attendanceId';
  static const String _keyTotalTime = 'totalTime';
  static const String _keySecondsPassed = 'secondsPassed';
  static const String _keyIsClockedIn = 'isClockedIn';
  static const String _keyLastDate = 'last_attendance_date';

  @override
  void onInit() {
    super.onInit();
    _repo.cleanupLargeProfiles().then((_) {
      fetchAllAttendance();
      _restoreClockState();
      // ✅ FIX #7: App open par pichhla saara unposted attendance-IN data
      // auto-sync karo (pehle yeh call sirf agle clock-in par hoti thi).
      _safeSyncUnpostedIn('startup');
    });
    // ✅ FIX #7: Level-triggered retry — har 5 min, jab tak unposted rows hain.
    _startPeriodicInSyncTimer();
  }

  @override
  void onClose() {
    _stopTimer();
    _periodicInSyncTimer?.cancel(); // ✅ FIX #7
    WfSyncScheduler.unregister('attendance-in');
    super.onClose();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ✅ FIX #7 — PRIVATE: LEVEL-TRIGGERED PERIODIC SYNC (attendance IN)
  // Bulk-GPS tracker ki tarah: connectivity edge ka intezar nahi, DB mein
  // unposted rows hain to har tick par POST attempt hota hai. Fail hone par
  // row posted=0 rehti hai aur agla tick dobara utha leta hai.
  // ─────────────────────────────────────────────────────────────────────────
  void _startPeriodicInSyncTimer() {
    _periodicInSyncTimer?.cancel();
    // v10.10 (audit week 3): one shared scheduler instead of a timer per owner
    WfSyncScheduler.register('attendance-in', WfSyncOrder.clockIn, () => _safeSyncUnpostedIn('scheduler'));
  }

  Future<void> _safeSyncUnpostedIn(String reason) async {
    if (_isSyncingIn) {
      debugPrint('⏭️ [VM] IN sync already running — skip ($reason)');
      return;
    }
    _isSyncingIn = true;
    try {
      // Company code ke baghair sync mat karo — getUnposted() ka filter
      // galat behave karega aur NULL-company rows invisible rehengi.
      final String companyCode = DBHelper.getCompanyCode() ?? '';
      if (companyCode.isEmpty) {
        debugPrint('⏭️ [VM] IN sync skipped — company_code not restored yet ($reason)');
        return;
      }

      // Session heartbeat (self-throttled to ≥4 min) — keeps the server's
      // "still on shift" timestamp fresh so a wiped device can be recovered.
      // Runs every tick while clocked in, whether or not rows are pending.
      unawaited(SessionBeaconService.instance.heartbeatIfClockedIn(
        lat: _locationVM.globalLatitude1.value,
        lng: _locationVM.globalLongitude1.value,
      ));

      final unposted = await _repo.getUnposted();
      if (unposted.isEmpty) return;

      final status = await _internetStatus();
      if (status == 'none') {
        debugPrint('🌐 [VM] IN sync ($reason): offline — will retry next tick');
        return;
      }

      debugPrint('🔄 [VM] IN sync ($reason): ${unposted.length} unposted record(s)');
      await _syncUnpostedAndPrune(); // v10.10 (audit M8)
      // Auto sync behaves like manual: confirm with the server what was posted.
      unawaited(AttendanceSyncService.instance.verify());
      // NOTE: cache yahan clear NAHI karte — fail hone par retry ke paas
      // full-res photo bytes bache rehne chahiyein.
      try {
        await fetchAllAttendance();
      } catch (_) {}
    } catch (e) {
      debugPrint('⚠️ [VM] IN sync error ($reason): $e');
    } finally {
      _isSyncingIn = false;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – Initialize serial counter (called after login)
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> initSerialCounter() async {
    await _initSerialCounter();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – CHECK AND RESTORE ATTENDANCE STATE AFTER LOGIN
  // ─────────────────────────────────────────────────────────────────────────
  Future<bool> checkAndRestoreAttendanceState({
    required String empId,
    required String companyCode,
  }) async {
    debugPrint('🔄 [VM] Checking existing attendance for emp_id=$empId, company=$companyCode');

    try {
      final hasRecords = await _repo.employeeHasAttendance(
        empId: empId,
        companyCode: companyCode,
      );

      if (!hasRecords) {
        debugPrint('📝 [VM] No existing records - this is a NEW employee');
        await _initSerialCounter();
        return false;
      }

      debugPrint('✅ [VM] Employee has existing records - checking state');

      // Try to restore serial counter
      await _restoreSerialCounterFromServer(empId, companyCode);

      // Note: Full state restoration (clocked-in status) would require
      // an additional API endpoint to check if employee is currently clocked in
      // For now, we assume they are clocked out and just restore the counter

      return false;
    } catch (e) {
      debugPrint('❌ [VM] checkAndRestoreAttendanceState error: $e');
      return false;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – SERIAL COUNTER
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> _initSerialCounter() async {
    final prefs = await SharedPreferences.getInstance();
    final String? empId = prefs.getString(prefUserId);
    final String? companyCode = DBHelper.getCompanyCode();

    if (empId == null || empId.isEmpty || companyCode == null || companyCode.isEmpty) {
      debugPrint('⚠️ [VM] Cannot init serial counter: missing emp_id or company_code');
      _serialCounter = 1;
      await _saveSerialCounter();
      return;
    }

    final lastDateStr = prefs.getString(_keyLastDate);
    // UI (15 Oct): company day, not the phone's.
    final currentDate = DateFormat('dd-MMM-yyyy').format(await WfToday.companyToday());

    if (lastDateStr != currentDate) {
      // Audit (15 Oct): new day → reset the pref counter, but still check the
      // server / local DB below (a reinstall or second device may have used 001).
      _serialCounter = 1;
      await _saveSerialCounter();
      await prefs.setString(_keyLastDate, currentDate);
      debugPrint('📅 [VM] New day - serial counter reset to 1');
    }

    debugPrint('🔢 [VM] Fetching max serial from server for emp_id=$empId, company=$companyCode');

    try {
      final maxSerial = await _repo.fetchMaxSerialFromServer(
        empId: empId,
        companyCode: companyCode,
      );

      // NEVER lower the counter: the server value is a string MAX over all
      // rows (not today's max serial) and was resetting it to used serials.
      _serialCounter = await _highestOf(prefs, (maxSerial ?? 0) + 1);
      await _saveSerialCounter();

      debugPrint('✅ [VM] Serial counter initialized: server max=$maxSerial → next=$_serialCounter');
    } catch (e) {
      debugPrint('⚠️ [VM] Failed to fetch from server, using local counter: $e');
      _serialCounter = await _highestOf(prefs, 1);
    }
  }

  /// max(local pref counter, local DB today's max+1, [candidate]).
  Future<int> _highestOf(SharedPreferences prefs, int candidate) async {
    final int local = prefs.getInt('attendanceSerialCounter') ?? 1;
    final int dbNext = (await _repo.maxLocalSerialToday()) + 1;
    int v = candidate;
    if (local  > v) v = local;
    if (dbNext > v) v = dbNext;
    return v;
  }

  Future<void> _restoreSerialCounterFromServer(String empId, String companyCode) async {
    try {
      final maxSerial = await _repo.fetchMaxSerialFromServer(
        empId: empId,
        companyCode: companyCode,
      );

      final prefs = await SharedPreferences.getInstance();
      _serialCounter = await _highestOf(prefs, (maxSerial ?? 0) + 1);
      await _saveSerialCounter();

      debugPrint('✅ [VM] Serial counter restored: server max=$maxSerial → next=$_serialCounter');
    } catch (e) {
      debugPrint('⚠️ [VM] Could not restore serial counter: $e');
    }
  }

  Future<void> _checkAndResetSerialCounter() async {
    final prefs = await SharedPreferences.getInstance();
    final lastDateStr = prefs.getString(_keyLastDate);
    // UI (15 Oct): company day, not the phone's.
    final currentDate = DateFormat('dd-MMM-yyyy').format(await WfToday.companyToday());

    if (lastDateStr != currentDate) {
      // Audit (15 Oct): no early return — server / local DB max still applies.
      _serialCounter = 1;
      await _saveSerialCounter();
      await prefs.setString(_keyLastDate, currentDate);
      debugPrint('📅 [VM] New day detected! Reset serial counter to 1');
    }

    final String? empId = prefs.getString(prefUserId);
    final String? companyCode = DBHelper.getCompanyCode();

    // Audit (15 Oct): local DB max first, so a server timeout can't skip it.
    final int dbNext = (await _repo.maxLocalSerialToday()) + 1;
    if (dbNext > _serialCounter) {
      _serialCounter = dbNext;
      await _saveSerialCounter();
    }

    if (empId != null && companyCode != null) {
      try {
        // Short cap: this runs inside the clock-in tap; must not block 30 s.
        final maxSerial = await _repo.fetchMaxSerialFromServer(
          empId: empId,
          companyCode: companyCode,
        ).timeout(const Duration(seconds: 3));

        final expectedNext = (maxSerial ?? 0) + 1;
        if (expectedNext > _serialCounter) {
          debugPrint('⚠️ [VM] Server has higher serial ($maxSerial) than local ($_serialCounter) - syncing');
          _serialCounter = expectedNext;
          await _saveSerialCounter();
        }
      } catch (e) {
        debugPrint('⚠️ [VM] Could not verify with server: $e');
      }
    }

    debugPrint('📅 [VM] Same day, counter: $_serialCounter');
  }

  Future<void> _saveSerialCounter() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('attendanceSerialCounter', _serialCounter);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – METHODS CALLED FROM timer_card.dart
  // ─────────────────────────────────────────────────────────────────────────
  Future<bool> isLocationAvailable() async {
    try {
      return await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return true;
    }
  }

  Future<void> updateCachedDistance(double distance) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('cachedDistance', distance);
    debugPrint('📏 [VM] Cached distance updated: $distance km');
  }

  Future<void> syncUnposted() async => syncNow();

  void stopElapsedTimer() {
    _stopTimer();
    elapsedTime.value = '00:00:00';
    debugPrint('🛑 [VM] Elapsed timer stopped');
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – CLOCK-IN
  // ─────────────────────────────────────────────────────────────────────────
  /// v10.5 (audit 3): returns null when clocked in; otherwise the reason to show (nothing changed
  /// on the phone). Online, the server decides BEFORE the phone shows "clocked in".
  Future<String?> clockIn({
    String empId = '',
    String empName = '',
    String job = '',
    String city = '',
    Uint8List? photoBytes,
  }) async {
    debugPrint('🎯 [VM] ===== CLOCK-IN STARTED =====');
    debugPrint('📸 [VM] photoBytes received: ${photoBytes != null ? "${photoBytes.length} bytes" : "NULL"}');
    // Owner 23 Nov (phone test: the punch was stamped 3.4 s after the tap, after the pre-checks and
    // an online GET; on a weak network that call alone can take 25 s or more): the clock-in time is
    // the moment the employee confirmed — not when the checks and calls before the save finished.
    final confirmedAt = DateTime.now();

    // Guards FIRST (before any network call) — no double clock-in.
    if (isClockedIn.value) {
      AppToast.getSnackbar('Already Clocked In', 'You are already clocked in',
          snackPosition: SnackPosition.TOP, backgroundColor: Colors.green);
      return null;
    }
    if (_clockInBusy) {
      debugPrint('⏭️ [VM] clockIn already in progress — ignored');
      return null;
    }
    _clockInBusy = true;
    lastClockInRefusalCode = '';
    lastClockInWarnings = const [];
    // Phase 0: a new session — an earlier "recording stopped by the server" no longer applies
    try { await WfBackgroundSync.clearStop(await SharedPreferences.getInstance()); } catch (_) {}
    // Engine Stage 1: the engine for this shift is fixed now (cached /config; the reply confirms).
    // With the new engine the optional walking / driving / still permission is asked once —
    // refused never blocks the clock-in (the engine then uses its anchor rule only).
    try {
      await WfEngine.decideAtClockIn();
      if (WfEngine.isNew && Platform.isAndroid) {
        final st = await Permission.activityRecognition.status;
        if (st.isDenied) {
          final r = await Permission.activityRecognition.request().timeout(const Duration(seconds: 60));
          await WfEngine.rememberConsent(r.isGranted, DateTime.now());   // §39 engineConsent
        }
      }
    } catch (_) {}
    try {
      return await _clockInInner(
        empId: empId, empName: empName, job: job, city: city, photoBytes: photoBytes, confirmedAt: confirmedAt,
      );
    } finally {
      _clockInBusy = false;
    }
  }

  Future<String?> _clockInInner({
    required String empId,
    required String empName,
    required String job,
    required String city,
    Uint8List? photoBytes,
    required DateTime confirmedAt,
  }) async {
    await _checkAndResetSerialCounter();

    if (empId.isEmpty || empName.isEmpty || job.isEmpty) {
      final prefs = await SharedPreferences.getInstance();
      if (empId.isEmpty) empId = _safeReadString(prefs, 'emp_id');
      if (empName.isEmpty) empName = _safeReadStringFallback(prefs, ['emp_name', 'empName', 'employee_name', 'name', 'userName', 'user_name']);
      if (job.isEmpty) job = _safeReadStringFallback(prefs, ['job', 'designation', 'role', 'emp_job', 'position', 'jobTitle']);
      if (city.isEmpty) city = _safeReadStringFallback(prefs, ['city', 'emp_city', 'location']);
      debugPrint('👤 [VM] Resolved from prefs — empId=$empId | empName=$empName | job=$job | city=$city');
    }

    if (!await _isLocationServiceOn()) {
      return 'Please turn on device location';
    }

    // v10.10 (week 2): /config gpsRules.mockLocation = refuse → no clock-in on a mocked fix
    // (flag = today's behaviour: the server flags it).
    await WfPolicy.reload();
    final mockRefusal = WfPolicy.mockRefusal(WfPolicy.snapshot, mocked: WfFreshFix.recent()?.isMocked == true, clockIn: true);
    if (mockRefusal != null) return mockRefusal;

    String attendanceId = _buildAttendanceId(empId: empId);

    // v10.10 (audit M5): keep moving on until the id is free — one check let a second clash
    // through, and the insert (ConflictAlgorithm.replace) then overwrote an earlier clock-in
    var guard = 0;
    while (await _idExistsInDb(attendanceId) && guard++ < 999) {
      _serialCounter++;
      await _saveSerialCounter();
      attendanceId = _buildAttendanceId(empId: empId);
      debugPrint('🔄 [VM] Duplicate found — regenerated: $attendanceId');
    }

    // v10.5 (audit 3): online → the server decides first ('' accepted, message refused).
    if (await _internetStatus() != 'none' && (await WfAuth.token()) != null) {
      final online = await _clockInOnline(attendanceId: attendanceId, empId: empId, empName: empName,
          job: job, city: city, photoBytes: photoBytes, at: confirmedAt);
      if (online != null) return online.isEmpty ? null : online;
      return null;   // not reached: _clockInOnline kept the same record as an offline clock-in
    }

    _clockInTime = clockInStampFor(confirmedAt, DateTime.now());   // owner 23 Nov: the confirm, not now

    // ✅ FIX #6: Success UI dikhane se PEHLE record ko SQLite + prefs mein
    // persist karo. Pehle order yeh tha: snackbar → (10-25s GPS/geocode) →
    // DB insert. Us window mein OEM battery-killer app maar deta tha to
    // employee ke paas screenshot hota tha lekin record kahin save hi nahi
    // hota tha. Ab ek minimal placeholder row (posted=0, cached GPS) foran
    // insert hoti hai; _handleBackgroundTasks baad mein SAME ID par enriched
    // row insert karta hai jo ConflictAlgorithm.replace se placeholder ko
    // upgrade kar deti hai. App kill ho jaye to placeholder survive karta
    // hai aur periodic sync (FIX #7) usay server par pahuncha deta hai.
    try {
      final prefsEarly = await SharedPreferences.getInstance();
      await prefsEarly.setString(_keyClockInTime, _clockInTime!.toIso8601String());
      await prefsEarly.remove(kLocOffSince);   // prod 5 Nov: a new session gets its full location-off grace
      await WfClockInWindow.noteClockIn(_clockInTime!);   // Work-Force (28 Oct): first clock-in of a shift
      await prefsEarly.setString(_keyCurrentId, attendanceId);
      await prefsEarly.setString(_keyAttendanceId, attendanceId);
      await prefsEarly.setString('clockInAttendanceId', attendanceId);
      await prefsEarly.setBool(_keyIsClockedIn, true);
      await prefsEarly.setInt(_keySecondsPassed, 0);

      // Attendance mode = connectivity at the moment of clock-in. Saved in
      // prefs so the value survives restarts and is posted as recorded.
      // v10.5 (audit 3): this path is the OFFLINE clock-in only (online ones go through _clockInOnline);
      // an offline clock-in is never refused by the server.
      const String clockInMode = 'offline';
      await prefsEarly.setString('attendance_in_mode', clockInMode);
      debugPrint('📶 [VM] attendance_in_mode = $clockInMode');

      // Previous shift's clock-out distance must never leak into this shift.
      await prefsEarly.remove('clockOutDistance');
      await prefsEarly.remove('backupDistance');
      await prefsEarly.remove('fastClockOutDistance');

      // v10.10 (audit S1): the fresh fix of the pre-clock-in check, or no position (0,0 → sent
      // as location null) — never a cached or last-known one from somewhere else
      final fresh = WfFreshFix.checkFix();   // 21 Oct: the check's fix, even after the selfie
      final double phLat = fresh?.latitude ?? 0.0;
      final double phLng = fresh?.longitude ?? 0.0;

      final AttendanceModel placeholder = AttendanceModel(
        attendance_in_id: attendanceId,
        emp_id: empId,
        emp_name: empName,
        job: job,
        lat_in: phLat.toString(),
        lng_in: phLng.toString(),
        city: city,
        address: '',
        location_name: prefsEarly.getString('selected_location_name') ?? '',
        attendance_mode: clockInMode,
        attendance_in_date: _clockInTime,
        attendance_in_time: _clockInTime,
        profile: null,
        company_code: DBHelper.getCompanyCode() ?? '',
        posted: 0,
      );
      // Hold until GPS/address/photo are written so no sync posts the placeholder.
      AttendanceRepository.hold(attendanceId);
      await _repo.add(placeholder);
      debugPrint('💾 [VM] ✅ FIX #6: placeholder record persisted BEFORE success UI: $attendanceId');

      // Serial is consumed the moment the row exists (was after GPS+geocode —
      // a kill in between reused the same id).
      _serialCounter++;
      await _saveSerialCounter();

    } catch (e) {
      // v10.10 (audit H3): no saved record → no clock-in. Before, "Clock-In Successful" showed
      // anyway and a kill before the background insert left no record at all.
      debugPrint('❌ [VM] offline clock-in could not be saved: $e');
      AttendanceRepository.release(attendanceId);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_keyIsClockedIn, false);
        await prefs.remove(_keyCurrentId);
        await prefs.remove('clockInAttendanceId');
        await prefs.remove(_keyClockInTime);
      } catch (_) {}
      _clockInTime = null;
      return 'Clock-in could not be saved on this phone. Please try again.';
    }

    isClockedIn.value = true;
    elapsedTime.value = '00:00:00';
    _startTimer();

    // Phase 0 (17 Oct audit A3): this path is the OFFLINE clock-in — never the same words as a
    // clock-in the server confirmed
    AppToast.getSnackbar('Clocked in (offline)', 'Saved on this phone — it will be sent when the server is reached',
        backgroundColor: Colors.green);
    debugPrint('✅ [VM] Clock-in set. ID: $attendanceId');

    // Fire-and-forget: GPS + geocode + POST can take 30–50 s. The row is
    // already durable; callers (timer_card) must not block or time out on it.
    unawaited(_handleBackgroundTasks(
      attendanceId: attendanceId,
      empId: empId,
      empName: empName,
      job: job,
      city: city,
      photoBytes: photoBytes,
    ));
    return null;
  }

  /// Phase 0 (17 Oct audit A1): the server's code of the last refused online clock-in ('' = none),
  /// e.g. ALREADY_CLOCKED_IN — Home then offers the session that is open on the server.
  String lastClockInRefusalCode = '';
  /// Build 92: the open session named by the last 409 ALREADY_CLOCKED_IN (null = none).
  Map<String, dynamic>? lastOpenSession;
  /// 28 Oct (§7.1): the server's warnings about the phone on the last accepted clock-in (never blocking).
  List<String> lastClockInWarnings = const [];

  /// Pure (Phase 0): what the employee is told when the server refused a clock-in.
  /// [clockOutWaiting]: this phone still holds an unsent clock-out (the open session's).
  /// 28 Oct (Work-Force parity, §7): the app's own words — what happened and what to do — for the
  /// clock-in refusals an employee can act on (also by GEOFENCE_REFUSED geo.reason).
  static const Map<String, String> clockInRefusalWords = {
    'PLACE_REQUIRED': 'Choose your work place on the clock-in card first, then clock in again.',
    'SELFIE_REQUIRED': 'Your company needs a selfie to clock in. Clock in again and take the selfie.',
    'MOCK_LOCATION': 'A fake-location app is on. Turn it off, then clock in again.',
    'WEAK_GPS': 'The GPS signal is too weak to clock in. Move to an open place, wait a moment and try again.',
    'NO_SHIFT': 'You have no shift right now, so clock-in is not open. Check My shift, or ask your supervisor.',
    'NOT_EMPLOYED': 'Before your joining date: clock-in opens on the day you join. If that date is wrong, ask HR.',   // prod 31 Oct
    'CLOCKIN_NOT_OPEN': 'Too early to clock in — your shift is not open for clock-in yet. Try again closer to your shift start.',
    'CLOCKIN_CLOSED': 'Clock-in for this shift has closed. Please contact your supervisor.',
    // TIMEZONE_NOT_ALLOWED: the server's message names the phone's zone and the allowed ones (§7, 28 Oct) —
    // shown as it is; this text only when it has none
    'TIMEZONE_NOT_ALLOWED': 'Your phone is set to a different time zone. Set it to the company’s time zone and try again.',
    'OUTSIDE': 'You are outside your work area. Move inside it and clock in again.',
    'NOT_ALLOCATED_HERE': 'You are not assigned to this place. Choose your own work place, or ask your supervisor.',
    'NO_ALLOCATION': 'No work place is assigned to you yet. Please ask your supervisor.',
    'EVENT_NOT_ALLOWED': 'Clock-in is not allowed here right now. Please ask your supervisor.',
  };

  static String clockInRefusalText({required String code, required String message, required int status, num? distanceM,
      bool clockOutWaiting = false, DateTime? openSince, String? geoReason}) {
    if (code == 'ALREADY_CLOCKED_IN') {
      if (openSince != null && !clockOutWaiting) {
        return 'You are already clocked in on the server since ${AppDateFmt.dateTime(openSince)} — '
            'that session is still open. This clock-in was not saved.';
      }
      return clockOutWaiting
          ? 'The server still shows you clocked in: your last clock-out has not reached it yet. '
              'It is sent automatically — try again once Sync shows it was sent. This clock-in was not saved.'
          : 'You are already clocked in on the server — another clock-in is still open. '
              'This clock-in was not saved. If that is wrong, ask your manager to close the open session.';
    }
    final dist = distanceM == null ? '' : ' (${distanceM.round()} m away)';
    if (code == 'TIMEZONE_NOT_ALLOWED' && message.trim().isNotEmpty) return message.trim();
    final own = code == 'GEOFENCE_REFUSED'
        ? (clockInRefusalWords[geoReason ?? ''] ?? clockInRefusalWords['OUTSIDE'])
        : clockInRefusalWords[code];
    if (own != null) return '$own$dist';
    // never a raw code (owner: never show errors) — the server's own words, else plain words
    return message.isNotEmpty ? '$message$dist' : 'This clock-in was not accepted. Please try again, or ask your supervisor.$dist';
  }

  /// v10.5 (audit 3): online clock-in. Returns '' = clocked in (accepted), a message = refused by
  /// the server (the local record is removed, nothing changes on the phone, the employee may try
  /// again), null = the server could not be reached (the caller continues offline: the record is
  /// marked offline, so the server can never refuse it later).
  Future<String?> _clockInOnline({required String attendanceId, required String empId, required String empName,
      required String job, required String city, Uint8List? photoBytes, required DateTime at}) async {
    final prefs = await SharedPreferences.getInstance();
    final when = clockInStampFor(at, DateTime.now());   // owner 23 Nov: the confirm, not after the checks
    final gps = await _getValidGPS();
    final lat = gps['lat']!, lng = gps['lng']!;
    if (lat == 0 && lng == 0) return 'No GPS position yet. Move to an open place and try again.';
    final selectedLocationName = prefs.getString('selected_location_name') ?? '';
    final selectedLocAddress = prefs.getString('selected_location_address') ?? '';
    Uint8List? uploadBytes;
    String? profileBase64;
    if (photoBytes != null && photoBytes.isNotEmpty) {
      try {
        uploadBytes = await AttendanceRepository.compressForUpload(photoBytes);
        profileBase64 = base64Encode((await _compressForStorage(photoBytes)) ?? uploadBytes);
      } catch (_) {}
    }
    final model = AttendanceModel(
      attendance_in_id: attendanceId, emp_id: empId, emp_name: empName, job: job,
      lat_in: lat.toString(), lng_in: lng.toString(), city: city,
      address: selectedLocAddress.isNotEmpty ? selectedLocAddress : _locationVM.shopAddress.value,
      location_name: selectedLocationName, attendance_mode: 'online',
      attendance_in_date: when, attendance_in_time: when, profile: profileBase64,
      company_code: DBHelper.getCompanyCode() ?? '', posted: 0,
    );
    // Phase 0 (17 Oct audit A1): the previous session's clock-out goes first (≤ 15 s). Otherwise
    // the server still has that session open and refuses this clock-in (ALREADY_CLOCKED_IN).
    try {
      final outRepo = AttendanceOutRepository();
      if ((await outRepo.getUnposted()).isNotEmpty) {
        await outRepo.syncUnposted().timeout(const Duration(seconds: 15));
      }
    } catch (_) {}
    AttendanceRepository.hold(attendanceId);   // the periodic sync must not post it at the same time
    var saved = false;
    try {
      await _repo.add(model);
      saved = true;
      if (uploadBytes != null) await AttendanceRepository.saveSelfie(attendanceId, uploadBytes);
      final res = await _repo.postNow(model, uploadBytes).timeout(const Duration(seconds: 60));
      if (res.rejected) {
        // refused: undo everything on the phone, show the server's reason
        await _repo.delete(attendanceId);
        await AttendanceRepository.deleteSelfie(attendanceId);
        lastClockInRefusalCode = res.code;
        lastOpenSession = res.openSession;
        var outWaiting = false;
        if (res.code == 'ALREADY_CLOCKED_IN') {
          try { outWaiting = (await AttendanceOutRepository().getUnposted()).isNotEmpty; } catch (_) {}
        }
        return clockInRefusalText(code: res.code, message: res.message, status: res.status, distanceM: res.distanceM,
            clockOutWaiting: outWaiting, openSince: res.openSince, geoReason: res.geoReason);
      }
      if (!res.ok) {
        // not reached / server busy: the SAME record (same clientRef, so a copy the server may
        // already hold is never doubled) stays on the phone as an offline clock-in
        await _keepAsOffline(model, when);
        return null;
      }
      lastClockInWarnings = ClockInPostResult.warnings(res.checks);
      return await _clockedInLocally(attendanceId, when, 'online');
    } catch (e) {
      // v10.10 (audit C1): EVERY failure after the row exists — not only a timeout — keeps the
      // same record (same clientRef) as an offline clock-in. Before, a socket / format / DB error
      // reported "failed" while the unsent row was still posted later, and the employee's retry
      // made a second clock-in with a new id.
      if (!saved) {
        debugPrint('❌ [VM] online clock-in could not be saved: $e');
        return 'Clock-in could not be saved on this phone. Please try again.';
      }
      debugPrint('⚠️ [VM] online clock-in not confirmed ($e) — kept as offline clock-in');
      await _keepAsOffline(model, when);
      return null;
    } finally {
      AttendanceRepository.release(attendanceId);
    }
  }

  Future<void> _keepAsOffline(AttendanceModel model, DateTime when) async {
    model.attendance_mode = 'offline';
    model.posted = 0;
    await _repo.add(model);   // replaces the row (same id)
    await _clockedInLocally(model.attendance_in_id.toString(), when, 'offline');
  }

  Future<String> _clockedInLocally(String attendanceId, DateTime when, String mode) async {
    WfUsage.note('clock_in', offline: mode == 'offline');   // Phase D (28 Oct): success signal
    final prefs = await SharedPreferences.getInstance();
    {
      _clockInTime = when;
      isClockedIn.value = true;
      elapsedTime.value = '00:00:00';
      _startTimer();
      await prefs.setString(_keyClockInTime, when.toIso8601String());
      await prefs.remove(kLocOffSince);   // prod 5 Nov: a new session gets its full location-off grace
      await WfClockInWindow.noteClockIn(when);   // Work-Force (28 Oct): first clock-in of a shift
      await prefs.setString(_keyCurrentId, attendanceId);
      await prefs.setString(_keyAttendanceId, attendanceId);
      await prefs.setString('clockInAttendanceId', attendanceId);
      await prefs.setBool(_keyIsClockedIn, true);
      await prefs.setInt(_keySecondsPassed, 0);
      await prefs.setString('attendance_in_mode', mode);
      await prefs.remove('clockOutDistance');
      await prefs.remove('backupDistance');
      await prefs.remove('fastClockOutDistance');
      _serialCounter++;
      await _saveSerialCounter();
      AppToast.getSnackbar(mode == 'online' ? 'Clock-In Successful' : 'Clocked in (offline)',
          mode == 'online' ? 'You are now clocked in' : 'Saved on this phone — it will be sent when the server is reached',
          backgroundColor: Colors.green);
      unawaited(fetchAllAttendance());
      return '';
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – ATD ID BUILDER
  // ─────────────────────────────────────────────────────────────────────────
  String _buildAttendanceId({required String empId}) {
    // Contract (15 Oct): the same company day the serial check used (WfToday.companyToday sets it)
    final now = WfToday.lastCompanyToday ?? DateTime.now();
    final day = DateFormat('dd').format(now);
    final month = DateFormat('MMM').format(now);
    final year = DateFormat('yy').format(now); // same day/month next year ≠ same id
    final serial = _serialCounter.toString().padLeft(3, '0');
    // v9.5: the FULL employee code (EMP-0007). Before, empId was the old numeric id, which the
    // new server does not have (always 0) → "EMP-00" for everyone → shared ids and client refs.
    final empPart = WfIds.attendancePart(empId);

    final String companyCode = DBHelper.getCompanyCode() ?? '';

    String id;
    if (companyCode.isNotEmpty) {
      id = '$companyCode-ATD-$empPart-$day-$month-$year-$serial';
    } else {
      id = 'ATD-$empPart-$day-$month-$year-$serial';
    }

    debugPrint('🆔 Generated ID: $id (counter: $_serialCounter, company: $companyCode)');
    return id;
  }

  Future<bool> _idExistsInDb(String id) async {
    try {
      return await _repo.idExists(id);
    } catch (e) {
      debugPrint('❌ [VM] _idExistsInDb error: $e');
      return false;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – FETCH / ADD / DELETE
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> fetchAllAttendance() async {
    try {
      final records = await _repo.getAll();
      allAttendance.value = records;
    } catch (e) {
      debugPrint('⚠️ [VM] fetchAllAttendance failed: $e');
    }
  }

  Future<void> addAttendance(AttendanceModel model) async {
    await _repo.add(model);
    try {
      await fetchAllAttendance();
    } catch (e) {
      debugPrint('⚠️ [VM] addAttendance – fetchAll failed: $e');
    }
  }

  Future<void> deleteAttendance(String id) async {
    await _repo.delete(id);
    try {
      await fetchAllAttendance();
    } catch (e) {
      debugPrint('⚠️ [VM] deleteAttendance – fetchAll failed: $e');
    }
  }

  Future<void> syncNow() async {
    final status = await _internetStatus();
    if (status != 'none') {
      debugPrint('🌐 [VM] Manual sync triggered');
      // Repo removes cache entries only for rows that actually posted.
      await _syncUnpostedAndPrune(); // v10.10 (audit M8)
      try {
        await fetchAllAttendance();
      } catch (e) {
        debugPrint('⚠️ [VM] syncNow – fetchAll failed: $e');
      }
    } else {
      debugPrint('🌐 [VM] No internet – sync skipped');
    }
  }

  Future<void> clearClockInState() async {
    _stopTimer();
    // Engine Stage 1: the next clock-in decides the engine again; no fix stays in a hand-over file
    unawaited(WfEngine.clearAtClockOut());
    unawaited(WfEngineFixes.clear());
    isClockedIn.value = false;
    _clockInTime = null;
    elapsedTime.value = '00:00:00';

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyClockInTime);
    await prefs.remove(_keyTotalTime);
    await prefs.remove(kLocOffSince);   // prod 5 Nov: never carried into the next clock-in
    await prefs.setInt(_keySecondsPassed, 0);
    await markClockedOut(prefs);   // v9.5: all clock flags + the native service

    final currentId = prefs.getString(_keyCurrentId);
    if (currentId != null) {
      await prefs.setString('usedAttendanceId', currentId);
      await prefs.remove(_keyCurrentId);
    }

    debugPrint('🔄 [VM] Clock-in state cleared');
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – DUPLICATE CLEANUP
  // ─────────────────────────────────────────────────────────────────────────
  Future<bool> checkForDuplicate(String attendanceId) async {
    try {
      final records = await _repo.getAll();
      return records.any((r) => r.attendance_in_id == attendanceId);
    } catch (e) {
      debugPrint('❌ [VM] checkForDuplicate error: $e');
      return false;
    }
  }

  Future<void> cleanDuplicateRecords() async {
    try {
      final allRecords = await _repo.getAll();
      final seen = <String>{};
      final toDelete = <String>[];

      for (final r in allRecords) {
        final id = r.attendance_in_id?.toString() ?? '';
        if (id.isEmpty) continue;
        if (seen.contains(id)) {
          toDelete.add(id);
        } else {
          seen.add(id);
        }
      }

      for (final id in toDelete) {
        await _repo.delete(id);
        debugPrint('🗑️ [VM] Removed duplicate: $id');
      }

      if (toDelete.isNotEmpty) {
        debugPrint('✅ [VM] Cleaned ${toDelete.length} duplicates');
        await fetchAllAttendance();
      } else {
        debugPrint('✅ [VM] No duplicates found');
      }
    } catch (e) {
      debugPrint('❌ [VM] cleanDuplicateRecords error: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – BACKGROUND TASKS AFTER CLOCK-IN
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> _handleBackgroundTasks({
    required String attendanceId,
    required String empId,
    required String empName,
    required String job,
    required String city,
    Uint8List? photoBytes,
  }) async {
    debugPrint('🛰 [VM] Background tasks started...');

    try {
      final prefs = await SharedPreferences.getInstance();

      await prefs.setString(_keyClockInTime, _clockInTime!.toIso8601String());
      await prefs.setString(_keyCurrentId, attendanceId);
      await prefs.setString(_keyAttendanceId, attendanceId);
      await prefs.setString('clockInAttendanceId', attendanceId);
      await prefs.setBool(_keyIsClockedIn, true);
      await prefs.setInt(_keySecondsPassed, 0);
      await prefs.remove(_keyTotalTime);

      final gps = await _getValidGPS();
      final lat = gps['lat']!;
      final lng = gps['lng']!;

      final String selectedLocAddress = prefs.getString('selected_location_address') ?? '';
      final String selectedLocationName = prefs.getString('selected_location_name') ?? '';
      String address = selectedLocAddress.isNotEmpty
          ? selectedLocAddress
          : _locationVM.shopAddress.value;

      if (address.isEmpty) {
        debugPrint('📍 [VM] No pre-set address — reverse-geocoding $lat,$lng');
        address = await _reverseGeocode(lat, lng);
      }

      final DateTime clockInNow = _clockInTime ?? DateTime.now();

      String? profileBase64;
      if (photoBytes != null && photoBytes.isNotEmpty) {
        try {
          final Uint8List? compressed = await _compressForStorage(photoBytes);
          final Uint8List storageBytes = compressed ?? photoBytes;
          profileBase64 = base64Encode(storageBytes);
          // Upload copy (JPEG ~640px) kept in RAM AND on disk so a restart or a
          // failed first POST no longer degrades the server image to 60×60.
          final Uint8List uploadBytes =
          await AttendanceRepository.compressForUpload(photoBytes);
          _uploadBytesCache[attendanceId] = uploadBytes;
          await AttendanceRepository.saveSelfie(attendanceId, uploadBytes);
          debugPrint('📸 [VM] Profile compressed: ${photoBytes.length} B → ${storageBytes.length} B');
        } catch (e) {
          debugPrint('❌ [VM] base64Encode FAILED: $e');
          profileBase64 = null;
        }
      }

      final String companyCode = DBHelper.getCompanyCode() ?? '';
      debugPrint('🏢 [VM] company_code: "$companyCode"');

      final model = AttendanceModel(
        attendance_in_id: attendanceId,
        emp_id: empId,
        emp_name: empName,
        job: job,
        lat_in: lat.toString(),
        lng_in: lng.toString(),
        city: city,
        address: address,
        location_name: selectedLocationName,
        attendance_mode: prefs.getString('attendance_in_mode') ?? 'online',
        attendance_in_date: clockInNow,
        attendance_in_time: clockInNow,
        profile: profileBase64,
        company_code: companyCode,
        posted: 0,
      );
      await addAttendance(model);
      debugPrint('✅ [VM] Saved to local DB: $attendanceId');
      AttendanceRepository.release(attendanceId); // enriched row is final — may post now

      final status = await _internetStatus().timeout(
        const Duration(seconds: 3),
        onTimeout: () => 'none',
      );

      if (status != 'none') {
        debugPrint('🌐 [VM] Syncing to server...');
        await _syncUnpostedAndPrune(); // v10.10 (audit M8)
        try {
          await fetchAllAttendance();
        } catch (_) {}
        debugPrint('✅ [VM] Server sync complete');
      } else {
        debugPrint('🌐 [VM] No internet – will sync later');
      }
    } catch (e) {
      AttendanceRepository.release(attendanceId); // never leave the row held
      debugPrint('⚠️ [VM] Background tasks error: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – GPS HELPERS
  // ─────────────────────────────────────────────────────────────────────────
  Future<String> _reverseGeocode(double lat, double lng) async {
    if (lat == 0.0 && lng == 0.0) return '';
    // v7: through our server (POST /geo/reverse); used up / offline → the coordinates
    return (await WfGeo.reverse(lat, lng)).address;
  }

  Future<bool> _isLocationServiceOn() async {
    try {
      return await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return true;
    }
  }

  /// v10.10 (audit S1): the punch's position is a FRESH fix (≤10 s old; the pre-clock-in check
  /// just took one) — never the view model's cached value or the last-known position. None →
  /// 0,0, which the online clock-in refuses ("No GPS position yet") and an offline one sends
  /// as "no location" (§3.5).
  Future<Map<String, double>> _getValidGPS() async {
    // 21 Oct: no fresh fix in time → the pre-clock-in check's own fix (≤ 5 min), not 0,0
    final pos = await WfFreshFix.forPunch(wait: Duration(seconds: WfPolicy.clockInFixWaitSec));   // /config clockIn.freshFixWaitSec, else 15
    if (pos != null) {
      debugPrint('✅ [GPS] Fresh: ${pos.latitude}, ${pos.longitude} ±${pos.accuracy.toStringAsFixed(0)} m');
      return {'lat': pos.latitude, 'lng': pos.longitude};
    }
    debugPrint('⚠️ [GPS] no fresh fix — no position for this punch');
    return {'lat': 0.0, 'lng': 0.0};
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – INTERNET CHECK
  // ─────────────────────────────────────────────────────────────────────────
  // ✅ FIX #8: Pehle yeh gate HEAD https://www.google.com par depend karta tha —
  // jin carriers/networks par google slow ya filtered tha wahan har clock-in ka
  // sync 'none' samajh kar skip ho jata tha (jabke tracking connectivity_plus
  // use karti thi aur chalti rehti thi). Ab wahi connectivity_plus check use
  // hota hai jo tracking mein proven hai. Return values ('fast'/'none')
  // unchanged hain taake call-sites ki logic same rahe. Error par fail-OPEN:
  // POST attempt hone do — fail hua to row posted=0 rahegi aur periodic
  // sync (FIX #7) retry kar lega.
  Future<String> _internetStatus() async {
    try {
      final results = await _connectivity.checkConnectivity();
      final bool online = results.isNotEmpty &&
          results.any((r) => r != ConnectivityResult.none);
      return online ? 'fast' : 'none';
    } catch (_) {
      return 'fast'; // fail-open — sync attempt ko block mat karo
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – TIMER
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> _restoreClockState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();   // F1: the native service writes these while the app is closed
    final clockInString = prefs.getString(_keyClockInTime);

    // F1 (prod 4 Nov, MSFAB1 EMP-0007): the saved clock-in time alone is not a session — the native
    // service's automatic clock-out leaves it and sets isClockedIn=false + the pending event, which
    // the home card applies. Restoring here put "Clocked in" back on screen after that.
    bool mayRestore() => mayRestoreClockIn(
          clockInTime: prefs.getString(_keyClockInTime),
          isClockedIn: _safeReadBool(prefs, _keyIsClockedIn),
          timerFrozen: _safeReadBool(prefs, 'is_timer_frozen'),
          criticalEventPending: _safeReadBool(prefs, 'has_critical_event_pending'),
        );
    if (clockInString != null && !mayRestore()) {
      debugPrint('🛡️ [VM] Saved clock-in $clockInString not restored — clocked out / automatic clock-out pending');
      return;
    }

    if (clockInString != null) {
      _clockInTime = DateTime.parse(clockInString);

      // v10.5 (audit 11): a session is closed on restart only when its deadline (shift end /
      // most open hours, WfShiftClock) has passed — at that deadline. A night shift that started
      // yesterday evening is NOT closed just because the date changed.
      final d = await WfShiftClock.forClockIn(_clockInTime!);
      if (d != null && !DateTime.now().isBefore(d.at)) {
        debugPrint('⚠️ [VM] Session past its deadline ${d.at} — auto clock-out at that time');
        try {
          // OUT VM is registered right after this VM in main(); wait briefly.
          for (int i = 0; i < 10 && !Get.isRegistered<AttendanceOutViewModel>(); i++) {
            await Future.delayed(const Duration(milliseconds: 300));
          }
          if (Get.isRegistered<AttendanceOutViewModel>()) {
            final empId = _safeReadString(prefs, 'emp_id');
            await Get.find<AttendanceOutViewModel>().clockOut(
              empId: empId,
              clockOutTime: d.at,
              isAuto: true,
              reason: d.reason,
            );
            return; // clockOut() clears the clock-in state itself
          }
        } catch (e) {
          debugPrint('❌ [VM] deadline auto clock-out failed: $e');
        }
        await clearClockInState();
        return;
      }

      // F1: the deadline lookup waits on /config — the card may have applied an automatic
      // clock-out meanwhile; check again before switching the session on
      await prefs.reload();
      if (!mayRestore() || prefs.getString(_keyClockInTime) != clockInString) {
        debugPrint('🛡️ [VM] Clock-in $clockInString ended while restoring — not shown as running');
        if (prefs.getString(_keyClockInTime) == null) _clockInTime = null;
        return;
      }
      isClockedIn.value = true;
      _startTimer();
      debugPrint('🔄 [VM] Restored clock-in state from: $_clockInTime');
      // Build 94 (prod vivo: 73 of 133 shifts under 60 points): the phone killed the app and the
      // tracker never came back when the app was opened again. A restored session restarts it
      // (safe when it is already running).
      unawaited(BackgroundTracker().ensureRunning());
    }
  }

  void _startTimer() {
    if (_clockInTime == null) return;
    _timer?.cancel();

    // v10.10 (audit week 3): once a minute (was every second). The home card's own 1-second
    // ticker drives the clock text on screen; this one only keeps the saved total time current.
    void tick() {
      final duration = DateTime.now().difference(_clockInTime!);
      String two(int n) => n.toString().padLeft(2, '0');
      elapsedTime.value =
      '${two(duration.inHours)}:${two(duration.inMinutes.remainder(60))}:${two(duration.inSeconds.remainder(60))}';
      _saveTotalTime(elapsedTime.value);
    }
    tick();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => tick());

    debugPrint('✅ [VM] Timer started');
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    debugPrint('🛑 [VM] Timer stopped');
  }

  /// F1: a flag the native service may have written; anything but a bool = not known (null).
  bool? _safeReadBool(SharedPreferences prefs, String key) {
    try {
      final dynamic raw = prefs.get(key);
      return raw is bool ? raw : null;
    } catch (_) {
      return null;
    }
  }

  String _safeReadString(SharedPreferences prefs, String key) {
    try {
      final dynamic raw = prefs.get(key);
      if (raw == null) return '';
      return raw.toString();
    } catch (_) {
      return '';
    }
  }

  String _safeReadStringFallback(SharedPreferences prefs, List<String> keys) {
    for (final key in keys) {
      try {
        final dynamic raw = prefs.get(key);
        if (raw != null) {
          final String val = raw.toString().trim();
          if (val.isNotEmpty) {
            return val;
          }
        }
      } catch (_) {}
    }
    return '';
  }

  Future<void> _saveTotalTime(String time) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyTotalTime, time);
  }

  /// v10.5 (audit 4): the copy kept with the record is the same JPEG the server accepts (it was a
  /// 60 px PNG, which the server refuses when the on-disk copy is gone).
  Future<Uint8List?> _compressForStorage(Uint8List original) async {
    try {
      return await AttendanceRepository.compressForUpload(original);
    } catch (e) {
      debugPrint('❌ [VM] _compressForStorage error: $e');
      return null;
    }
  }

}
