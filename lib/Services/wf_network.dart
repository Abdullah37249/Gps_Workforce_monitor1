// ═════════════════════════════════════════════════════════════════════════════
// WfNetwork — how the app connects, decided by the server (v10.3, D-101, MOBILE_API.md §22)
//
// One place for: the API base (/config.network.apiUrl, back to the built-in address after
// 5 minutes of network errors), gzip for history uploads, batch size, upload and stationary
// intervals, back-off with jitter, and the pacing (`next`, 429 SLOW_DOWN) the server sends in
// every upload reply. The last network block is kept in preferences so it applies offline
// after a restart. Growing to 50,000 phones changes these values on the server — never the app.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_auth.dart';
import 'wf_outbox.dart';
import 'wf_queue_lock.dart';
import 'wf_net_monitor.dart';
import 'wf_pacing.dart';

class WfNetwork {
  WfNetwork._();

  static const String _kNetwork = 'wf_network';
  static final math.Random _rnd = math.Random();

  /// The last /config.network (or {} before the first one).
  static Map<String, dynamic> cfg = const {};
  static bool _loaded = false;

  /// First network error in a row on the server's apiUrl (null = it works).
  static DateTime? _failingSince;
  /// Pacing from the last reply (§22.3): they win over /config until the next /config.
  static num? _nextHistorySeconds, _nextLiveSeconds;
  /// The server said "wait" (retryAfterSeconds / 429): no history upload before this.
  static DateTime? holdUntil;

  /// Listeners (the live feed) when the network block changes.
  static final ValueNotifier<int> changed = ValueNotifier<int>(0);

  static Future<void>? _backOnlineRun;

  /// Build 97: the phone-wide lease of the "back online" send (one of the two isolates sends).
  static const String kBackOnlineLease = 'back-online';

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    unawaited(WfNetMonitor.start());   // v10.12 (P1 network): honest connectivity state
    // build 96 (LABLI1): what waits on the phone goes as soon as Work-Force can be reached again
    WfNetMonitor.onBackOnline ??= () {
      if (_backOnlineRun != null || WfOutbox.capturing) return;   // a sign-out is sending everything itself
      // build 97 (prod 23 Nov, the same clock-out sent twice): the screen and the shift service heard
      // "back online" at the same moment and both sent everything — one send for the whole phone now:
      // when the other side is already sending, this side leaves it to it
      _backOnlineRun = WfQueueLock.withLease<void>(kBackOnlineLease, WfOutbox.syncAll)
          .catchError((_) {})
          .whenComplete(() => _backOnlineRun = null);
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kNetwork);
      if (raw != null) cfg = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
  }

  /// From /config (WfConfig.applyToLegacyPrefs): saved for offline restarts, pacing reset.
  static Future<void> apply(dynamic network) async {
    if (network is! Map) return;
    cfg = Map<String, dynamic>.from(network);
    _loaded = true;
    _failingSince = null;
    _nextHistorySeconds = null;
    _nextLiveSeconds = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kNetwork, jsonEncode(cfg));
    } catch (_) {}
    changed.value++;
  }

  // ── API base ──────────────────────────────────────────────────────────────
  static String get base => apiBase(builtIn: WfAuth.baseUrl, apiUrl: cfg['apiUrl']?.toString(), failingSince: _failingSince, now: DateTime.now());

  // v10.12 (P1 network): both also feed the honest connectivity state (WfNetMonitor). wf_api
  // passes nothing today (a failure of unknown kind); passing the exception / status code gives
  // the reason (dns, tls, timeout, refused, 5xx).
  static void noteNetworkError([Object? error]) {
    _failingSince ??= DateTime.now();
    WfNetMonitor.noteRequest(error: error ?? 'network error');
  }

  static void noteOk([int? status]) {
    _failingSince = null;
    WfNetMonitor.noteRequest(status: status);
  }

  // ── history uploads (§22.1) ───────────────────────────────────────────────
  static bool get gzip => cfg['gzip'] != false;
  static int get historyBatchMax {
    final v = int.tryParse('${cfg['historyBatchMax'] ?? ''}') ?? 500;
    return v < 1 ? 1 : (v > 500 ? 500 : v);
  }
  static num get historyUploadSeconds {
    final v = _nextHistorySeconds ?? num.tryParse('${cfg['historyUploadSeconds'] ?? ''}') ?? 30;
    return v < 5 ? 5 : v;
  }
  /// While not moving: one point every this many seconds (null = use tracking.heartbeatSeconds).
  static int? get stationarySeconds {
    final v = int.tryParse('${cfg['stationarySeconds'] ?? ''}');
    return v == null ? null : (v < 10 ? 10 : v);
  }

  // ── back-off with jitter (§22.1) ──────────────────────────────────────────
  static Duration backoff(int attempt) {
    final b = cfg['backoff'] is Map ? cfg['backoff'] as Map : const {};
    return backoffDelay(attempt, minSeconds: (b['minSeconds'] as num?) ?? 15, maxSeconds: (b['maxSeconds'] as num?) ?? 300,
        jitter: (b['jitter'] as num?) ?? 0.3, rnd: _rnd.nextDouble);
  }

  static Duration retryAfter(num seconds) {
    final b = cfg['backoff'] is Map ? cfg['backoff'] as Map : const {};
    return retryAfterDelay(seconds, jitter: (b['jitter'] as num?) ?? 0.3, rnd: _rnd.nextDouble);
  }

  // ── pacing in every reply (§22.3) ─────────────────────────────────────────
  static void applyNext(dynamic next) {
    if (next is! Map) return;
    final h = next['historyUploadSeconds'], l = next['liveSeconds'], r = next['retryAfterSeconds'];
    if (h is num && h > 0) _nextHistorySeconds = h;
    if (l is num && l > 0) _nextLiveSeconds = l;
    if (r is num && r > 0) holdUntil = DateTime.now().add(retryAfter(r));
  }

  /// Pure (28 Oct, §22): the Retry-After header in seconds (an HTTP date is not used by the server).
  static num? retryAfterHeader(Map<String, String> headers) {
    final v = num.tryParse((headers['retry-after'] ?? '').trim());
    return v != null && v > 0 ? v : null;
  }

  /// 429 SLOW_DOWN on /locations: keep the points, wait retryAfterSeconds (+ jitter).
  static Duration slowDown(num? retryAfterSeconds) {
    final d = retryAfter(retryAfterSeconds ?? 30);
    holdUntil = DateTime.now().add(d);
    return d;
  }

  // ── live feed (§22.2) ─────────────────────────────────────────────────────
  static Map<String, dynamic> get live => cfg['live'] is Map ? Map<String, dynamic>.from(cfg['live'] as Map) : const {'transport': 'https', 'intervalSeconds': 10};
  static num get liveSeconds {
    final v = _nextLiveSeconds ?? num.tryParse('${live['intervalSeconds'] ?? ''}') ?? 10;
    return v < 2 ? 2 : v;
  }
}
