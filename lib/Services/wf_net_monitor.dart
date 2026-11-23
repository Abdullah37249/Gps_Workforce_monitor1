// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 network): WfNetMonitor — the live, honest connectivity state.
//
// • Native facts (WfNetMonitor.kt) arrive as "pokes" on an EventChannel; every poke (and start())
//   drains the native fact file in order, so changes made while no engine ran are not lost.
// • Work-Force request outcomes come in through noteRequest() (one line in wf_api).
// • Each committed transition becomes a NET_STATE envelope (wf_net_state.dart: netStateEnvelope)
//   in a durable queue (shared_preferences, capped). Handovers shorter than [holdMs] are
//   coalesced. Sent by WfReliability.drain() only while WfPolicy.reliabilityV1 is on (v10.12 P1 send).
// • currentSnapshot() is for the heartbeat.
// ═════════════════════════════════════════════════════════════════════════════
import 'wf_http.dart';
import 'wf_queue_lock.dart';
import 'wf_server_switch.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wf_dropped.dart';

import 'wf_device_events.dart';
import 'wf_net_state.dart';

class WfNetView {
  final NetState state;
  final NetFacts facts;
  const WfNetView(this.state, this.facts);
  String get label => labelFor(state, facts);
  bool get online => state.online;
}

class WfNetMonitor {
  WfNetMonitor._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/net_monitor');
  static const EventChannel _ev = EventChannel('com.metaxperts.GPS_Workforce_Monitor/net_events');
  static const String kQueue = 'wf_net_queue', kSeq = 'wf_net_seq', kLastRecorded = 'wf_net_last_recorded';
  static const int maxQueued = 500, holdMs = 5000, flapLimit = 4;

  /// The current view for status chips (unknown until the first fact).
  static final ValueNotifier<WfNetView> view =
      ValueNotifier(const WfNetView(NetState(NetKind.unknown), NetFacts()));

  /// §16: when Work-Force last answered with a 2xx (the heartbeat or any call); null = not yet.
  static final ValueNotifier<DateTime?> lastServerOkAt = ValueNotifier<DateTime?>(null);

  /// Pure (§16): a reply that proves the server is reachable — any 2xx or a 304 (no status = a reply of
  /// unknown code, kept as before).
  static bool answeredOk(int? status) => status == null || (status >= 200 && status < 300) || status == 304;   // 304: /config unchanged

  static NetFacts _facts = const NetFacts();
  static int _serverFailures = 0;
  static NetReason? _serverReason;
  static String? _lastServerError;
  static final List<int> _flaps = [];
  static StreamSubscription? _sub;
  static bool _draining = false;

  // committed (recorded) state and a pending candidate waiting out the hold window
  static NetState? _committed;
  static ({NetState state, NetFacts facts, String at, String source})? _pending;
  static Timer? _pendingTimer;

  static Future<void> start() async {
    if (_sub != null) return;
    WfDeviceEvents.startTimer();   // run 2 (F42): device facts classified offline too
    // Prod ERR-ZN323C etc. (20 Oct): the channels live only on MainActivity's engine. In a background
    // engine listen() fails inside Flutter and is reported as a crash, so listen only if 'drain' answers.
    if (!await _drain()) return;
    try {
      _sub = _ev.receiveBroadcastStream().listen((_) => _drain(), onError: (_) {});
    } catch (_) {}
    if (_facts.transport == 'none' && _facts.at == null) {
      try {
        final m = await _ch.invokeMapMethod<String, dynamic>('snapshot');
        if (m != null && m.isNotEmpty) _onFacts(NetFacts.fromMap(m), source: 'poll');
      } catch (_) {}
    }
  }

  /// Build 97 (23 Nov phone test, DCODE): a poke that came while a drain was running.
  static bool _drainAgain = false;

  /// False only when this engine has no native handler (a background engine).
  /// Build 97: a poke while a drain runs was dropped — Wi-Fi and data switched off right after
  /// Wi-Fi came up left the home banner on "Wi-Fi sign-in needed" (the last facts line, "no
  /// network", stayed in the native file with no poke after it). Now the drain runs once more.
  static Future<bool> _drain() async {
    if (_draining) {
      _drainAgain = true;
      return true;
    }
    _draining = true;
    try {
      do {
        _drainAgain = false;
        final lines = await (debugDrain ?? () async => await _ch.invokeListMethod<String>('drain') ?? const <String>[])();
        for (final l in lines) {
          try {
            final m = jsonDecode(l) as Map;
            if (m['bootId'] != null) {
              unawaited(SharedPreferences.getInstance().then((p) => p.setString('wf_last_boot_id', '${m['bootId']}')));   // run 2 (F65)
            }
            _onFacts(NetFacts.fromMap(m), source: 'os_callback');
            unawaited(WfDeviceEvents.onNetFacts(m));   // v10.12 (P1 device events): signal intervals
          } catch (_) {}
        }
      } while (_drainAgain);
    } on MissingPluginException {
      return false;
    } catch (_) {
    } finally {
      _draining = false;
      _drainAgain = false;
    }
    return true;
  }

  /// Tests: stands in for the native 'drain' call.
  @visibleForTesting
  static Future<List<String>> Function()? debugDrain;

  /// Tests: a poke from the native side.
  @visibleForTesting
  static Future<bool> pokeForTest() => _drain();

  /// Tests: the facts the monitor holds now.
  @visibleForTesting
  static NetFacts get factsForTest => _facts;

  // ── build 96 (LABLI1): back online = send what waits, at once ─────────────
  // Prod 20–21 Nov: queued visits and shops went only with the next heartbeat or when a hub was
  // opened — up to hours late. Now a new usable network, or the first Work-Force answer after
  // failures, runs [onBackOnline] (WfOutbox.syncAll, set by main / the background engines);
  // at most once every [backOnlineEvery].

  /// What to run when the phone can reach Work-Force again (null = nothing).
  static void Function()? onBackOnline;
  static const backOnlineEvery = Duration(seconds: 30);
  static DateTime? _lastBackOnline;

  /// Pure: run the "back online" sends now? [last] = when they last ran.
  static bool backOnlineDue(DateTime? last, DateTime now) => last == null || now.difference(last) >= backOnlineEvery;

  static void _backOnline() {
    final now = DateTime.now();
    if (onBackOnline == null || !backOnlineDue(_lastBackOnline, now)) return;
    _lastBackOnline = now;
    try { onBackOnline!(); } catch (_) {}
  }

  static void _onFacts(NetFacts f, {required String source}) {
    final changedTransport = f.effectiveTransport != _facts.effectiveTransport || f.validated != _facts.validated;
    _facts = f;
    if (changedTransport) {
      _serverFailures = 0;   // a new network deserves a fresh look at the server
      _noteFlap(f.elapsedMs ?? DateTime.now().millisecondsSinceEpoch);
      WfHttp.reset();        // build 96: the kept connection belonged to the old network
      if (f.effectiveTransport != 'none' && f.validated == true) _backOnline();
    }
    _reclassify(source: source);
  }

  static void _noteFlap(int ms) {
    _flaps.add(ms);
    _flaps.removeWhere((t) => ms - t > 60000 || t > ms);
  }

  /// v10.12 (P1 network): call after every real Work-Force request. [error] = the exception
  /// (null on a reply), [status] = HTTP status when a reply came.
  static void noteRequest({Object? error, int? status}) {
    final r = reasonForError(error, status: status);
    if (error == null && r == null) {
      // §16 (no status route): "server reachable" comes from the last real reply — a 2xx (the
      // /heartbeat or any call) marks it; a 4xx proves nothing either way and changes nothing.
      if (!answeredOk(status)) return;
      if (_serverFailures > 0) _backOnline();   // build 96: Work-Force answers again
      _serverFailures = 0; _serverReason = null;
      lastServerOkAt.value = DateTime.now();
    } else {
      // every error handed in is a network failure (wf_api reports only those); kind may be unknown
      _serverFailures++;
      _serverReason = r;
      _lastServerError = r == null ? 'unknown' : '${r == NetReason.http5xx ? '5xx' : r.name}${status != null ? ' $status' : ''}';
    }
    _reclassify(source: 'inferred');
  }

  static void _reclassify({required String source}) {
    final s = classify(_facts, serverFailures: _serverFailures, serverReason: _serverReason,
        flapsLastMinute: _flaps.length, flapLimit: flapLimit);
    if (_facts.at != null || source == 'inferred') view.value = WfNetView(s, _facts);
    // Run 2 (F14/F52): with no network facts yet (e.g. the background engine, which has no OS
    // callback stream) the transport is unknown — a server error then said "no_signal / none"
    // while the phone was on Wi-Fi. Nothing is recorded until a real network fact is known.
    if (_facts.at == null) return;
    _propose(s, _facts, source);
  }

  // ── transitions, coalesced ────────────────────────────────────────────────
  static void _propose(NetState s, NetFacts f, String source) {
    final at = f.at ?? DateTime.now().toUtc().toIso8601String();
    if (_committed == null) { _committed = s; unawaited(_record(s, f, at, source)); return; }
    if (s == _committed) { _pendingTimer?.cancel(); _pending = null; return; }   // short blip: dropped
    if (_pending?.state == s) return;
    _pendingTimer?.cancel();
    _pending = (state: s, facts: f, at: at, source: source);
    _pendingTimer = Timer(const Duration(milliseconds: holdMs), () {
      final p = _pending;
      _pending = null;
      if (p == null) return;
      _committed = p.state;
      unawaited(_record(p.state, p.facts, p.at, p.source));
    });
  }

  /// v10.12 (P1 send): the first state recorded since the app started (or the phone rebooted).
  static bool _firstSinceStart = true;
  static String? _lastBootId;

  static Future<void> _record(NetState s, NetFacts f, String at, String source) async {
    try {
      final snapshot = _firstSinceStart || (f.bootId != null && _lastBootId != null && f.bootId != _lastBootId);
      _firstSinceStart = false;
      if (f.bootId != null) {
        _lastBootId = f.bootId;
        try { await (await SharedPreferences.getInstance()).setString('wf_last_boot_id', f.bootId!); } catch (_) {}   // run 2 (F65)
      }
      final prefs = await SharedPreferences.getInstance();
      // Run 2 (F51): two engines (screen + background tracker) can see the same change; the same
      // state at the same instant is recorded once.
      final q0 = prefs.getStringList(kQueue) ?? const <String>[];
      final key = '${s.wire}|$at';
      if (prefs.getString(kLastRecorded) == key) return;
      for (final l in q0.reversed.take(5)) {
        try {
          final m = jsonDecode(l) as Map;
          if ('${m['state']}' == s.wire && '${m['at']}' == at) return;
        } catch (_) {}
      }
      await prefs.setString(kLastRecorded, key);
      final seq = (prefs.getInt(kSeq) ?? 0) + 1;
      await prefs.setInt(kSeq, seq);
      final env = netStateEnvelope(
        clientRef: 'net-${f.bootId ?? 'x'}-$seq-${DateTime.now().microsecondsSinceEpoch}',
        state: s, facts: f, startedAt: at, seq: seq, bootId: f.bootId, elapsedMs: f.elapsedMs, source: source,
        snapshot: snapshot,
      );
      var over = 0;   // sync audit (20 Oct, risk 1): under the shared queue lock
      await WfQueueLock.edit(kQueue, (q) {
        q.add(jsonEncode(env));
        over = WfDropped.over(q.length, maxQueued);
        return q.length > maxQueued ? q.sublist(q.length - maxQueued) : q;
      });
      await WfDropped.note('network_states', over);   // Phase 1 (E6)
    } catch (_) {}
  }

  /// The stored NET_STATE envelopes (oldest first); [clear] empties the queue after a send.
  static Future<List<Map<String, dynamic>>> takeQueued({bool clear = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final q = prefs.getStringList(kQueue) ?? const <String>[];
    if (clear) await prefs.remove(kQueue);
    // prod test (20 Oct): an event from before a server switch belongs to the old server
    final since = DateTime.tryParse(prefs.getString(WfServerSwitch.kSince) ?? '');
    return q.map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map))
        .where((m) => WfServerSwitch.sendable(DateTime.tryParse('${m['at'] ?? m['occurredAt'] ?? ''}'), since))
        .toList();
  }

  /// v10.12 (P1 send): THE heartbeat `network` object (Work-Force §9.5: the NET_STATE fields).
  static Map<String, dynamic> heartbeatNetwork() => netStateFields(view.value.state, view.value.facts);

  /// The local view (health checks / support); the heartbeat sends [heartbeatNetwork].
  static Map<String, dynamic> currentSnapshot() {
    final v = view.value;
    return {
      'state': v.state.wire,
      if (v.state.strength != null) 'strength': v.state.strength!.name,
      if (v.state.reasonWire != null) 'reason': v.state.reasonWire,
      'label': v.label,
      'observed': v.facts.toObserved(),
      'flapsLastMinute': _flaps.length,
      'apiFailuresInRow': _serverFailures,
      if (lastServerOkAt.value != null) 'lastServerOkAt': lastServerOkAt.value!.toUtc().toIso8601String(),
      if (_lastServerError != null) 'lastApiError': _lastServerError,
    };
  }

  @visibleForTesting
  static void resetForTest() {
    _facts = const NetFacts(); _serverFailures = 0; _serverReason = null; _lastServerError = null;
    _flaps.clear(); _committed = null; _pending = null; _pendingTimer?.cancel();
    _firstSinceStart = true; _lastBootId = null; lastServerOkAt.value = null; _lastBackOnline = null;
    view.value = const WfNetView(NetState(NetKind.unknown), NetFacts());
  }

  @visibleForTesting
  static void feedForTest(Map m) => _onFacts(NetFacts.fromMap(m), source: 'os_callback');
}

/// v10.12 (P1 network): the plain-English text to show where the app used to say "Offline".
/// Falls back to [fallback] before the first native fact (iOS, tests, headless engines).
String netOfflineLabel({String fallback = 'No connection'}) {
  final v = WfNetMonitor.view.value;
  if (v.state.kind == NetKind.unknown || v.online) return fallback;
  return v.label;
}

/// v10.12 (P1 network): online by the honest state when known, else by the OS flag [osOnline].
bool netOnline(bool osOnline) {
  final v = WfNetMonitor.view.value;
  return v.state.kind == NetKind.unknown ? osOnline : v.online;
}
