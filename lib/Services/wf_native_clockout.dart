// ═══════════════════════════════════════════════════════════════════════════
// wf_native_clockout.dart — v10.10 (phone test, Work-Force): send an AUTOMATIC clock-out made by
// the native service (shift end, location off, permission revoked, auto time off, overtime end)
// from the shift foreground service, without waiting for the employee to open the app.
//
// Before, the native service only wrote the clock-out into prefs and the app sent it the next
// time it was opened — the server (which never closes a session by itself) kept the employee
// "clocked in" meanwhile.
//
//   • One clock-out row per clock-in id (the same row the app would make; when the app opens,
//     its own restore finds the row and does not make a second one — audit H1).
//   • A break running at that moment ends 1 ms before the clock-out and is sent first.
//   • The UI still shows the "automatically clocked out" notice at the next open.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Models/attendanceOut_model.dart';
import '../Repositories/attendance_out_repository.dart';
import 'wf_api.dart';
import 'wf_breaks.dart';
import 'wf_outbox.dart' show WfNet;
import 'package:connectivity_plus/connectivity_plus.dart' show ConnectivityResult;
import 'wf_queue_lock.dart';
import 'wf_worked_today.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart' show LocationBulkTracker;

class WfNativeClockOut {
  WfNativeClockOut._();

  static bool _busy = false;

  /// Build 99 (iPhone test 23 Nov, owner's 5 Nov rule): the iOS tracker (WfShiftTracker.swift) clocks out
  /// at once when location access is removed or Location Services go off. It writes the same pending
  /// clock-out as Android's native service and calls 'autoClockOut' here — the row is made and sent now,
  /// not at the next open. Registered once by the screen's engine at start (iPhone only).
  static void listenIos() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    const MethodChannel('com.metaxperts.gps_workforce/service').setMethodCallHandler((call) async {
      if (call.method != 'autoClockOut') return null;
      debugPrint('🤖 [NativeClockOut] iOS tracker clocked out (location access) — sending now');
      final done = await flushInBackground();
      // the card picks up the clock-out and its notice from the same keys (as after an Android one)
      unawaited(LocationBulkTracker.instance.stopAndFlush().catchError((_) {}));   // as at a clock-out
      return done;
    });
  }

  /// v10.12 (Pixel shift-end): true when nothing of a native clock-out is left to send.
  static Future<bool> flushInBackground() async {
    if (_busy) return false;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!(prefs.getBool('has_critical_event_pending') ?? false)) return true;

      Map<String, dynamic> fd = const {};
      try { fd = Map<String, dynamic>.from(jsonDecode(prefs.getString('fastClockOutData') ?? '{}') as Map); } catch (_) {}
      final id = '${fd['fast_attendanceId'] ?? ''}'.trim();
      // Build 92 (prod 12 Nov, INDUG1 EMP-0004): a clock-out that names no clock-in is never
      // guessed onto the current session — HR gets it to review, and it is cleared
      if (id.isEmpty) {
        await reportUnmatched(prefs, fd);
        return true;
      }

      final at = WfApi.atUtcOf({'at_utc': prefs.getString('event_at_utc')}) ??
          DateTime.tryParse(prefs.getString('critical_event_timestamp') ?? '') ??
          DateTime.now();
      final reason = prefs.getString('critical_event_reason') ?? '${fd['fast_reason'] ?? 'System Clockout'}';

      final repo = AttendanceOutRepository();
      final existing = await repo.getById(id);
      if (existing != null && existing.posted == 1) {
        await endedClockInCleared(prefs, id);
        return true;   // already on the server — nothing to do
      }
      // device audit (20 Oct, 17:00): the screen and the shift service both ran this — the break
      // end and the clock-out row are made once, by whichever isolate takes the lease first; the
      // other one finds the row under the lease and only helps send it
      if (existing == null) {
        await WfQueueLock.withLease<void>('native-out|$id', () async {
          if (await repo.getById(id) == null) {
            await _make(repo, prefs, fd, id, at, reason, older: isOlder(id, currentIdOf(prefs)));
          }
        }, wait: const Duration(seconds: 20));
      }
      if (await repo.getById(id) != null) await endedClockInCleared(prefs, id);
      final r = await repo.syncUnposted();
      debugPrint('🤖 [NativeClockOut] sync: posted=${r.posted} pending=${r.pending}');
      return r.pending == 0;
    } catch (e) {
      debugPrint('⚠️ [NativeClockOut] $e — the app sends it when opened');
      return false;
    } finally {
      _busy = false;
    }
  }

  /// F2 (prod 4 Nov, MSFAB1 EMP-0007): once this phone holds the clock-out row for clock-in [id],
  /// the saved clock-in time goes too — left behind, the next app start restored "Clocked in" with
  /// a timer running from the morning. Only when the native service already marked the phone
  /// clocked out and [id] is still the current clock-in (a newer clock-in is never touched). The
  /// ids and the pending-event flags stay: the home card still applies the clock-out and its
  /// notice when opened, and finds this row (no second clock-out).
  @visibleForTesting
  static Future<bool> endedClockInCleared(SharedPreferences prefs, String id) async {
    try {
      final clocked = prefs.get('isClockedIn');
      final current = prefs.getString('currentAttendanceId') ?? prefs.getString('attendanceId') ?? '';
      if (clocked != false || current != id || prefs.getString('clockInTime') == null) return false;
      await prefs.remove('clockInTime');
      debugPrint('🤖 [NativeClockOut] $id: saved clock-in time cleared (clocked out in the background)');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The phone's current clock-in id (the same order as the native service).
  static String currentIdOf(SharedPreferences prefs) =>
      prefs.getString('currentAttendanceId') ?? prefs.getString('clockInAttendanceId') ?? prefs.getString('attendanceId') ?? '';

  /// Pure (build 92): the automatic clock-out of clock-in [eventId] belongs to an older session
  /// than the phone's current clock-in [currentId] (a new clock-in was made after it).
  @visibleForTesting
  static bool isOlder(String eventId, String currentId) =>
      eventId.isNotEmpty && currentId.isNotEmpty && eventId != currentId;

  /// Pure (build 92): what the Home card does with a pending automatic clock-out —
  /// 'current' = it ends the session the phone shows (as before);
  /// 'older'   = it closes an older session: sent with that session's id and time, the current
  ///             session and the card are never touched;
  /// 'unmatched' = it names no clock-in: reported for HR review, never applied to a session.
  static String leftoverAction(String eventId, String currentId) =>
      eventId.isEmpty ? 'unmatched' : isOlder(eventId, currentId) ? 'older' : 'current';

  static const String kUnmatchedType = 'AUTO_CLOCK_OUT_UNMATCHED';

  /// Build 92: an automatic clock-out without a clock-in id → one event for HR (kept until sent),
  /// then the pending flags are cleared. The session is never guessed.
  static Future<void> reportUnmatched(SharedPreferences prefs, Map<String, dynamic> fd) async {
    try {
      final at = WfApi.atUtcOf({'at_utc': prefs.getString('event_at_utc')}) ??
          DateTime.tryParse(prefs.getString('critical_event_timestamp') ?? '');
      await WfApi.eventPostQueued(kUnmatchedType, {
        'at_utc': (at ?? DateTime.now()).toUtc().toIso8601String(),
        'reason': prefs.getString('critical_event_reason') ?? '${fd['fast_reason'] ?? ''}',
        'clock_in_time': '${fd['fast_clockInTime'] ?? ''}',
        'note': 'Automatic clock-out without a session id: not applied; HR to review',
      });
    } catch (_) {}
    await clearPending(prefs);
  }

  /// Build 92: the pending automatic clock-out flags of the native service are cleared — only the
  /// event, never the current session's state.
  static Future<void> clearPending(SharedPreferences prefs) async {
    for (final k in const ['has_critical_event_pending', 'critical_event_timestamp', 'event_at_utc', 'critical_event_reason',
      'critical_event_distance', 'critical_event_latitude', 'critical_event_longitude', 'bg_clockout_payload',
      'fastClockOutData', 'hasFastClockOutData', 'clockOutPending', 'fastClockOutTime', 'fastClockOutReason']) {
      await prefs.remove(k);
    }
  }

  /// Pure: 'online' | 'offline' for an automatic clock-out made at [at] and saved at [now].
  @visibleForTesting
  static String modeFor({required bool online, required DateTime at, required DateTime now}) =>
      online && now.difference(at).inSeconds.abs() <= 120 ? 'online' : 'offline';

  static Future<bool> _onlineNow() async {
    try {
      final r = await WfNet.check().timeout(const Duration(seconds: 3));
      return r.isNotEmpty && r.any((x) => x != ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  static Future<void> _make(AttendanceOutRepository repo, SharedPreferences prefs,
      Map<String, dynamic> fd, String id, DateTime at, String reason, {bool older = false}) async {
    // Build 92: the break, distance and clock-in time of an OLDER session are not the current
    // session's — a running break / today's distance are never taken for it
    if (!older) {
      try {
        await WfBreaks.endForClockOut(at: at.subtract(const Duration(milliseconds: 1)));
        await WfBreaks.syncQueue().timeout(const Duration(seconds: 8));
      } catch (_) {}
    }

    String totalTime = '00:00:00';
    final inAt = DateTime.tryParse('${fd['fast_clockInTime'] ?? ''}') ??
        (older ? null : DateTime.tryParse(prefs.getString('clockInTime') ?? ''));
    if (inAt != null && at.isAfter(inAt)) {
      final d = at.difference(inAt);
      String two(int n) => n.toString().padLeft(2, '0');
      totalTime = '${two(d.inHours)}:${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}';
    }
    final lat = prefs.getDouble('critical_event_latitude');
    final lng = prefs.getDouble('critical_event_longitude');
    // Build 97 (prod 23 Nov: 42% of offline shift-end clock-outs reached the server without a
    // location): the last good fix is frozen with the record now. The native service copies the
    // tracker's last fix into fastClockOutData at the clock-out (fast_lastFix); without one, the
    // phone's last fix now. Before, it was looked up only when sending — by then often newer than
    // the clock-out, so the 30-min rule dropped it. Kept only when that same rule takes it for
    // this clock-out; the sender reads it first (WfApi.kOutFixPrefix). Kept before the row exists,
    // so whichever isolate sends the row has it.
    final frozen = frozenFixFor(fd['fast_lastFix'], prefs.getString(LocationBulkTracker.prefLastFix), at, inAt);
    if (frozen != null) await prefs.setString('${WfApi.kOutFixPrefix}$id', frozen);
    await repo.add(AttendanceOutModel(
      attendance_out_id: id,
      emp_id: '${prefs.get('emp_id') ?? fd['fast_empId'] ?? ''}',
      total_time: totalTime,
      // Phase 0 (17 Oct audit B1): the session's on-phone distance estimate — an automatic
      // clock-out (shift end, location off, permission removed, auto time off) sent 0.000 km,
      // shown as "0 km travelled (phone)" in the HR day log
      total_distance: older ? '0.000' : (await LocationBulkTracker.sessionDistanceKm()).toStringAsFixed(3),
      lat_out: (lat ?? 0.0).toString(),   // 0,0 = no position → sent as location null
      lng_out: (lng ?? 0.0).toString(),
      address: '',
      location_name: older ? '' : prefs.getString('selected_location_name') ?? '',
      reason: reason,
      attendance_out_time: at.toLocal(),
      attendance_out_date: at.toLocal(),
      posted: 0,
      company_code: prefs.getString('companyCode') ?? prefs.getString('company_code'),
      // Prod check 11 Nov (INDUG1/MSFAB1): every automatic clock-out arrived offline=true even when
      // it reached the server at once — online only when the phone is online now and the clock-out
      // is at most 2 min old (the sender makes anything later offline anyway)
      attendance_mode: modeFor(online: await _onlineNow(), at: at, now: DateTime.now()),
      at_utc: at.toUtc().toIso8601String(),
    ));
    debugPrint('🤖 [NativeClockOut] $id saved from the background ($reason at $at)');
    // Build 97 (A16 23 Nov, offline, app swiped away): the phone's "Total today" ledger held this
    // session only up to its last save by the open app (2:25:50 for a 2:30 shift-end clock-out), so
    // the total dropped 4 min when the next session began. Counted here to the clock-out — with the
    // same clock-in value the card uses as the key (never converted).
    if (!older && inAt != null && at.isAfter(inAt)) {
      try { await WfWorkedToday.record(prefs, inAt, at); } catch (_) {}
    }
  }

  /// Pure (build 97): the last good fix (raw {lat, lng, acc, mock, atMs} JSON) to keep with the
  /// automatic clock-out at [at] of the session clocked in at [clockIn]: the one the native service
  /// froze at the clock-out ([native], a map or JSON text) when the 30-min rule takes it, else the
  /// phone's last fix now ([current]) under the same rule; null when neither fits.
  @visibleForTesting
  static String? frozenFixFor(Object? native, String? current, DateTime at, DateTime? clockIn) {
    String? raw(Object? v) {
      if (v is Map) return jsonEncode(v);
      if (v is String && v.trim().isNotEmpty) return v;
      return null;
    }
    for (final r in [raw(native), current]) {
      if (r != null && WfApi.lastKnownForOut(r, at, clockIn) != null) return r;
    }
    return null;
  }

  /// v10.10: the native service reported LOCATION_OFF and (after its automatic clock-out) is no
  /// longer running to see location come back — send LOCATION_ON once it is on again, so the
  /// server can close the alert.
  static Future<void> sendLocationOnIfBack() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!(prefs.getBool('wf_loc_off_open') ?? false)) return;
      if (!await Geolocator.isLocationServiceEnabled()) return;
      final now = DateTime.now();
      final r = await WfApi.sendEvents([{
        'type': 'LOCATION_ON', 'at': now, 'seed': 'location-on|${now.millisecondsSinceEpoch ~/ 60000}', 'data': <String, dynamic>{},
      }]);
      if (r.statusCode == 200) await prefs.setBool('wf_loc_off_open', false);
    } catch (_) {}
  }
}
