import 'dart:async';
import '../Services/wf_evidence.dart';
import '../Services/wf_usage.dart';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import '../Models/attendanceOut_model.dart';
import '../Repositories/attendance_out_repository.dart';
import '../Repositories/attendance_repository.dart';
import 'attendance_view_model.dart';
import 'location_view_model.dart';
import 'location_tracker_bulk_viewmodel.dart' show LocationBulkTracker;
import '../Services/battery_consumption_service.dart'; // ✅ NEW
import '../Services/attendance_sync_service.dart';
import '../Services/wf_api.dart';
import '../Services/wf_breaks.dart';
import '../Services/wf_fresh_fix.dart';
import '../Services/wf_outbox.dart';
import '../Services/wf_sync_scheduler.dart';
import '../Services/wf_policy.dart';

class AttendanceOutViewModel extends GetxController {
  // ── Dependencies ──────────────────────────────────────────────────────────
  final AttendanceOutRepository _repo         = AttendanceOutRepository();
  final LocationViewModel       _locVM        = Get.put(LocationViewModel());
  final AttendanceViewModel     _inVM         = Get.find<AttendanceViewModel>();
  // v9.4: connectivity via WfNet.check() (capture-aware)

  // ── Observables ───────────────────────────────────────────────────────────
  var allAttendanceOut = <AttendanceOutModel>[].obs;

  // ── Timers ────────────────────────────────────────────────────────────────
  Timer? _periodicSyncTimer;

  // ── SharedPreferences keys ────────────────────────────────────────────────
  static const String _keyClockInTime        = 'clockInTime';
  static const String _keyIsClockedIn        = 'isClockedIn';
  static const String _keyAttendanceId       = 'attendanceId';
  static const String _keyCurrentId          = 'currentAttendanceId';
  static const String _keyClockInAltId       = 'clockInAttendanceId';
  static const String _keyBackupData         = 'backupClockOutData';
  static const String _keyHasBackup          = 'hasBackupClockOutData';
  static const String _keyBackupDistance     = 'backupDistance';
  static const String _keyClockOutDistance   = 'clockOutDistance';
  static const String _keyFastData           = 'fastClockOutData';
  static const String _keyHasFastData        = 'hasFastClockOutData';
  static const String _keyFastClockOutTime   = 'fastClockOutTime';
  static const String _keyFastClockOutDist   = 'fastClockOutDistance';
  static const String _keyFastClockOutReason = 'fastClockOutReason';
  static const String _keyCriticalEvent      = 'has_critical_event_pending';

  // ─────────────────────────────────────────────────────────────────────────
  // LIFECYCLE
  // ─────────────────────────────────────────────────────────────────────────

  @override
  void onInit() {
    super.onInit();
    fetchAllAttendanceOut();
    // Order matters: restore pending clock-outs into SQLite first, then sync.
    // Run sequentially so two syncs never race on the same rows.
    () async {
      await restoreFromBackupIfNeeded();
      await restoreFastDataOnStartup();
      await _syncUnposted();
      // v10.5: the old-server recovery (re-sent 7 days of clock-outs) is gone — /attendance/verify checks
      await fetchAllAttendanceOut();
    }();
    // v10.5 (audit 11): no 23:58 timer here — TimerCard + WfShiftClock own the automatic clock-out
    _startPeriodicSyncTimer();
  }

  @override
  void onClose() {
    _periodicSyncTimer?.cancel();
    WfSyncScheduler.unregister('attendance-out');
    super.onClose();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE - Reverse Geocoding Helper
  // ─────────────────────────────────────────────────────────────────────────

  /// Convert latitude and longitude to human-readable address
  Future<String> _getAddressFromLatLng(double lat, double lng) async {
    // v7: through our server (POST /geo/reverse), never the phone's geocoder;
    // map actions used up / offline → the coordinates.
    return (await WfGeo.reverse(lat, lng)).address;
  }

  /// Get location name from SharedPreferences (for geofencing users)
  Future<String> _getLocationName() async {
    final prefs = await SharedPreferences.getInstance();
    // Get the selected location name from geofencing selection
    final locationName = prefs.getString('selected_location_name');
    if (locationName != null && locationName.isNotEmpty) {
      debugPrint('📍 [OutVM] Geofencing location name: $locationName');
      return locationName;
    }
    debugPrint('📍 [OutVM] Normal user - no location name');
    return '';
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – Image compression
  // Oracle PL/SQL VARCHAR2 max = 32,767 bytes. Base64 adds ~33% overhead.
  // Target: ≤ 18,000 raw bytes → ≤ 24,000 base64 chars (safe buffer).
  // ─────────────────────────────────────────────────────────────────────────

  /// Compresses until base64 ≤ AttendanceOutRepository.maxImageBase64Chars.
  /// The ORDS handler binds the image as an implicit VARCHAR2 (32,767 B max);
  /// an uncompressed 95-quality selfie (0.3–2 MB) blew straight past it.
  /// v10.5 (audit 4): the same JPEG compressor as the clock-in (≈640 px, q60, far below 2 MB) —
  /// the old ladder down to 128 px existed only for the Oracle 32 KB limit.
  Future<String?> _compressAndEncodeImage(Uint8List? photoBytes) async {
    if (photoBytes == null || photoBytes.isEmpty) return null;
    try {
      final out = await AttendanceRepository.compressForUpload(photoBytes);
      if (out.isNotEmpty && out.length <= 2 * 1024 * 1024) return base64Encode(out);
    } catch (_) {}
    const int limit = AttendanceOutRepository.maxImageBase64Chars;

    try {
      if (base64Encode(photoBytes).length <= limit) {
        debugPrint('📸 [OutVM] Image already ≤ $limit chars — no compression');
        return base64Encode(photoBytes);
      }

      // Ladder: shrink dimensions first, then quality.
      const List<(int, int)> ladder = [
        (480, 60), (400, 50), (320, 45), (256, 40), (200, 35), (160, 30), (128, 25),
      ];
      Uint8List? best;
      for (final (side, q) in ladder) {
        final out = await FlutterImageCompress.compressWithList(
          photoBytes,
          minWidth: side,
          minHeight: side,
          quality: q,
          format: CompressFormat.jpeg,
          autoCorrectionAngle: true,
        );
        if (out.isEmpty) continue;
        best = out;
        final b64 = base64Encode(out);
        if (b64.length <= limit) {
          debugPrint('📸 [OutVM] Compressed ${photoBytes.length} B → ${out.length} B '
              '(${side}px q$q) | base64 ${b64.length} chars');
          return b64;
        }
      }
      if (best != null) {
        final b64 = base64Encode(best);
        if (b64.length <= limit) return b64;
      }
      debugPrint('⚠️ [OutVM] Could not fit image under $limit chars — sending without image');
      return null;
    } catch (e) {
      debugPrint('⚠️ [OutVM] Compression failed, skipping image: $e');
      return null;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – PRIMARY CLOCK-OUT (UPDATED with custom parameters)
  // ─────────────────────────────────────────────────────────────────────────

  // v10.10 (audit H1): ONE clock-out per clock-in. The server always accepts an offline
  // clock-out (§7.2), so a second one (auto + manual, a restored native clock-out, a double tap)
  // was stored as a second record. A clock-out row for the clock-in's id means it is done.
  static final Set<String> _outInProgress = <String>{};

  Future<bool> _alreadyClockedOut(String id) async {
    if (_outInProgress.contains(id)) return true;
    try {
      return await _repo.getById(id) != null;
    } catch (_) {
      return false;
    }
  }

  /// Phase 1 (17 Oct audit): check AND mark in one synchronous step, before the first await.
  /// A manual and an automatic clock-out at the same moment both passed the old check (the mark
  /// was set only after the DB read) and both wrote a row. true = this call owns the clock-out
  /// of [id] (the caller removes the mark); false = another one runs or it is already done.
  Future<bool> _claimClockOut(String id) async {
    if (!_outInProgress.add(id)) return false;   // synchronous — runs before this call yields
    try {
      if (await _repo.getById(id) != null) {
        _outInProgress.remove(id);
        return false;
      }
    } catch (_) {
      // unreadable DB: go on, as before
    }
    return true;
  }

  // v10.10 (audit H2): no clock-in id on the phone → nothing of ours to close. Never invent an
  // id (UNKWN_/FAST_ orphans reached the server); close the server's own session if we know it.
  // v10.10 (server test 2): a break running at clock-out ends at the clock-out instant minus 1 ms
  // and is SENT BEFORE the clock-out. Before, BREAK_END was stamped after the clock-out (when
  // markClockedOut ran) and arrived after it, so the server closed the session without a break end.
  Future<void> _endBreakBefore(DateTime clockOutTime) async {
    try {
      await WfBreaks.endForClockOut(at: clockOutTime.subtract(const Duration(milliseconds: 1)));
      await WfBreaks.syncQueue().timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('⚠️ [OutVM] break end before clock-out: $e (it stays queued, stamped before the clock-out)');
    }
  }

  Future<void> _noClockInToClose(SharedPreferences prefs, String reason) async {
    debugPrint('⚠️ [OutVM] clock-out ($reason) with no clock-in id — nothing local to close');
    final sessionId = prefs.getString(WfApi.kSessionId);
    if (sessionId != null && sessionId.isNotEmpty) {
      try {
        await WfApi.closeForeignSession(sessionId).timeout(const Duration(seconds: 20));
      } catch (e) {
        debugPrint('⚠️ [OutVM] closing server session $sessionId failed: $e');
      }
    }
    await _inVM.clearClockInState();
  }

  Future<void> clockOut({
    required String empId,
    DateTime? clockOutTime,
    double? totalDistance,
    bool isAuto = false,
    String reason = 'manual',
    String? customLocationName,
    String? customAddress,
    String? clockOutImage,
    /// When restoring a stored clock-out, pass the ID that was captured at the
    /// time. Prefs may already hold a NEWER clock-in's ID.
    String? attendanceOutIdOverride,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    final DateTime outTime = clockOutTime ?? DateTime.now();

    debugPrint('🕐 [OutVM] Clock-out time: ${DateFormat('hh:mm:ss a').format(outTime)}');
    debugPrint('📱 [OutVM] Device time:    ${DateFormat('hh:mm:ss a').format(DateTime.now())}');
    debugPrint('🤖 [OutVM] Auto: $isAuto, Reason: $reason');

    final String? clockInStr = prefs.getString(_keyClockInTime);
    DateTime shiftStart;
    if (clockInStr != null && clockInStr.isNotEmpty) {
      try {
        shiftStart = DateTime.parse(clockInStr);
      } catch (e) {
        debugPrint('⚠️ [OutVM] clockOut — DateTime.parse failed for clockInStr="$clockInStr": $e');
        shiftStart = outTime;   // v10.10 (H2): unknown → 0, never an invented hour (the server times the session)
      }
    } else {
      debugPrint('⚠️ [OutVM] clockOut — clockInStr is null/empty; duration left to the server');
      shiftStart = outTime;
    }
    debugPrint('🕐 [OutVM] clockOut shiftStart=$shiftStart | outTime=$outTime | diff=${outTime.difference(shiftStart)}');
    final String totalTime = _formatDuration(outTime.difference(shiftStart));

    final double finalDistance = await _resolveDistance(
      provided: totalDistance,
      prefs: prefs,
      shiftStart: shiftStart,
    );

    // ✅ USE THE SAME ATTENDANCE IN ID - NO CONVERSION
    final String attendanceOutId = attendanceOutIdOverride
        ?? prefs.getString(_keyCurrentId)      // live clock-in id (cleared at clock-out)
        ?? prefs.getString(_keyClockInAltId)
        ?? prefs.getString(_keyAttendanceId)   // may be stale from an older session
        ?? '';
    if (attendanceOutId.isEmpty) {
      await _noClockInToClose(prefs, reason);
      return;
    }
    if (!await _claimClockOut(attendanceOutId)) {   // Phase 1 (17 Oct audit): marks it in progress
      debugPrint('🛡️ [OutVM] $attendanceOutId already clocked out — second clock-out ($reason) skipped');
      await _clearInStateIfOwner(prefs, attendanceOutId);
      return;
    }
    try {
    await _endBreakBefore(outTime);

    // ✅ Battery consumption tracking
    final int batteryUsed = await BatteryConsumptionService.getBatteryUsed();
    await BatteryConsumptionService.clearClockInBattery();
    debugPrint('🔋 [OutVM] Battery used this shift: $batteryUsed%');

    // ✅ Get location name (use custom if provided, otherwise get from prefs)
    String locationName = customLocationName ?? await _getLocationName();

    // ✅ Get address (use custom if provided, otherwise get from geocoding)
    String humanAddress = customAddress ?? '';

    // If no custom address, get from geocoding
    // v10.10 (audit S1): a fresh fix or no position (sent as location null) — never a cached one
    double currentLat = WfFreshFix.checkFix()?.latitude ?? 0.0;   // 21 Oct: the check's fix ≤ 5 min
    double currentLng = WfFreshFix.checkFix()?.longitude ?? 0.0;
    if (humanAddress.isEmpty) {
      try {
        final currentPosition = await WfFreshFix.get(wait: Duration(seconds: WfPolicy.clockOutFixWaitSec));
        if (currentPosition == null) throw TimeoutException('no fresh GPS fix');
        currentLat = currentPosition.latitude;
        currentLng = currentPosition.longitude;
        _locVM.globalLatitude1.value = currentLat;
        _locVM.globalLongitude1.value = currentLng;
        humanAddress = await _getAddressFromLatLng(currentLat, currentLng);
      } catch (e) {
        debugPrint('⚠️ [OutVM] Using cached location for geocoding: $e');
        humanAddress = _locVM.shopAddress.value;
      }
    }

    String address = humanAddress;
    if (isAuto && !address.contains('Auto clock-out')) {
      address = '$humanAddress (Auto clock-out: $reason at ${DateFormat('hh:mm a').format(outTime)})';
    }

    await _saveBackup(
      attendanceOutId: attendanceOutId,
      empId: empId,
      clockOutTime: outTime,
      totalTime: totalTime,
      totalDistance: finalDistance,
      address: address,
      reason: reason,
      locationName: locationName,
      clockOutImage: clockOutImage,
    );

    final model = AttendanceOutModel(
      attendance_out_id: attendanceOutId,
      emp_id: empId,
      total_time: totalTime,
      total_distance: finalDistance.toString(),
      lat_out: currentLat.toString(),   // same fix as the address (was cached VM value)
      lng_out: currentLng.toString(),
      address: address,
      location_name: locationName,
      reason: reason,
      attendance_out_time: outTime,
      attendance_out_date: outTime,
      posted: 0,
      company_code: DBHelper.getCompanyCode(),
      clock_out_image: clockOutImage,
      battery_used: batteryUsed,  // ✅ NEW
      attendance_mode: await _modeNow(prefs),
    );


    debugPrint('📊 [OutVM] Clock-out data:');
    debugPrint('   - ID: $attendanceOutId');
    debugPrint('   - Distance: ${finalDistance.toStringAsFixed(3)} km');
    debugPrint('   - Time: $totalTime');
    debugPrint('   - Reason: $reason');
    debugPrint('   - Location Name: ${locationName.isEmpty ? "(empty - normal user)" : locationName}');
    debugPrint('   - Address: $humanAddress');
    debugPrint('   - Battery Used: $batteryUsed%');

    await addAttendanceOut(model);
    await _postIfOnline(prefs, forId: attendanceOutId);

    // Only clear the live clock-in state if THIS clock-out belongs to the
    // session that is currently open. A restored clock-out from an earlier
    // day must never reset a shift the employee is in right now.
    await _clearInStateIfOwner(prefs, attendanceOutId);

    debugPrint('✅ [OutVM] Clock-out complete.');
    } finally {
      _outInProgress.remove(attendanceOutId);
    }
  }

  Future<void> _clearInStateIfOwner(SharedPreferences prefs, String outId) async {
    final String liveId = prefs.getString(_keyCurrentId)
        ?? prefs.getString(_keyAttendanceId)
        ?? prefs.getString(_keyClockInAltId)
        ?? '';
    final bool clockedIn = prefs.getBool(_keyIsClockedIn) ?? false;
    if (!clockedIn || liveId.isEmpty || liveId == outId) {
      await _inVM.clearClockInState();
      if (liveId == outId) {
        await prefs.remove(_keyAttendanceId);
        await prefs.remove(_keyClockInAltId);
      }
    } else {
      debugPrint('🛡️ [OutVM] Not clearing clock-in state: live=$liveId ≠ out=$outId');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – FAST CLOCK-OUT (< 1 second, UI unblocked)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> fastSaveAttendanceOut({
    String empId = '',
    required DateTime clockOutTime,
    required double totalDistance,
    bool isAuto = false,
    String reason = 'fast_manual',
    String? customLocationName,
    String? customAddress,
    Uint8List? photoBytes,
    String? clockInTimeStr,
    Map<String, dynamic>? earlyOut,   // §7 (D-107 C): kept on the row, sent as earlyOut
  }) async {
    debugPrint('⚡ [OutVM] Fast clock-out started');
    final prefs = await SharedPreferences.getInstance();

    // ── Resolve identity BEFORE anything slow ──────────────────────────────
    final String resolvedEmpId =
    empId.isNotEmpty ? empId : _safeEmpIdFromPrefs(prefs);

    final String attendanceOutId = prefs.getString(_keyCurrentId)      // live clock-in id first
        ?? prefs.getString(_keyClockInAltId)
        ?? prefs.getString(_keyAttendanceId)
        ?? '';
    if (attendanceOutId.isEmpty) {
      await _noClockInToClose(prefs, reason);
      return;
    }
    // Phase 1 (17 Oct audit): marked in progress by the claim itself, until the row exists (then the DB check covers it)
    if (!await _claimClockOut(attendanceOutId)) {
      debugPrint('🛡️ [OutVM Fast] $attendanceOutId already clocked out — second clock-out ($reason) skipped');
      await _clearInStateIfOwner(prefs, attendanceOutId);
      return;
    }
    // Phase 1 (17 Oct audit): nothing between the claim and the row may throw — the "in progress"
    // mark would stay and block every later clock-out until the app restarted
    try { await _endBreakBefore(clockOutTime); } catch (e) { debugPrint('⚠️ [OutVM Fast] break end: $e'); }

    final String? resolvedClockInStr = clockInTimeStr ?? prefs.getString(_keyClockInTime);
    String totalTime = '00:00:00';
    if (resolvedClockInStr != null && resolvedClockInStr.isNotEmpty) {
      try {
        totalTime = _formatDuration(clockOutTime.difference(DateTime.parse(resolvedClockInStr)));
      } catch (e) {
        debugPrint('⚠️ [OutVM Fast] clockInStr parse failed "$resolvedClockInStr": $e');
      }
    }

    int fastBatteryUsed = 0;
    try {
      fastBatteryUsed = await BatteryConsumptionService.getBatteryUsed();
      await BatteryConsumptionService.clearClockInBattery();
    } catch (_) {}

    String locationName = customLocationName ?? '';
    try { if (customLocationName == null) locationName = await _getLocationName(); } catch (_) {}
    String companyCode = DBHelper.getCompanyCode() ?? '';
    try { if (companyCode.isEmpty) companyCode = await DBHelper.getCompanyCodeAsync(); } catch (_) {}

    // ── PHASE 1: durable row NOW (cached GPS, no image yet) ────────────────
    // Previously the SQLite insert was deferred behind Geolocator (≤7 s) +
    // reverse-geocoding + addPostFrameCallback, and the POST behind a 10 s
    // Timer. Killing the app in that window lost the clock-out. Now the row
    // exists before this method yields to anything slow.
    // v10.10 (S1): never a cached position; 21 Oct: the check's own fix (≤ 5 min) still counts
    double latOut = WfFreshFix.checkFix()?.latitude ?? 0.0;
    double lngOut = WfFreshFix.checkFix()?.longitude ?? 0.0;
    String humanAddress = customAddress ?? _locVM.shopAddress.value;

    final model = AttendanceOutModel(
      attendance_out_id: attendanceOutId,
      emp_id: resolvedEmpId,
      total_time: totalTime,
      total_distance: totalDistance.toStringAsFixed(3),
      lat_out: latOut.toString(),
      lng_out: lngOut.toString(),
      address: humanAddress,
      location_name: locationName,
      reason: reason,
      attendance_out_time: clockOutTime,
      attendance_out_date: clockOutTime,
      posted: 0,
      company_code: companyCode,
      clock_out_image: null,
      battery_used: fastBatteryUsed,
      attendance_mode: await _modeNow(prefs).catchError((_) => 'offline'),
      early_out: earlyOut == null ? null : jsonEncode(earlyOut),
    );
    // Hold BEFORE insert so a concurrent sync (timer_card._triggerAutoSync)
    // cannot post the row without its selfie. Released after Phase 2.
    AttendanceOutRepository.hold(attendanceOutId);
    try {
      await _repo.add(model);
      _outInProgress.remove(attendanceOutId);
      WfUsage.note('clock_out', offline: model.attendance_mode == 'offline');   // Phase D (28 Oct)
    } catch (e) {
      _outInProgress.remove(attendanceOutId);
      AttendanceOutRepository.release(attendanceOutId);
      rethrow;
    }
    debugPrint('⚡ [OutVM] Phase 1: row persisted id=$attendanceOutId');

    // Restore blob (for cold-start restore if the app dies before Phase 3).
    final Map<String, dynamic> fastData = {
      'fast_attendanceId': attendanceOutId,
      'fast_empId': resolvedEmpId,
      'fast_clockOutTime': clockOutTime.toIso8601String(),
      'fast_totalTime': totalTime,
      'fast_totalDistance': totalDistance,
      'fast_latOut': latOut,
      'fast_lngOut': lngOut,
      'fast_address': humanAddress,
      'fast_location_name': locationName,
      'fast_reason': reason,
      'fast_savedAt': DateTime.now().millisecondsSinceEpoch.toString(),
      'fast_company_code': companyCode,
      'fast_battery_used': fastBatteryUsed,
    };
    await prefs.setString(_keyFastData, jsonEncode(fastData));
    await prefs.setBool(_keyHasFastData, true);
    await prefs.setDouble(_keyClockOutDistance, totalDistance);
    await prefs.setString(_keyFastClockOutTime, clockOutTime.toIso8601String());
    await prefs.setDouble(_keyFastClockOutDist, totalDistance);
    await prefs.setString(_keyFastClockOutReason, reason);

    // ── PHASE 2: enrichment (image + fresh GPS + address) ──────────────────
    // Any failure here is non-fatal: the row from Phase 1 still posts.
    String? imageB64;
    try {
      imageB64 = await _compressAndEncodeImage(photoBytes);
    } catch (e) {
      debugPrint('⚠️ [OutVM Fast] image step failed: $e');
    }

    if (customAddress == null) {
      try {
        final pos = await WfFreshFix.get(wait: Duration(seconds: WfPolicy.clockOutFixWaitSec));
        if (pos == null) throw TimeoutException('no fresh GPS fix');
        latOut = pos.latitude;
        lngOut = pos.longitude;
        // E2E 21 Nov: the age / accuracy kept in Phase 1 were the check fix's (277 s old) — now this fix's
        unawaited(WfEvidence.rememberFixNow('out|$attendanceOutId', latOut, lngOut));
        _locVM.globalLatitude1.value = latOut;
        _locVM.globalLongitude1.value = lngOut;
        humanAddress = await _getAddressFromLatLng(latOut, lngOut)
            .timeout(const Duration(seconds: 6), onTimeout: () => humanAddress);
        _locVM.shopAddress.value = humanAddress;
      } catch (e) {
        debugPrint('⚠️ [OutVM Fast] Using cached location: $e');
      }
    }

    try {
      await _repo.updateEnrichment(
        attendanceOutId,
        latOut: latOut.toString(),
        lngOut: lngOut.toString(),
        address: humanAddress,
        clockOutImage: imageB64,
      );
      if (imageB64 != null) {
        fastData['fast_clock_out_image'] = imageB64;
        fastData['fast_address'] = humanAddress;
        await prefs.setString(_keyFastData, jsonEncode(fastData));
      }
      debugPrint('⚡ [OutVM] Phase 2: enrichment saved (image=${imageB64?.length ?? 0} chars)');
    } catch (e) {
      debugPrint('⚠️ [OutVM Fast] enrichment update failed (row still pending): $e');
    } finally {
      AttendanceOutRepository.release(attendanceOutId);
    }

    // ── PHASE 3: post now, clear flags only for THIS id ────────────────────
    await _postIfOnline(prefs, forId: attendanceOutId);
    await fetchAllAttendanceOut();
    if (!await _repo.isPending(attendanceOutId)) {
      await prefs.setBool(_keyHasFastData, false);
      await prefs.remove(_keyFastData);
      await prefs.remove(_keyFastClockOutTime);
      await prefs.remove(_keyFastClockOutDist);
      await prefs.remove(_keyFastClockOutReason);
      if (prefs.getString(_keyAttendanceId) == attendanceOutId) {
        await prefs.remove(_keyAttendanceId);
        await prefs.remove(_keyClockInAltId);
      }
      debugPrint('⚡ [OutVM] Phase 3: posted — fast flags cleared');
    } else {
      debugPrint('⏸️ [OutVM] Phase 3: still pending — flags KEPT, periodic sync will retry');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – DIRECT SAVE WITH DISTANCE
  // ─────────────────────────────────────────────────────────────────────────

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – LEGACY ALIAS
  // ─────────────────────────────────────────────────────────────────────────


  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – FETCH / ADD / DELETE
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> fetchAllAttendanceOut() async {
    allAttendanceOut.value = await _repo.getAll();
  }

  Future<void> addAttendanceOut(AttendanceOutModel model) async {
    await _repo.add(model);
    await fetchAllAttendanceOut();
  }


  Future<void> syncNow() async {
    if (!await _isOnline()) return;
    await _repo.syncUnposted();
    await fetchAllAttendanceOut();
    final prefs = await SharedPreferences.getInstance();
    await _clearBackupIfPosted(prefs);
  }

  Future<void> syncUnposted() async => syncNow();



  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – RESTORE METHODS
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> restoreFromBackupIfNeeded() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_keyHasBackup) ?? false)) return;

    final jsonStr = prefs.getString(_keyBackupData) ?? '{}';
    try {
      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      final timeStr = data['backup_clockOutTime'] as String?;
      final String backupId = (data['backup_attendanceId'] ?? '').toString();

      // If the row already exists in SQLite the backup is redundant: just let
      // sync handle it. Re-running clockOut() would REPLACE the row with a
      // fresh GPS fix / time and could reset a live shift.
      if (backupId.isNotEmpty && await _repo.idExists(backupId)) {
        debugPrint('ℹ️ [OutVM] Backup $backupId already in DB — syncing instead of re-creating');
        await _postIfOnline(prefs, forId: backupId);
        return;
      }

      debugPrint('🔄 [OutVM] Restoring backup...');
      debugPrint('   - ID: ${data['backup_attendanceId']} | Reason: ${data['backup_reason']}');
      debugPrint('   - Distance: ${data['backup_totalDistance']} km');

      if (timeStr != null) {
        final realTime = DateTime.parse(timeStr);
        final dist = (data['backup_totalDistance'] as num?)?.toDouble() ?? 0.0;
        final reason = data['backup_reason'] as String? ?? 'backup_restored';
        final empId = data['backup_empId'] as String? ?? '';
        final locationName = data['backup_location_name'] as String?;
        final address = data['backup_address'] as String?;
        final restoredClockOutImage = data['backup_clock_out_image'] as String?;

        debugPrint('✅ [OutVM] Restore with real time=$realTime');
        debugPrint('📸 [OutVM] Backup restore image: ${restoredClockOutImage != null ? "✅ (${restoredClockOutImage.length} chars)" : "❌ NULL"}');

        // Write the row straight from the blob. Re-running clockOut() fetched
        // TODAY's GPS/address and stamped it on a clock-out from another day.
        // v10.10 (H2): a backup without its clock-in id is not ours to invent one for
        if (backupId.isEmpty) {
          await _noClockInToClose(prefs, reason);
          return;
        }
        final String restoreId = backupId;
        await _repo.add(AttendanceOutModel(
          attendance_out_id: restoreId,
          emp_id: empId.isNotEmpty ? empId : _safeEmpIdFromPrefs(prefs),
          total_time: (data['backup_totalTime'] ?? '00:00:00').toString(),
          total_distance: dist.toStringAsFixed(3),
          lat_out: (data['backup_latOut'] ?? 0.0).toString(),
          lng_out: (data['backup_lngOut'] ?? 0.0).toString(),
          address: address ?? '',
          location_name: locationName ?? '',
          reason: reason,
          attendance_out_time: realTime,
          attendance_out_date: realTime,
          posted: 0,
          company_code: (data['backup_company_code'] ?? DBHelper.getCompanyCode())?.toString(),
          clock_out_image: restoredClockOutImage,
        ));
        await _postIfOnline(prefs, forId: restoreId);
        await _clearInStateIfOwner(prefs, restoreId);
        debugPrint('✅ [OutVM] Backup restored into SQLite');
      }
    } catch (e) {
      debugPrint('❌ [OutVM] restoreFromBackupIfNeeded error: $e');
    }
  }

  Future<void> restoreFastDataOnStartup() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_keyHasFastData) ?? false)) return;

    if (prefs.getBool(_keyCriticalEvent) ?? false) {
      debugPrint('⏭️ [OutVM] Critical event pending — skipping fast restore');
      return;
    }

    debugPrint('🔄 [OutVM] Restoring fast clock-out data...');
    try {
      // Fast path already writes its row in Phase 1. If it is there, only sync.
      String blobIdEarly = '';
      try {
        final b = jsonDecode(prefs.getString(_keyFastData) ?? '{}');
        if (b is Map) blobIdEarly = (b['fast_attendanceId'] ?? '').toString();
      } catch (_) {}
      if (blobIdEarly.isNotEmpty && await _repo.idExists(blobIdEarly)) {
        debugPrint('ℹ️ [OutVM] Fast row $blobIdEarly already in DB — syncing');
        await _postIfOnline(prefs, forId: blobIdEarly);
        if (!await _repo.isPending(blobIdEarly)) {
          await prefs.setBool(_keyHasFastData, false);
          await prefs.remove(_keyFastData);
          await prefs.remove(_keyFastClockOutTime);
          await prefs.remove(_keyFastClockOutDist);
          await prefs.remove(_keyFastClockOutReason);
        }
        return;
      }

      String? timeStr = prefs.getString(_keyFastClockOutTime);
      String? locationName;
      String? address;

      if (timeStr == null) {
        final blob = prefs.getString(_keyFastData) ?? '{}';
        final Map<String, dynamic> data = jsonDecode(blob);
        timeStr = data['fast_clockOutTime'] as String?;
        locationName = data['fast_location_name'] as String?;
        address = data['fast_address'] as String?;
      }

      if (timeStr == null || timeStr.isEmpty) {
        debugPrint('⚠️ [OutVM] No valid fast timestamp — skipping restore');
        return;
      }

      // ✅ FIX #4: getDouble() Kotlin ki raw-String value par throw karta tha
      // aur poora restore abort ho jata tha. Ab type-safe reader:
      double dist = _safeReadDouble(prefs, _keyFastClockOutDist);
      if (dist == 0.0) {
        try {
          final blob = prefs.getString(_keyFastData) ?? '{}';
          dist = ((jsonDecode(blob) as Map<String, dynamic>)['fast_totalDistance'] as num?)?.toDouble() ?? 0.0;
        } catch (_) {}
      }
      // Phase 0 (17 Oct audit B1): the native service writes 0.0 — the session's on-phone estimate
      // is the honest figure (an automatic clock-out sent 0.000 km)
      if (dist == 0.0) {
        try { dist = await LocationBulkTracker.sessionDistanceKm(); } catch (_) {}
      }

      final String reason = _getStringFromPrefs(prefs, _keyFastClockOutReason).isNotEmpty
          ? _getStringFromPrefs(prefs, _keyFastClockOutReason)
          : 'background_auto';
      final DateTime realTime = DateTime.parse(timeStr);

      String empId = '';
      String? restoredClockOutImage;
      String blobAttendanceId = '';
      try {
        final blob = jsonDecode(prefs.getString(_keyFastData) ?? '{}') as Map<String, dynamic>;
        // ✅ FIX #4: Kotlin JSON mein key 'fast_userId' thi jabke Flutter
        // 'fast_empId' parhta tha → empId hamesha '' aata tha. Dono keys
        // support karo (Kotlin side bhi ab dono likhta hai):
        empId = (blob['fast_empId'] as String?) ??
            (blob['fast_userId'] as String?) ?? '';
        restoredClockOutImage = blob['fast_clock_out_image'] as String?;
        blobAttendanceId = (blob['fast_attendanceId'] as String?) ?? '';
      } catch (_) {}

      // ✅ FIX #3 (restore path): agar blob se empId nahi mila to prefs se
      // type-safe read karo — pehle yahan bhi '' chala jata tha.
      if (empId.isEmpty) {
        empId = _safeEmpIdFromPrefs(prefs);
      }

      // ✅ FIX #4: Kotlin ab fast_attendanceId bhi likhta hai. Agar prefs mein
      // attendance ID keys kisi wajah se missing hain (partial wipe waghaira)
      // to blob ki ID prefs mein seed kar do taake clockOut() UNKWN_ fallback
      // ki bajaye SAHI clock-in ID use kare. Yeh sirf tab hota hai jab prefs
      // mein koi ID maujood NA ho — existing behaviour override nahi hota.
      // The blob's id is authoritative: prefs may already hold a NEWER
      // clock-in's id (they are overwritten on every clock-in). Passing it
      // explicitly prevents writing yesterday's clock-out under today's id.

      debugPrint('✅ [OutVM] Fast restore: time=$realTime, dist=$dist km');
      debugPrint('📸 [OutVM] Fast restore image: ${restoredClockOutImage != null ? "✅ (${restoredClockOutImage.length} chars)" : "❌ NULL (auto clockout)"}');

      // Write the row straight from the blob (no fresh GPS/geocode — that
      // stamped today's location on a clock-out from another day).
      Map<String, dynamic> fb = const {};
      try { fb = jsonDecode(prefs.getString(_keyFastData) ?? '{}') as Map<String, dynamic>; } catch (_) {}
      final String restoreId = blobAttendanceId.isNotEmpty
          ? blobAttendanceId
          : (prefs.getString(_keyAttendanceId) ??
          prefs.getString(_keyCurrentId) ??
          prefs.getString(_keyClockInAltId) ??
          '');
      Future<void> dropFastBlob() async {
        await prefs.setBool(_keyHasFastData, false);
        await prefs.remove(_keyFastData);
        await prefs.remove(_keyFastClockOutTime);
        await prefs.remove(_keyFastClockOutDist);
        await prefs.remove(_keyFastClockOutReason);
      }
      // v10.10 (H2): never an invented id; (H1) a native clock-out of a clock-in the app already
      // closed is the same clock-out — re-writing the row reset it to unsent and sent it twice
      if (restoreId.isEmpty) {
        await _noClockInToClose(prefs, reason);
        await dropFastBlob();
        return;
      }
      if (await _alreadyClockedOut(restoreId)) {
        debugPrint('🛡️ [OutVM] fast restore: $restoreId already clocked out — native copy dropped');
        await _postIfOnline(prefs, forId: restoreId);
        await _clearInStateIfOwner(prefs, restoreId);
        await dropFastBlob();
        return;
      }
      await _repo.add(AttendanceOutModel(
        attendance_out_id: restoreId,
        emp_id: empId,
        total_time: (fb['fast_totalTime'] ?? '00:00:00').toString(),
        total_distance: dist.toStringAsFixed(3),
        lat_out: (fb['fast_latOut'] ?? _locVM.globalLatitude1.value).toString(),
        lng_out: (fb['fast_lngOut'] ?? _locVM.globalLongitude1.value).toString(),
        address: address ?? (fb['fast_address'] ?? '').toString(),
        location_name: locationName ?? (fb['fast_location_name'] ?? '').toString(),
        reason: reason,
        attendance_out_time: realTime,
        attendance_out_date: realTime,
        posted: 0,
        company_code: (fb['fast_company_code'] ?? DBHelper.getCompanyCode())?.toString(),
        clock_out_image: restoredClockOutImage,
        battery_used: (fb['fast_battery_used'] as num?)?.toInt(),
        attendance_mode: prefs.getString('attendance_out_mode') ?? 'offline',
      ));
      await _postIfOnline(prefs, forId: restoreId);
      await _clearInStateIfOwner(prefs, restoreId);

      // Row is now durable in SQLite; the fast blob has done its job whether
      // or not the POST succeeded (periodic sync owns retries from here).
      await prefs.setBool(_keyHasFastData, false);
      await prefs.remove(_keyFastData);
      await prefs.remove(_keyFastClockOutTime);
      await prefs.remove(_keyFastClockOutDist);
      await prefs.remove(_keyFastClockOutReason);

      debugPrint('✅ [OutVM] Fast restore complete');
    } catch (e) {
      debugPrint('❌ [OutVM] restoreFastDataOnStartup error: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC – DEBUG
  // ─────────────────────────────────────────────────────────────────────────



  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – PERIODIC SYNC (every 5 minutes)
  // ─────────────────────────────────────────────────────────────────────────

  void _startPeriodicSyncTimer() {
    // v10.10 (audit week 3): one shared scheduler instead of a timer per owner
    WfSyncScheduler.register('attendance-out', WfSyncOrder.clockOut, () async {
      try {
        final unposted = await _repo.getUnposted();
        if (unposted.isEmpty) return;
        if (!await _isOnline()) return;
        debugPrint('🔄 [OutVM] Periodic sync — ${unposted.length} pending OUT record(s)');
        await _repo.syncUnposted();
        await fetchAllAttendanceOut();
        unawaited(AttendanceSyncService.instance.verify()); // auto sync → auto verify
        final prefs = await SharedPreferences.getInstance();
        await _clearBackupIfPosted(prefs);
      } catch (e) {
        debugPrint('❌ [OutVM] Periodic sync error: $e');
      }
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE – HELPERS
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _syncUnposted() async {
    if (await _isOnline()) {
      await _repo.syncUnposted();
      await fetchAllAttendanceOut();
    }
  }

  /// Posts pending rows. Backup keys are cleared only when [forId] (or, if
  /// omitted, the id stored in the backup blob) is no longer pending — never
  /// on "no unposted rows at all", which let one stuck row from another day
  /// keep the restore loop alive forever.
  Future<void> _postIfOnline(SharedPreferences prefs, {String? forId}) async {
    if (!await _isOnline()) {
      debugPrint('🌐 [OutVM] Offline — will sync later');
      return;
    }
    await _repo.syncUnposted();
    await fetchAllAttendanceOut();
    await _clearBackupIfPosted(prefs, forId: forId);
    unawaited(AttendanceSyncService.instance.verify()); // auto sync → auto verify
  }

  Future<void> _clearBackupIfPosted(SharedPreferences prefs, {String? forId}) async {
    try {
      String id = forId ?? '';
      if (id.isEmpty) {
        final blob = jsonDecode(prefs.getString(_keyBackupData) ?? '{}');
        if (blob is Map) id = (blob['backup_attendanceId'] ?? '').toString();
      }
      if (id.isEmpty) return;
      if (!await _repo.isPending(id)) {
        final backupId = _backupIdFromPrefs(prefs);
        if (backupId.isEmpty || backupId == id) {
          await _clearBackupKeys(prefs);
          debugPrint('✅ [OutVM] $id posted — backup cleared');
        }
      } else {
        debugPrint('⏸️ [OutVM] $id still pending — backup KEPT');
      }
    } catch (e) {
      debugPrint('⚠️ [OutVM] backup check failed — backup KEPT: $e');
    }
  }

  String _backupIdFromPrefs(SharedPreferences prefs) {
    try {
      final blob = jsonDecode(prefs.getString(_keyBackupData) ?? '{}');
      if (blob is Map) return (blob['backup_attendanceId'] ?? '').toString();
    } catch (_) {}
    return '';
  }

  /// 'online' | 'offline' at the moment of clock-out; persisted so a
  /// restore after restart posts the mode as it was recorded.
  Future<String> _modeNow(SharedPreferences prefs) async {
    final mode = await _isOnline() ? 'online' : 'offline';
    await prefs.setString('attendance_out_mode', mode);
    return mode;
  }

  Future<bool> _isOnline() async {
    try {
      final results = await WfNet.check();
      return results.isNotEmpty && results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true; // fail-open: let the POST try; failure keeps posted=0
    }
  }

  Future<double> _resolveDistance({
    required double? provided,
    required SharedPreferences prefs,
    required DateTime shiftStart,
  }) async {
    if (provided != null && provided > 0) {
      debugPrint('📍 [OutVM] Using provided distance: ${provided.toStringAsFixed(3)} km');
      return provided;
    }

    // ✅ FIX #4 (defensive): type-safe reads — poisoned String-typed keys par
    // getDouble() throw kar ke poora clockOut() fail kar deta tha.
    final saved = _safeReadDouble(prefs, _keyClockOutDistance);
    if (saved > 0) {
      debugPrint('📍 [OutVM] Using saved distance: ${saved.toStringAsFixed(3)} km');
      return saved;
    }

    final backup = _safeReadDouble(prefs, _keyBackupDistance);
    if (backup > 0) {
      debugPrint('📍 [OutVM] Using backup distance: ${backup.toStringAsFixed(3)} km');
      return backup;
    }

    try {
      final calc = await _locVM.calculateShiftDistance(shiftStart);
      debugPrint('📍 [OutVM] Calculated distance: ${calc.toStringAsFixed(3)} km');
      return calc;
    } catch (_) {
      return 0.0;
    }
  }

  Future<void> _saveBackup({
    required String attendanceOutId,
    required String empId,
    required DateTime clockOutTime,
    required String totalTime,
    required double totalDistance,
    required String address,
    required String reason,
    String? locationName,
    String? clockOutImage,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final finalLocationName = locationName ?? await _getLocationName();
    final data = {
      'backup_attendanceId': attendanceOutId,
      'backup_empId': empId,
      'backup_clockOutTime': clockOutTime.toIso8601String(),
      'backup_totalTime': totalTime,
      'backup_totalDistance': totalDistance,
      'backup_latOut': _locVM.globalLatitude1.value,
      'backup_lngOut': _locVM.globalLongitude1.value,
      'backup_address': address,
      'backup_location_name': finalLocationName,
      'backup_reason': reason,
      'backup_savedAt': DateTime.now().toIso8601String(),
      'backup_company_code': DBHelper.getCompanyCode(),
      if (clockOutImage != null) 'backup_clock_out_image': clockOutImage,
    };
    await prefs.setString(_keyBackupData, jsonEncode(data));
    await prefs.setBool(_keyHasBackup, true);
    await prefs.setDouble(_keyBackupDistance, totalDistance);
    debugPrint('📱 [OutVM] Backup saved: ${totalDistance.toStringAsFixed(3)} km, location: $finalLocationName, reason: $reason');
    debugPrint('📸 [OutVM] Backup image: ${clockOutImage != null ? "✅ (${clockOutImage.length} chars)" : "❌ NULL (auto/no-selfie)"}');
  }

  Future<void> _clearBackupKeys(SharedPreferences prefs) async {
    await prefs.setBool(_keyHasBackup, false);
    await prefs.remove(_keyBackupData);
    await prefs.remove(_keyBackupDistance);
    await prefs.remove(_keyClockOutDistance);
  }

  String _formatDuration(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}';
  }

  String _getStringFromPrefs(SharedPreferences prefs, String key) {
    // ✅ FIX #3: prefs.getString() int-typed key (emp_id = setInt) par throw
    // karta tha aur catch '' return karta tha — 11:58 PM auto clock-out
    // emp_id = '' ke saath post hota tha (server par orphan/reject).
    // prefs.get() har type ko safely toString() kar deta hai.
    try {
      final dynamic raw = prefs.get(key);
      if (raw == null) return '';
      return raw.toString();
    } catch (_) {
      return '';
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ✅ FIX #3 — PRIVATE: TYPE-SAFE emp_id READER
  // login_view_model emp_id ko setInt() se save karta hai; getString() us par
  // TypeError deta hai. prefs.get() int/String dono handle karta hai.
  // ─────────────────────────────────────────────────────────────────────────
  String _safeEmpIdFromPrefs(SharedPreferences prefs) {
    try {
      final dynamic raw = prefs.get('emp_id');
      if (raw == null) return '';
      return raw.toString();
    } catch (_) {
      return '';
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ✅ FIX #4 — PRIVATE: TYPE-SAFE DOUBLE READER
  // Kotlin (LocationMonitorService.handleCriticalEvent) 'fastClockOutDistance'
  // ko raw String likhta tha; Flutter prefs.getDouble() us par cast-error
  // throw karta tha aur poora restoreFastDataOnStartup() abort ho jata tha —
  // native auto-clockouts kabhi post nahi hote the. Yeh reader har shape
  // (double / int / raw String / Flutter double-prefix String) handle karta
  // hai, is liye purane "poisoned" devices bhi bina reinstall ke recover
  // ho jate hain.
  // ─────────────────────────────────────────────────────────────────────────
  double _safeReadDouble(SharedPreferences prefs, String key) {
    const String flutterDoublePrefix = 'VGhpc0lzVGhlUHJlZml4Rm9yQURvdWJsZS4h';
    try {
      final dynamic raw = prefs.get(key);
      if (raw == null) return 0.0;
      if (raw is double) return raw;
      if (raw is int) return raw.toDouble();
      if (raw is String) {
        final String s = raw.startsWith(flutterDoublePrefix)
            ? raw.substring(flutterDoublePrefix.length)
            : raw;
        return double.tryParse(s.trim()) ?? 0.0;
      }
    } catch (e) {
      debugPrint('⚠️ [OutVM] _safeReadDouble($key) error: $e');
    }
    return 0.0;
  }
}
