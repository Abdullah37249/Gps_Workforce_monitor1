
///gps interval
///23-06-2026
import '../Services/wf_engine.dart';
import '../Services/wf_engine_fixes.dart';
import '../Services/gps_jump.dart';
import '../Services/live_distance.dart';   // v10.12 (P2 distance)
import '../Services/wf_background_sync.dart';
import '../Services/wf_api.dart';
import '../Services/wf_device_events.dart';
import 'dart:convert';
import 'dart:async';

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../Services/wf_ios_points.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../Services/wf_net_monitor.dart' show WfNetMonitor;
import '../Services/wf_net_state.dart' show NetKind;
import '../Services/wf_location_settings.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../Database/db_helper.dart';
import '../Services/wf_outbox.dart';
import '../Services/wf_network.dart';
import '../Services/wf_pacing.dart';
import '../Services/wf_live.dart';
import '../Services/wf_status.dart';
import '../Services/wf_server.dart';
import '../Services/wf_consent.dart';
import '../Services/wf_point_rules.dart';
import '../Services/wf_refused.dart';
import '../Services/wf_shift_trail.dart';
import '../Services/wf_sync.dart';
import '../Services/gps_skip_ledger.dart';

/// Standalone bulk location tracker — v10.2 (D-100, MOBILE_API.md §21).
///
///   • Frequency from /config.tracking (WfConfig.applyToLegacyPrefs): a point every
///     `intervalSeconds` (default 30, never below 10) while moving or turning
///     (`minDistanceM`, `turnDegrees`); standing still, one heartbeat point every
///     `heartbeatSeconds` (default 60).
///   • EVERY point is written to SQLite first (DBHelper.insertPoint) with its own `seq`:
///     base + the table's AUTOINCREMENT id — atomic, per install, never reused; the base
///     survives the sign-out wipe (pref `wf_point_seq_last`, a keepKey), so numbers continue
///     after a new sign-in on the same phone. `at` = the GPS fix's own time, never changed.
///   • Sent right after saving when online, oldest `seq` first, batches ≤ 500; a batch is
///     deleted from the phone ONLY after a 200. Any other answer / no internet: kept, retried
///     with back-off (network.backoff, jitter; v10.3), immediately when connectivity returns, at app start and
///     from the shift foreground service. No point is ever dropped for being old.
///   • Two isolates can tick (the app, and the shift foreground service when the app was
///     closed): a lease in SharedPreferences lets only one of them record at a time.
/// Pure (F82): the background service leaves the tick to the app only while the app holds a
/// live lease AND its last point is recent (within the larger of interval / heartbeat + 20 s).
/// 21 Oct (owner, EMP-0006 drive): while MOVING the window is the interval + 20 s only — the
/// heartbeat (60 s) is for standing still; with it a stalled app loop left 60–80 s between
/// driving points before the service took over.
bool serviceYieldsToApp({String? leaseOwner, int? leaseUntil, int? lastPointMs, required int nowMs,
    required int intervalS, required int heartbeatS, bool lastMoving = false}) {
  if (leaseOwner != 'app' || leaseUntil == null || leaseUntil <= nowMs) return false;
  if (lastPointMs == null) return true;   // nothing recorded yet: the app has just started
  final fresh = (lastMoving || intervalS > heartbeatS ? intervalS : heartbeatS) * 1000 + 20000;
  return nowMs - lastPointMs < fresh;
}

class LocationBulkTracker {
  LocationBulkTracker._();
  static final LocationBulkTracker instance = LocationBulkTracker._();

  // Server-driven (GET /config → tracking.*, written to prefs by WfConfig.applyToLegacyPrefs).
  static const String _prefMaxAccuracyKey = 'wf_max_accuracy_m';
  static const String _prefIntervalKey    = 'gps_post_interval_seconds';
  static const String _prefMinDistanceKey = 'wf_tracking_min_distance_m';
  static const String _prefTurnKey        = 'wf_tracking_turn_degrees';
  static const String _prefHeartbeatKey   = 'wf_tracking_heartbeat_seconds';
  static const String _prefLastPoint      = 'wf_tracking_last_point';   // {lat, lng, bearing, at} of the last saved point
  static const String _prefHeldJump       = 'wf_tracking_held_jump2';    // 23 Oct: the held coarse jump {ms, lat, lng, acc}
  static const String _prefGhosts         = 'wf_tracking_ghosts';        // 23 Oct: last 20 coordinates found to be ghosts
  static const String _prefLease          = 'wf_tracking_lease';        // {owner, until}
  // v10.5 (audit 12): the ONE tracker also serves the rest of the app
  static const String prefLastFix         = 'wf_last_fix';              // {lat, lng, acc, mock, atMs} of the last good fix
  static const String _prefDistance       = 'wf_session_distance';      // {clockIn, m, lat, lng} metres of this session
  static const double _defaultMaxAccuracyMeters = 100.0;
  static const int    _defaultIntervalSeconds   = 30;
  static const int    _minIntervalSeconds       = 10;   // D-100: never below 10 s
  static const int    _defaultHeartbeatSeconds  = 60;
  static const double _defaultMinDistanceM      = 10;
  static const double _defaultTurnDegrees       = 30;

  final DBHelper _dbHelper = DBHelper();

  /// 'app' for the main isolate, 'service' inside the shift foreground service.
  String _owner = 'app';
  bool   _isRunning      = false;
  bool   _tickInProgress = false;
  bool   _wasClockedIn   = false;
  bool   _syncInProgress = false;
  int    _loopGeneration = 0;
  int    _failures       = 0;
  DateTime? _lastUpload;
  Timer? _retry;
  StreamSubscription<List<ConnectivityResult>>? _net;

  // ─────────────────────────────────────────────────────────────────────────
  // PUBLIC API
  // ─────────────────────────────────────────────────────────────────────────

  Future<int> _currentIntervalSeconds() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getInt(_prefIntervalKey);
    if (raw == null) return _defaultIntervalSeconds;
    return raw < _minIntervalSeconds ? _minIntervalSeconds : raw;
  }

  /// Sends waiting points when connectivity returns (any isolate; idempotent).
  void ensureSender() {
    _net ??= Connectivity().onConnectivityChanged.listen((r) {
      if (r.any((x) => x != ConnectivityResult.none)) {
        _failures = 0;
        _retry?.cancel();
        unawaited(_syncFromDb(reason: 'connectivity-back'));   // at once when back online (§22.1)
      }
    });
  }

  Future<void> start() async {
    ensureSender();
    if (_isRunning) {
      debugPrint('ℹ️ [BULK] Tracker already running');
      return;
    }
    _owner = 'app';
    _isRunning = true;
    WfLive.instance.start(owner: 'app');   // v10.3: live feed while clocked in (§22.2)
    final int myGeneration = ++_loopGeneration;
    debugPrint('✅ [BULK] Tracker started | interval=${await _currentIntervalSeconds()}s');
    // iOS: the native tracker keeps the app alive in the background (also after a relaunch)
    if (Platform.isIOS) {
      final prefs = await SharedPreferences.getInstance();
      if (_readClockInState(prefs)) {
        unawaited(_iosNative('startService', {'distanceFilter': prefs.getDouble(_prefMinDistanceKey) ?? _defaultMinDistanceM}));
      }
    }
    // Points left from an earlier session (offline, killed, reboot) go first.
    unawaited(_syncFromDb(reason: 'tracker-start'));
    _runLoop(myGeneration);
  }

  void _runLoop(int generation) {
    Future<void> cycle() async {
      if (generation != _loopGeneration || !_isRunning) return;
      var next = const Duration(seconds: 60);
      final started = DateTime.now().millisecondsSinceEpoch;
      try {
        await _tick();
        if (generation != _loopGeneration || !_isRunning) return;
        // 21 Oct (owner): a steady interval from the START of the tick — the GPS wait (up to
        // 12 s) used to be added on top of every interval
        next = nextTickDelay(intervalS: await _currentIntervalSeconds(),
            tickTookMs: DateTime.now().millisecondsSinceEpoch - started);
      } catch (e) {
        // v10.10 (audit L3): an error here ended the self-rescheduling loop — tracking stopped
        // silently until the app restarted. Now the next cycle is always scheduled.
        debugPrint('⚠️ [BULK] cycle error: $e — next try in ${next.inSeconds}s');
      }
      Future.delayed(next, () => unawaited(cycle()));
    }
    unawaited(cycle());
  }

  /// Called every ~10 s by the shift foreground service (MyTaskHandler). Records a point only
  /// when the app's own loop is not running (closed / killed) and the interval has passed.
  Future<void> backgroundTick() async {
    _owner = 'service';
    ensureSender();
    await WfNetwork.load();
    WfLive.instance.start(owner: 'service');   // sends only while this isolate holds the lease
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final lease = _readLease(prefs);
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _readLast(prefs);
    final interval = await _currentIntervalSeconds();
    final heartbeat = WfNetwork.stationarySeconds ?? prefs.getInt(_prefHeartbeatKey) ?? _defaultHeartbeatSeconds;
    // Field test (F82): the app's lease (2.5 intervals) is honoured only while the app really
    // records. When Android froze / slept the app right after it took the lease, this service
    // waited the full 150 s — the 2.0–2.8 min "phone sent nothing" gaps on every phone.
    if (serviceYieldsToApp(leaseOwner: lease?.$1, leaseUntil: lease?.$2, lastPointMs: last?.atMs, nowMs: now,
        intervalS: interval, heartbeatS: heartbeat, lastMoving: last?.moving ?? false)) {
      return;   // the app is tracking
    }
    if (last != null && now - last.atMs < (interval - 2) * 1000) {
      unawaited(_syncFromDb(reason: 'service'));
      return;
    }
    await _tick();
  }

  /// v9.3: stop for a sign-out wipe — nothing is sent (the token is gone) or saved.
  Future<void> stopWithoutSending() async {
    _loopGeneration++;
    _isRunning = false;
    _retry?.cancel();
    var waitMs = 0;
    while (_tickInProgress && waitMs < 3000) {
      await Future.delayed(const Duration(milliseconds: 100));
      waitMs += 100;
    }
  }

  /// Clock-out: stop recording and send everything waiting (kept on the phone if that fails).
  Future<void> stopAndFlush() async {
    debugPrint('🛑 [BULK] Stop requested');
    _loopGeneration++;
    _isRunning = false;
    int waitMs = 0;
    while (_tickInProgress && waitMs < 5000) {
      await Future.delayed(const Duration(milliseconds: 100));
      waitMs += 100;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefLease);
    int syncWaitMs = 0;
    while (_syncInProgress && syncWaitMs < 10000) {
      await Future.delayed(const Duration(milliseconds: 100));
      syncWaitMs += 100;
    }
    await _syncFromDb(reason: 'stop-and-flush');
  }

  /// Sync waiting points. Called by the heartbeat, the outbox and when internet comes back.
  Future<int> syncPendingRecords() async {
    ensureSender();
    return await _syncFromDb(reason: 'manual-sync-trigger');
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE — TICK
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _tick() async {
    if (_tickInProgress) return;
    _tickInProgress = true;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final bool isClockedIn = _readClockInState(prefs);
      if (Platform.isIOS && WfIosPoints.shouldStopNative(clockedIn: isClockedIn || !_wasClockedIn,
          serverStopped: WfBackgroundSync.stopped(prefs.getString(WfBackgroundSync.kServerStop)))) {
        unawaited(_iosNative('stopService'));   // iOS: no location updates after the shift (battery)
      }
      if (!isClockedIn) {
        if (_wasClockedIn) unawaited(_syncFromDb(reason: 'clockout-detected-in-tick'));
        _wasClockedIn = false;
        return;
      }
      _wasClockedIn = true;
      // Phase 0 (17 Oct audit): the server ended recording (sign-out / wipe / closed session heard
      // by the shift service) — nothing new is recorded; what is saved is still sent
      if (WfBackgroundSync.stopped(prefs.getString(WfBackgroundSync.kServerStop))) return;
      // v10.5 (§7.3): no points during a break (attendance stays open; the heartbeat says onBreak)
      if (prefs.getBool('isOnBreak') ?? false) return;
      // v10.10 (D-86): nothing is recorded while the consent notice is not accepted
      if (!WfConsent.allowed(prefs)) return;
      if (Platform.isIOS) await _drainIosNative(prefs);
      final int interval = await _currentIntervalSeconds();
      // this isolate records; the other one leaves it alone until the lease runs out
      await prefs.setString(_prefLease, jsonEncode({'owner': _owner, 'until': DateTime.now().millisecondsSinceEpoch + interval * 2500}));

      final double maxAccuracy = prefs.getDouble(_prefMaxAccuracyKey) ?? _defaultMaxAccuracyMeters;
      Position position;
      var lastKnown = false;   // Work-Force (30 Oct, §8.2): the phone's cached position, not a new fix
      // Engine Stage 1: with the new engine the native Fused loop already has the fix — no second
      // GPS request. No fresh one (engine just starting, GPS lost) → the old request stands in.
      EngineFix? engineFix;
      await WfEngine.load();
      if (WfEngine.isNew) {
        final usedUpTo = _readLast(prefs)?.fixMs;
        engineFix = await WfEngineFixes.latest(Duration(seconds: interval + 15), usedUpToMs: usedUpTo);
        // gap backfill: the tracker was stopped (Android) while the native engine kept recording
        if (engineFix != null) await _backfillEngineGap(prefs, engineFix, interval, maxAccuracy);
      }
      try {
        position = engineFix?.position ?? await _getCurrentPosition();
      } catch (e) {
        // 21 Oct (owner, EMP-0006): after Wi-Fi went off every other request timed out (12 s) and
        // the tick was dropped in silence. A fresh fix the phone already has (the native service
        // keeps GPS running every 15 s) stands in, with its own time; otherwise a skip is logged.
        final fallback = e is LocationServiceDisabledException ? null : await _freshLastKnown(prefs, interval, maxAccuracy);
        if (fallback == null) {
          debugPrint('❌ [BULK] GPS error: $e — weak point');
          await _saveWeak(prefs, null, reason: e is LocationServiceDisabledException ? GpsSkip.locationOff : GpsSkip.noFix);
          return;
        }
        debugPrint('🛰️ [BULK] GPS request failed ($e) — using the phone\'s fix from ${fallback.timestamp.toIso8601String()}');
        position = fallback;
        lastKnown = true;
      }
      await _recordPosition(prefs, position, lastKnown: lastKnown, engineFix: engineFix);
    } catch (e) {
      debugPrint('❌ [BULK] Tick error: $e');
    } finally {
      _tickInProgress = false;
      unawaited(WfStatus.refresh());   // v10.3: "On duty · tracking every 30 s · N waiting"
    }
  }

  /// One fix → the points queue (same rules for the loop's own fix and, on iOS, the native
  /// tracker's drained fixes). [weak]: a bad fix saves a "weak" point (only for the loop's own;
  /// a drained fix only logs the skip). [engineFix]: the Android engine's fix (Stage 1).
  Future<void> _recordPosition(SharedPreferences prefs, Position position,
      {bool weak = true, bool lastKnown = false, EngineFix? engineFix}) async {
    if (position.latitude.abs() < 0.001 && position.longitude.abs() < 0.001) {   // no fix
      if (weak) {
        await _saveWeak(prefs, null, reason: GpsSkip.zeroFix);   // logs the skip too
      } else {
        unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.zeroFix));
      }
      return;
    }
    final double maxAccuracy = prefs.getDouble(_prefMaxAccuracyKey) ?? _defaultMaxAccuracyMeters;
    if (position.accuracy == 0.0 || position.accuracy > maxAccuracy) {
      debugPrint('⚠️ [BULK] weak GPS ${position.accuracy.toStringAsFixed(1)} m (limit $maxAccuracy m) — weak point');
      if (weak) {
        await _saveWeak(prefs, position.accuracy > 0 ? position.accuracy : null, reason: GpsSkip.weakAccuracy);
      } else {
        unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.weakAccuracy));
      }
      return;
    }
    // v10.5 (audit 12): the last good fix for the screens and the live feed (no second GPS stream)
    await prefs.setString(prefLastFix, jsonEncode({'lat': position.latitude, 'lng': position.longitude,
      'acc': position.accuracy, 'mock': position.isMocked, 'atMs': position.timestamp.millisecondsSinceEpoch}));
    // Run 1 S6: the distance bookkeeping can never cost the point
    // Engine Stage 1: inside the stationary anchor the phone is still — GPS drift adds no km
    // (the point itself is still stored exactly as recorded)
    if (!position.isMocked && engineFix?.still != true) {
      try {
        await _addDistance(prefs, position);
      } catch (e) {
        debugPrint('⚠️ [BULK] distance not updated: $e');
      }
    }

    // moving / turning → a point every interval; standing still → a heartbeat every heartbeatSeconds
    final last = _readLast(prefs);
    final at = position.timestamp.toUtc();
    final minDist = prefs.getDouble(_prefMinDistanceKey) ?? _defaultMinDistanceM;
    final turnDeg = prefs.getDouble(_prefTurnKey) ?? _defaultTurnDegrees;
    // v10.3 (§22.1): network.stationarySeconds wins over tracking.heartbeatSeconds
    final heartbeat = WfNetwork.stationarySeconds ?? prefs.getInt(_prefHeartbeatKey) ?? _defaultHeartbeatSeconds;
    String kind = position.isMocked ? 'mock' : 'move';
    if (last != null && !position.isMocked) {
      final moved = Geolocator.distanceBetween(last.lat, last.lng, position.latitude, position.longitude);
      // 22 Oct (trip test): a coarse jump away from a precise point waits for the next fix;
      // the next fix back at the last point drops it (ghost), anywhere else it is real movement
      // 23 Oct (prod data): a coarse jump is saved only when the next fix confirms it (agrees with
      // it, at a possible speed); a coordinate already found to be a ghost is refused at once
      final ghosts = prefs.getStringList(_prefGhosts) ?? const <String>[];
      final key = ghostKey(position.latitude, position.longitude);
      if (position.accuracy > 50 && ghosts.contains(key) && moved > position.accuracy) {
        unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.jumpRejected));
        return;
      }
      Map? held;
      try { held = jsonDecode(prefs.getString(_prefHeldJump) ?? 'null') as Map?; } catch (_) {}
      final fresh = held != null && DateTime.now().millisecondsSinceEpoch - (held['ms'] as num) < 120000;
      if (suspectJump(lastAccM: last.acc, fixAccM: position.accuracy, speed: position.speed, movedM: moved)) {
        final ok = fresh && confirmsHeld(
            heldToFixM: Geolocator.distanceBetween((held['lat'] as num).toDouble(), (held['lng'] as num).toDouble(),
                position.latitude, position.longitude),
            heldAccM: (held['acc'] as num).toDouble(), fixAccM: position.accuracy, movedM: moved,
            secondsSinceLast: (DateTime.now().millisecondsSinceEpoch - last.atMs) / 1000);
        if (!ok) {
          await prefs.setString(_prefHeldJump, jsonEncode({'ms': DateTime.now().millisecondsSinceEpoch,
            'lat': position.latitude, 'lng': position.longitude, 'acc': position.accuracy}));
          debugPrint('⏸️ [BULK] coarse ${position.accuracy.toStringAsFixed(0)} m jump of ${moved.toStringAsFixed(0)} m held');
          unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.jumpRejected));
          return;
        }
        await prefs.remove(_prefHeldJump);   // two coarse fixes agree: real movement
      } else if (held != null) {
        await prefs.remove(_prefHeldJump);
        if (fresh && backAtLast(movedM: moved, lastAccM: last.acc ?? 20, fixAccM: position.accuracy, minDistM: minDist)) {
          debugPrint('👻 [BULK] held jump was a ghost — the phone is still at its last point');
          final k = ghostKey((held['lat'] as num).toDouble(), (held['lng'] as num).toDouble());
          await prefs.setStringList(_prefGhosts, [...ghosts.where((g) => g != k), k].reversed.take(20).toList().reversed.toList());
        }
      }
      final turned = position.heading >= 0 && last.bearing != null && position.speed >= 1 && _angle(position.heading, last.bearing!) >= turnDeg;
      final moving = moved >= minDist || position.speed >= 1.0;
      if (!moving && !turned) {
        if (DateTime.now().millisecondsSinceEpoch - last.atMs < (heartbeat - 2) * 1000) {   // still: wait for the heartbeat
          unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.stationary));
          return;
        }
        kind = 'heartbeat';
      }
    }

    final Map<String, dynamic>? record = await _buildRecord(prefs, position);
    if (record == null) {
      unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.missingIdentity));
      return;
    }
    record['at_utc'] = at.toIso8601String();
    record['kind'] = kind;
    if (lastKnown) record['last_known'] = 1;
    // Engine Stage 1: the engine that recorded this fix, and the boot clock AT the fix
    if (engineFix != null) {
      record['engine'] = engineFix.engine ?? WfEngine.fused;
      record['engine_version'] = engineFix.engineVersion ?? WfEngine.fusedVersion;
      if (engineFix.bootId != null && engineFix.elapsedMs != null) {
        record['boot_id'] = engineFix.bootId;
        record['elapsed_ms'] = engineFix.elapsedMs;
      }
    }
    // v10.12 (P1 send): the fix's speed accuracy (m/s) when the phone reports one; stored only
    // if the column exists (DBHelper.insertPoint), sent only with reliabilityV1 on
    if (position.speedAccuracy > 0) record['speed_accuracy'] = position.speedAccuracy;

    // §21.2: saved on the phone BEFORE any sending
    final int seq;
    try {
      seq = await _dbHelper.insertPoint(record);
    } catch (e) {
      unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.saveFailed));
      rethrow;
    }
    if (seq == 0) {   // prod (30 Oct): the other recorder saved this same fix already
      debugPrint('⏭️ [BULK] fix ${record['at_utc']} already saved — not saved twice');
      return;
    }
    await prefs.setString(_prefLastPoint, jsonEncode({'lat': position.latitude, 'lng': position.longitude,
      'bearing': knownBearing(position.heading, position.headingAccuracy), 'atMs': DateTime.now().millisecondsSinceEpoch,
      'fixMs': position.timestamp.millisecondsSinceEpoch, 'moving': kind == 'move', 'acc': position.accuracy}));
    // 24 Oct (owner): the Live location screen's copy of this shift's path
    await WfShiftTrail.record(prefs, position.latitude, position.longitude, position.timestamp.millisecondsSinceEpoch);
    debugPrint('💾 [BULK] point seq=$seq $kind acc=${position.accuracy.toStringAsFixed(1)}m at=${record['at_utc']}');

    // …then sent with the next history upload (every network.historyUploadSeconds, v10.3 §22.1;
    // at once when the phone comes back online). A failed send keeps it and retries with back-off.
    if (historyUploadDue(now: DateTime.now(), lastUpload: _lastUpload, uploadSeconds: WfNetwork.historyUploadSeconds, holdUntil: WfNetwork.holdUntil)) {
      unawaited(_syncFromDb(reason: 'upload-interval'));
    }
  }

  // ── iOS only: the native shift tracker (WfShiftTracker.swift) ─────────────────────────────
  static const MethodChannel _iosService = MethodChannel('com.metaxperts.gps_workforce/service');

  Future<dynamic> _iosNative(String method, [Object? args]) async {
    try {
      return await _iosService.invokeMethod(method, args);
    } catch (_) {
      return null;
    }
  }

  /// The fixes iOS delivered while this loop slept (background / relaunch) → the same queue.
  Future<void> _drainIosNative(SharedPreferences prefs) async {
    final raw = await _iosNative('drainPoints');
    if (raw is! List || raw.isEmpty) return;
    final fixes = WfIosPoints.parseAll(raw.whereType<String>().toList(), afterMs: prefs.getInt('flutter.clockInTimeMs'));
    for (final f in fixes) {
      try {
        await _recordPosition(prefs, f, weak: false);
      } catch (e) {
        debugPrint('⚠️ [BULK] iOS native fix not saved: $e');
      }
    }
    if (fixes.isNotEmpty) debugPrint('📥 [BULK] iOS native fixes drained: ${fixes.length}');
  }

  /// Field test (F76): no usable fix (indoors, timeout, location off, accuracy over the limit) —
  /// a 'weak' point (no position; the upload sends kind "weak" with lat/lng null) at most once per
  /// heartbeat, so the server sees "phone alive, no GPS" instead of an unexplained gap.
  int? _lastWeakMs;   // when there is no real last point yet
  Future<void> _saveWeak(SharedPreferences prefs, double? accuracy, {required String reason}) async {
    // 21 Oct (owner): every tick without a point is logged with its reason (GPS_FIX_SKIPPED)
    unawaited(WfDeviceEvents.noteGpsSkip(reason, accuracyM: accuracy));
    try {
      final heartbeat = WfNetwork.stationarySeconds ?? prefs.getInt(_prefHeartbeatKey) ?? _defaultHeartbeatSeconds;
      final last = _readLast(prefs);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      // Work-Force: never when a usable fix came within the same heartbeat (only a real failure)
      try {
        final fixMs = ((jsonDecode(prefs.getString(prefLastFix) ?? '{}') as Map)['atMs'] as num?)?.toInt();
        if (fixMs != null && nowMs - fixMs < (heartbeat - 2) * 1000) {
          unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.weakSuppressed));
          return;
        }
      } catch (_) {}
      final since = last?.atMs ?? _lastWeakMs;
      if (since != null && nowMs - since < (heartbeat - 2) * 1000) {
        unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.weakSuppressed));
        return;
      }
      _lastWeakMs = nowMs;
      final now = DateTime.now();
      final p = Position(latitude: 0, longitude: 0, timestamp: now, accuracy: accuracy ?? 0, altitude: 0,
          altitudeAccuracy: 0, heading: -1, headingAccuracy: 0, speed: -1, speedAccuracy: 0);
      final record = await _buildRecord(prefs, p);
      if (record == null) return;
      record['at_utc'] = now.toUtc().toIso8601String();
      record['kind'] = 'weak';
      record['lat_in'] = null;
      record['lng_in'] = null;
      final seq = await _dbHelper.insertPoint(record);
      // the last REAL position stays (movement is measured from it); only its time moves on
      if (last != null) {
        await prefs.setString(_prefLastPoint, jsonEncode({'lat': last.lat, 'lng': last.lng, 'bearing': last.bearing, 'atMs': nowMs,
          if (last.fixMs != null) 'fixMs': last.fixMs, 'moving': false}));
      }
      debugPrint('💾 [BULK] point seq=$seq weak (no usable fix${accuracy == null ? '' : ', ±${accuracy.toStringAsFixed(0)} m'})');
    } catch (e) {
      debugPrint('⚠️ [BULK] weak point not saved: $e');
      unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.saveFailed));
    }
  }

  /// Session distance from this tracker's own fixes. v10.12 (P2 distance): the rules live in the
  /// pure, unit-tested addFix (lib/Services/live_distance.dart). This only adds up distance; it
  /// never changes which points are saved or sent.
  Future<void> _addDistance(SharedPreferences prefs, Position p) async {
    final ci = prefs.getString('clockInTime') ?? '';
    Map<String, dynamic> j = <String, dynamic>{};
    try { j = Map<String, dynamic>.from(jsonDecode(prefs.getString(_prefDistance) ?? '{}') as Map); } catch (_) {}
    final s = j['clockIn'] == ci ? LiveDistanceState.fromJson(j) : LiveDistanceState();
    // Phase 0 (audit B3): an unknown speed (0.0 with no speed accuracy) is unknown, never 0
    addFix(s, DistanceFix(lat: p.latitude, lng: p.longitude, accuracyM: p.accuracy,
        speedMps: knownSpeedMps(p.speed, p.speedAccuracy), atMs: p.timestamp.millisecondsSinceEpoch, mock: p.isMocked));
    await prefs.setString(_prefDistance, jsonEncode(<String, dynamic>{'clockIn': ci, ...s.toJson()}));
  }

  /// v10.12 (P2 distance): the open session's estimate with its reliability (null when none).
  static Future<LiveDistanceState?> sessionDistanceReport() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = Map<String, dynamic>.from(jsonDecode(prefs.getString(_prefDistance) ?? '{}') as Map);
      if (j['clockIn'] != (prefs.getString('clockInTime') ?? '')) return null;
      return LiveDistanceState.fromJson(j);
    } catch (_) {
      return null;
    }
  }

  /// Kilometres travelled in the open session (0 when none).
  static Future<double> sessionDistanceKm() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = jsonDecode(prefs.getString(_prefDistance) ?? '{}') as Map;
      if (j['clockIn'] != (prefs.getString('clockInTime') ?? '')) return 0;
      return ((j['m'] as num?) ?? 0) / 1000;
    } catch (_) {
      return 0;
    }
  }

  /// The tracker's last good fix when it is at most [maxAge] old (null otherwise).
  static Future<({double lat, double lng, double acc, bool mock, DateTime at})?> lastFix({Duration maxAge = const Duration(minutes: 2)}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = jsonDecode(prefs.getString(prefLastFix) ?? '') as Map;
      final at = DateTime.fromMillisecondsSinceEpoch((j['atMs'] as num).toInt());
      if (DateTime.now().difference(at) > maxAge) return null;
      return (lat: (j['lat'] as num).toDouble(), lng: (j['lng'] as num).toDouble(), acc: (j['acc'] as num).toDouble(),
          mock: j['mock'] == true, at: at);
    } catch (_) {
      return null;
    }
  }

  static double _angle(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }

  /// 21 Oct: the phone's own newest fix when a request failed — only when usable (lastKnownUsable).
  Future<Position?> _freshLastKnown(SharedPreferences prefs, int intervalS, double maxAccuracy) async {
    try {
      final p = await Geolocator.getLastKnownPosition(forceAndroidLocationManager: Platform.isAndroid)
          .timeout(const Duration(seconds: 3));
      if (p == null) return null;
      final ok = lastKnownUsable(fixMs: p.timestamp.millisecondsSinceEpoch, nowMs: DateTime.now().millisecondsSinceEpoch,
          lastSavedFixMs: _readLast(prefs)?.fixMs, intervalS: intervalS, accuracyM: p.accuracy, maxAccuracyM: maxAccuracy);
      if (!ok) unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.staleFix, accuracyM: p.accuracy > 0 ? p.accuracy : null));
      return ok ? p : null;
    } catch (_) {
      return null;
    }
  }

  /// Engine Stage 1 (owner "start 7", 14 Nov): when the last point is older than two ticks, the
  /// native engine's fixes in between become points (same spacing as live tracking), oldest first,
  /// each with its own GPS time, boot clock and engine label. Never more than 500 at once.
  Future<void> _backfillEngineGap(SharedPreferences prefs, EngineFix newest, int interval, double maxAccuracy) async {
    try {
      final last = _readLast(prefs);
      final newestMs = newest.position.timestamp.millisecondsSinceEpoch;
      final lastMs = last?.fixMs;
      if (lastMs == null || newestMs - lastMs <= interval * 2000) return;
      final minDist = prefs.getDouble(_prefMinDistanceKey) ?? _defaultMinDistanceM;
      final heartbeat = WfNetwork.stationarySeconds ?? prefs.getInt(_prefHeartbeatKey) ?? _defaultHeartbeatSeconds;
      final picked = EngineFix.backfill(await WfEngineFixes.all(usedUpToMs: lastMs),
          afterMs: lastMs, upToMs: newestMs, lastLat: last?.lat, lastLng: last?.lng,
          minDistM: minDist, heartbeatS: heartbeat, maxAccM: maxAccuracy);
      if (picked.isEmpty) return;
      var saved = 0;
      double? pLat = last?.lat, pLng = last?.lng;
      for (final f in picked) {
        final p = f.position;
        final record = await _buildRecord(prefs, p);
        if (record == null) return;
        final moved = (pLat == null || pLng == null) ? double.infinity : Geolocator.distanceBetween(pLat, pLng, p.latitude, p.longitude);
        record['at_utc'] = p.timestamp.toUtc().toIso8601String();
        record['kind'] = (!f.still && moved >= minDist) ? 'move' : 'heartbeat';
        record['engine'] = f.engine ?? WfEngine.fused;
        record['engine_version'] = f.engineVersion ?? WfEngine.fusedVersion;
        if (f.bootId != null && f.elapsedMs != null) { record['boot_id'] = f.bootId; record['elapsed_ms'] = f.elapsedMs; }
        if (p.speedAccuracy > 0) record['speed_accuracy'] = p.speedAccuracy;
        final seq = await _dbHelper.insertPoint(record);
        if (seq == 0) continue;   // already saved
        if (!f.still) {
          try { await _addDistance(prefs, p); } catch (_) {}
        }
        await prefs.setString(_prefLastPoint, jsonEncode({'lat': p.latitude, 'lng': p.longitude,
          'bearing': knownBearing(p.heading, p.headingAccuracy), 'atMs': DateTime.now().millisecondsSinceEpoch,
          'fixMs': p.timestamp.millisecondsSinceEpoch, 'moving': record['kind'] == 'move', 'acc': p.accuracy}));
        pLat = p.latitude; pLng = p.longitude;
        saved++;
      }
      if (saved > 0) debugPrint('🧩 [BULK] gap filled: $saved point(s) from the engine (${((newestMs - lastMs) / 60000).toStringAsFixed(1)} min)');
    } catch (e) {
      debugPrint('⚠️ [BULK] gap backfill: $e');
    }
  }

  ({double lat, double lng, double? bearing, int atMs, int? fixMs, bool moving, double? acc})? _readLast(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_prefLastPoint);
      if (raw == null) return null;
      final j = jsonDecode(raw) as Map;
      return (lat: (j['lat'] as num).toDouble(), lng: (j['lng'] as num).toDouble(), bearing: (j['bearing'] as num?)?.toDouble(),
          atMs: (j['atMs'] as num).toInt(), fixMs: (j['fixMs'] as num?)?.toInt(), moving: j['moving'] == true,
          acc: (j['acc'] as num?)?.toDouble());
    } catch (_) {
      return null;
    }
  }

  (String, int)? _readLease(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_prefLease);
      if (raw == null) return null;
      final j = jsonDecode(raw) as Map;
      return ('${j['owner']}', (j['until'] as num).toInt());
    } catch (_) {
      return null;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRIVATE — SYNC
  // ─────────────────────────────────────────────────────────────────────────

  /// Waiting points → POST /locations in `seq` order, ≤ network.historyBatchMax per batch (gzip when
  /// the server asks); a batch is deleted only after a 200 (every point stored, new or already there).
  /// Network error / 5xx: kept, back-off with jitter. 429 SLOW_DOWN: kept, wait retryAfterSeconds.
  /// Every 200 carries `next` pacing, followed at once (v10.3, §22.3).
  static const String _prefSyncLease = 'wf_points_sync_lease';

  Future<bool> _takeSyncLease() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_prefSyncLease);
      if (raw != null) {
        final m = jsonDecode(raw) as Map;
        final until = (m['until'] as num?)?.toInt() ?? 0;
        if (m['owner'] != _owner && DateTime.now().millisecondsSinceEpoch < until) return false;
      }
      await prefs.setString(_prefSyncLease, jsonEncode({'owner': _owner, 'until': DateTime.now().millisecondsSinceEpoch + 90000}));
      return true;
    } catch (_) {
      return true;   // never block uploads on a prefs error (the server ignores re-sent seqs)
    }
  }

  Future<void> _releaseSyncLease() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_prefSyncLease);
      if (raw != null && (jsonDecode(raw) as Map)['owner'] == _owner) await prefs.remove(_prefSyncLease);
    } catch (_) {}
  }

  Future<int> _syncFromDb({required String reason}) async {
    if (WfOutbox.capturing) await WfOutbox.waitWhile(() => _syncInProgress);   // v10.5: sign-out waits
    if (_syncInProgress) return 0;
    // v10.10 (audit H4): the app and the background service run in separate isolates, so the
    // in-memory flag alone let both upload the same batch at once. A short lease in prefs (shared
    // by both isolates) lets only one sync run; it expires by itself if its owner dies.
    if (!await _takeSyncLease()) return 0;
    _syncInProgress = true;
    int totalSynced = 0;
    Duration? wait;
    var failed = false;
    try {
      final hold = WfNetwork.holdUntil;
      if (!WfOutbox.capturing && hold != null && DateTime.now().isBefore(hold)) {
        wait = hold.difference(DateTime.now());   // the server said wait: no upload before then
        return 0;
      }
      if (!await _hasInternetConnection()) {
        failed = true;
        return 0;
      }
      _lastUpload = DateTime.now();
      while (true) {
        final List<Map<String, dynamic>> rows = await _dbHelper.getUnsentPoints(limit: WfNetwork.historyBatchMax);
        if (rows.isEmpty) break;
        // v10.10: the server refuses the WHOLE batch for one point older than 35 days or more than
        // 10 min ahead — such points are set aside first and listed as not accepted
        final now = DateTime.now();
        var setAside = 0;
        for (final r in rows) {
          final why = WfPointRules.rejectReason(WfPointRules.pointTime(r), now);
          if (why == null) continue;
          await _dbHelper.quarantinePoint(r['id'] as int, why);
          unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.setAside, seq: (r['seq'] as num?)?.toInt()));
          await WfRefused.add(stream: 'Location', what: 'point ${r['seq'] ?? r['id']}', message: why,
              at: WfPointRules.pointTime(r), report: false);
          setAside++;
        }
        if (setAside > 0) continue;   // fetch the batch again without them
        final http.Response response = await WfApi.postLocations(rows).timeout(const Duration(seconds: 45));
        if (response.statusCode == 200) {
          // §30.1: only points the receipt calls stored / duplicate leave the queue; refused ones
          // are listed as not accepted; points missing from the receipt are sent again
          final rc = WfSync.pointsReceipt(rows, response.body);
          unawaited(WfDeviceEvents.notePoints(rc.done));   // v10.12 (P1 device events): GPS gap ledger (seq + time; last position for NO_SIGNAL)
          await _dbHelper.deletePoints([for (final r in rc.done) r['id'] as int]);
          for (final x in rc.refused) {
            await _dbHelper.quarantinePoint(x.row['id'] as int, x.code);
            unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.refusedByServer, seq: (x.row['seq'] as num?)?.toInt()));
            await WfRefused.add(stream: 'Location', what: 'point ${x.row['seq'] ?? x.row['id']}', status: 200,
                code: x.code, message: 'not accepted by the server', at: WfPointRules.pointTime(x.row));
          }
          totalSynced += rc.done.length;
          if (rc.keep.isNotEmpty) {
            debugPrint('⚠️ [BULK] ${rc.keep.length} points not in the receipt — kept');
            failed = true;
            break;
          }
          _failures = 0;
          try { WfNetwork.applyNext((jsonDecode(response.body) as Map)['next']); } catch (_) {}
          if (rows.length < WfNetwork.historyBatchMax) break;
          final h = WfNetwork.holdUntil;
          if (h != null && DateTime.now().isBefore(h)) { wait = h.difference(DateTime.now()); break; }
        } else if (response.statusCode == 429) {
          num? after;
          try { after = (jsonDecode(response.body) as Map)['retryAfterSeconds'] as num?; } catch (_) {}
          after ??= WfNetwork.retryAfterHeader(response.headers);   // 28 Oct (§22): the header when the body has none
          wait = WfNetwork.slowDown(after);
          debugPrint('🐢 [BULK] server busy (429) — ${rows.length} points kept, next try in ${wait.inSeconds}s');
          break;
        } else if (response.statusCode == 400 && rows.length > 1) {
          // v10.5 (audit 13) / v10.10: one bad point must not block the queue — the batch is halved
          // until the refused points are found; they are set aside (listed), the rest is sent
          var sent = 0;
          var kept = false;   // points the receipt left out: sent again next time (as above)
          final bad = await WfPointRules.findRefused<Map<String, dynamic>>(rows, (part) async {
            final r = await WfApi.postLocations(part).timeout(const Duration(seconds: 30));
            if (r.statusCode == 200) {
              // audit (20 Oct): the receipt decides here too — before, a 200 deleted the whole part,
              // also points the receipt refused or left out
              final rc = WfSync.pointsReceipt(part, r.body);
              unawaited(WfDeviceEvents.notePoints(rc.done));   // v10.12 (P1 device events)
              await _dbHelper.deletePoints([for (final x in rc.done) x['id'] as int]);
              for (final x in rc.refused) {
                await _dbHelper.quarantinePoint(x.row['id'] as int, x.code);
            unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.refusedByServer, seq: (x.row['seq'] as num?)?.toInt()));
                await WfRefused.add(stream: 'Location', what: 'point ${x.row['seq'] ?? x.row['id']}', status: 200,
                    code: x.code, message: 'not accepted by the server', at: WfPointRules.pointTime(x.row));
              }
              if (rc.keep.isNotEmpty) kept = true;
              sent += rc.done.length;
            }
            return r.statusCode;
          });
          totalSynced += sent;
          if (bad == null) {
            failed = true;   // no internet / server busy: the rest stays for later
            break;
          }
          for (final r in bad) {
            await _dbHelper.quarantinePoint(r['id'] as int, 'refused by the server');
            unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.refusedByServer, seq: (r['seq'] as num?)?.toInt()));
            await WfRefused.add(stream: 'Location', what: 'point ${r['seq'] ?? r['id']}', status: 400,
                code: 'VALIDATION_FAILED', message: 'refused by the server', at: WfPointRules.pointTime(r));
          }
          debugPrint('⚠️ [BULK] 400 batch split: $sent sent, ${bad.length} set aside');
          if (kept) { failed = true; break; }
        } else if (response.statusCode == 400) {
          await _dbHelper.quarantinePoint(rows.first['id'] as int, response.body);
          unawaited(WfDeviceEvents.noteGpsSkip(GpsSkip.refusedByServer, seq: (rows.first['seq'] as num?)?.toInt()));
          await WfRefused.add(stream: 'Location', what: 'point ${rows.first['seq'] ?? rows.first['id']}', status: 400,
              code: WfApi.codeOf(response.body), message: 'refused by the server', at: WfPointRules.pointTime(rows.first));
          debugPrint('⚠️ [BULK] point refused (400) — set aside');
        } else if (response.statusCode == 403) {
          // Owner rule ("my GPS points should not be compromised"): a 403 (module / access off) stops
          // recording, but the points already recorded are KEPT and sent once access returns — never
          // discarded, unlike other queues where a 403 drops that one record.
          debugPrint('⛔ [BULK] /locations 403 — tracking stopped, ${rows.length} points kept');
          await WfRefused.add(stream: 'Location', what: 'Location upload paused', status: 403,
              code: WfApi.codeOf(response.body), message: WfApi.messageOf(response.body), at: DateTime.now());
          try { await stopWithoutSending(); } catch (_) {}
          failed = true;
          break;
        } else {
          debugPrint('⚠️ [BULK] /locations ${response.statusCode} — ${rows.length} points kept ($reason)');
          failed = true;
          break;
        }
      }
      if (totalSynced > 0) debugPrint('✅ [BULK] sent $totalSynced points ($reason)');
      return totalSynced;
    } catch (e) {
      debugPrint('❌ [BULK] send error: $e — points kept on the phone ($reason)');
      failed = true;
      return totalSynced;
    } finally {
      _syncInProgress = false;
      unawaited(_releaseSyncLease());
      if (totalSynced > 0) unawaited(WfStatus.refresh());
      if (!WfOutbox.capturing) {
        if (wait != null) {
          _scheduleRetry(wait);
        } else if (failed) {
          _scheduleRetry(WfNetwork.backoff(_failures++));
        }
      }
    }
  }

  /// One pending retry at a time (back-off with jitter, or the server's retryAfterSeconds).
  void _scheduleRetry(Duration after) {
    if (_retry?.isActive ?? false) return;
    _retry = Timer(after, () async {
      if (await _dbHelper.getUnsentPointCount() > 0) unawaited(_syncFromDb(reason: 'retry'));
    });
  }

  ///replace
  /// v9.5: clocked in only if EVERY clock flag that exists says so. The old `??` chain took the
  /// first flag that existed (`flutter.isClockedIn`), so a stale `true` left by an automatic
  /// clock-out kept the loop recording points after clock-out.
  bool _readClockInState(SharedPreferences prefs) {
    final flags = [
      for (final k in const ['flutter.isClockedIn', 'flutter.clockedIn', 'isClockedIn', 'clockedIn', 'prefIsClockedIn'])
        if (prefs.get(k) is bool) prefs.getBool(k)!,
    ];
    return flags.isNotEmpty && flags.every((v) => v);
  }

  ///replace
  Future<Position> _getCurrentPosition() async {
    final LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      await Geolocator.requestPermission();
    }

    // Run 2 retest (F68): with location off each request opened Google's "turn on location"
    // prompt (they stacked up during the 2-minute grace) — no request, no point this time
    if (!await Geolocator.isLocationServiceEnabled()) throw const LocationServiceDisabledException();
    // Increased timeout to 12s to reduce missed ticks on slow devices
    // device audit 20 Oct: no Wi-Fi → LocationManager (no Google settings prompt, see WfLocationSettings)
    return Geolocator.getCurrentPosition(
      locationSettings: await WfLocationSettings.get(),
    ).timeout(const Duration(seconds: 12));
  }

  Future<Map<String, dynamic>?> _buildRecord(
      SharedPreferences prefs,
      Position position,
      ) async {
    final String? userId = _readRequiredString(prefs, <String>[
      'flutter.emp_id',
      'flutter.user_id',
      'emp_id',
      'user_id',
    ]);

    final String? bookerName = _readRequiredString(prefs, <String>[
      'flutter.emp_name',
      'flutter.booker_name',
      'emp_name',
      'booker_name',
      'name',
      'user_name',
      'userName',
      'employee_name',
    ]);

    String designation = _readFirstNonEmpty(prefs, [
      'flutter.cached_designation',
      'cached_designation',
      'flutter.userDesignation',
      'userDesignation',
      'designation',
      'cached_job',
      'job',
      'role',
      'emp_job',
      'position',
      'jobTitle',
    ]);
    if (designation.isEmpty) designation = 'GPS';

    final String? companyCode = _readRequiredString(prefs, <String>[
      'flutter.company_code',
      'flutter.companyCode',
      'company_code',
      'companyCode',
      'cached_company_code',
    ]);

    if (userId == null     || userId.isEmpty ||
        bookerName == null || bookerName.isEmpty ||
        companyCode == null || companyCode.isEmpty) {
      debugPrint('⚠️ [BULK] SKIP — missing mandatory field(s). '
          'user_id=$userId booker_name=$bookerName company_code=$companyCode');
      return null;
    }

    final DateTime now   = DateTime.now();
    final String date    = DateFormat('yyyy-MM-dd').format(now);
    final String time    = DateFormat('HH:mm:ss').format(now);

    final String trackId = _createLocationTrackingId(userId, now);

    return <String, dynamic>{
      'locationtracking_id':   trackId,
      'locationtracking_date': date,
      'locationtracking_time': time,
      'user_id':               userId,
      'lat_in':                position.latitude,
      'lng_in':                position.longitude,
      'booker_name':           bookerName,
      'designation':           designation,
      'company_code':          companyCode,
      'posted':                0,
      'accuracy':              position.accuracy,
      // Phase 0 (17 Oct audit B3): unknown speed / bearing are sent as null — geolocator gives 0.0
      // for "unknown", which was sent as a real 0 (standing still, heading north)
      'speed':                 knownSpeedMps(position.speed, position.speedAccuracy) >= 0 ? position.speed : null,
      'bearing':               knownBearing(position.heading, position.headingAccuracy),
      'altitude':              position.altitude,
      'is_mock':               position.isMocked ? 1 : 0,
      'battery':               await _batteryLevel(),
      'screen_on':             await _screenOn(),   // run 2 (F62)
      // Work-Force (30 Oct, §8.2): what the phone knew at the fix — no connection = an offline point
      'offline':               await _offlineNow(),
    };
  }

  /// A local id only (the server uses `seq`): unique per phone and isolate, so SQLite never
  /// refuses a point (locationtracking_id is UNIQUE).
  String _createLocationTrackingId(String userId, DateTime now) =>
      'LT-$userId-${now.microsecondsSinceEpoch}-$_owner';

  /// 1 = no usable connection when the point is taken, 0 = connected, null = unknown.
  /// DS-BD3 (30 Oct, prod check): after a reboot in Airplane mode 3 points went out without the
  /// flag — the shift service's engine has no network monitor, and its connectivity answer can be
  /// missing. Then the network itself is asked (no route = fails at once).
  Future<int?> _offlineNow() async {
    bool? os;
    try {
      final r = await Connectivity().checkConnectivity();
      os = r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);
    } catch (_) {}
    if (os == false) return 1;
    if (WfNetMonitor.view.value.state.kind != NetKind.unknown) return WfNetMonitor.view.value.online ? 0 : 1;
    try {
      return await _hasInternetConnection() ? 0 : 1;
    } catch (_) {
      return null;
    }
  }

  /// Run 2 (F62): the screen state the native service saved (every 10 s); null = unknown.
  Future<int?> _screenOn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final v = prefs.getBool('wf_screen_on');
      return v == null ? null : (v ? 1 : 0);
    } catch (_) {
      return null;
    }
  }

  final Battery _battery = Battery();
  Future<int?> _batteryLevel() async {
    try {
      return await _battery.batteryLevel;
    } catch (_) {
      return null;
    }
  }

  String _readFirstNonEmpty(SharedPreferences prefs, List<String> keys) {
    for (final String key in keys) {
      final Object? value = prefs.get(key);
      if (value != null) {
        final String str = value.toString().trim();
        if (str.isNotEmpty) return str;
      }
    }
    return '';
  }

  String? _readRequiredString(SharedPreferences prefs, List<String> keys) {
    final String value = _readFirstNonEmpty(prefs, keys);
    return value.isEmpty ? null : value;
  }

  /// ✅ FIX #9: Direct socket connection to 1.1.1.1:80 — no DNS lookup needed.
  /// google.com DNS in Pakistan can timeout causing false-offline detection.
  Future<bool> _hasInternetConnection() async {
    if (WfOutbox.capturing) return true;   // v9.4: sign-out capture
    try {
      final Socket socket = await Socket.connect(
        WfServer.host, // v7: our server (no third-party probe)
        443,
        timeout: const Duration(seconds: 3),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }
}