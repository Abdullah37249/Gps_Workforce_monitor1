// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 network): pure connectivity model — raw OS facts + Work-Force request outcomes
// → one honest state, a reason, and plain-English wording. No plugins, fully unit-tested
// (test/v1012_net_state_test.dart). The native facts come from WfNetMonitor.kt.
// ═════════════════════════════════════════════════════════════════════════════

enum NetKind { wifi, mobile, ethernet, connectedNoInternet, internetOff, noSignal, unstable, serverUnreachable, unknown }

enum NetStrength { strong, moderate, weak }

/// Why a request to Work-Force failed (null = it worked / not known).
enum NetReason { dns, tls, timeout, http5xx, refused, captive, notValidated, airplane, wifiOff, dataOff, flapping }

class NetFacts {
  final String transport;          // wifi | cellular | ethernet | vpn | none
  final String? underlying;        // for vpn: wifi | cellular
  final bool? validated, captive, airplane, mobileDataEnabled, wifiEnabled, cellOutOfService, hasSim;
  final int? wifiRssi, wifiLevel, cellLevel;
  final int? elapsedMs;
  final String? bootId, at;
  /// Build 96 (LABLI1): the mobile carrier's name and whether the network gave the phone a global
  /// IPv6 address — only for the failed-call detail (not in the NET_STATE envelope).
  final String? carrier;
  final bool? ipv6;

  const NetFacts({
    this.transport = 'none', this.underlying, this.validated, this.captive, this.airplane, this.mobileDataEnabled,
    this.wifiEnabled, this.cellOutOfService, this.hasSim, this.wifiRssi, this.wifiLevel, this.cellLevel,
    this.elapsedMs, this.bootId, this.at, this.carrier, this.ipv6,
  });

  static bool? _b(dynamic v) => v is bool ? v : null;
  static int? _i(dynamic v) => v is num ? v.toInt() : null;

  factory NetFacts.fromMap(Map m) => NetFacts(
        transport: '${m['transport'] ?? 'none'}', underlying: m['underlying']?.toString(),
        validated: _b(m['validated']), captive: _b(m['captive']), airplane: _b(m['airplane']),
        mobileDataEnabled: _b(m['mobileDataEnabled']), wifiEnabled: _b(m['wifiEnabled']),
        cellOutOfService: _b(m['cellOutOfService']), hasSim: _b(m['hasSim']),
        wifiRssi: _i(m['wifiRssi']), wifiLevel: _i(m['wifiLevel']), cellLevel: _i(m['cellLevel']),
        elapsedMs: _i(m['elapsedMs']), bootId: m['bootId']?.toString(), at: m['at']?.toString(),
        carrier: m['carrier']?.toString(), ipv6: _b(m['ipv6']),
      );

  /// The facts as observed (nulls dropped) — goes into the envelope's `observed`.
  Map<String, dynamic> toObserved() => {
        'transport': transport, 'underlying': underlying, 'validated': validated, 'captive': captive,
        'airplane': airplane, 'mobileDataEnabled': mobileDataEnabled, 'wifiEnabled': wifiEnabled,
        'cellOutOfService': cellOutOfService, 'hasSim': hasSim, 'wifiRssi': wifiRssi, 'wifiLevel': wifiLevel,
        'cellLevel': cellLevel,
      }..removeWhere((_, v) => v == null);

  String get effectiveTransport => transport == 'vpn' ? (underlying ?? 'vpn') : transport;
}

class NetState {
  final NetKind kind;
  final NetStrength? strength;
  final NetReason? reason;
  const NetState(this.kind, {this.strength, this.reason});

  /// Short status-chip text.
  String get label {
    final s = strength == null ? '' : ' (${strength!.name})';
    switch (kind) {
      case NetKind.wifi: return 'Wi-Fi$s';
      case NetKind.mobile: return 'Mobile data$s';
      case NetKind.ethernet: return 'Ethernet';
      case NetKind.connectedNoInternet:
        return reason == NetReason.captive ? 'Wi-Fi sign-in needed' : 'Connected, no internet';
      // owner (30 Oct): say which switch is off — "Airplane mode on" (was "Internet turned off")
      case NetKind.internetOff:
        return switch (reason) {
          NetReason.airplane => 'Airplane mode on',
          NetReason.dataOff => 'Mobile data off',
          NetReason.wifiOff => 'Wi-Fi off',
          _ => 'Internet turned off',
        };
      case NetKind.noSignal: return 'No signal';
      case NetKind.unstable: return 'Connection unstable';
      case NetKind.serverUnreachable: return 'Work-Force not reachable';
      case NetKind.unknown: return 'Checking connection';
    }
  }

  bool get online => kind == NetKind.wifi || kind == NetKind.mobile || kind == NetKind.ethernet || kind == NetKind.unstable;

  String get wire => const {
        NetKind.wifi: 'wifi', NetKind.mobile: 'mobile', NetKind.ethernet: 'ethernet',
        NetKind.connectedNoInternet: 'connected_no_internet', NetKind.internetOff: 'internet_off',
        NetKind.noSignal: 'no_signal', NetKind.unstable: 'unstable', NetKind.serverUnreachable: 'server_unreachable',
        NetKind.unknown: 'unknown',
      }[kind]!;

  String? get reasonWire => reason == null ? null : (reason == NetReason.http5xx ? '5xx' : _snake(reason!.name));
  static String _snake(String s) => s.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');

  @override
  bool operator ==(Object other) => other is NetState && other.kind == kind && other.strength == strength && other.reason == reason;
  @override
  int get hashCode => Object.hash(kind, strength, reason);
  @override
  String toString() => '$wire${strength == null ? '' : '/${strength!.name}'}${reason == null ? '' : ' ($reasonWire)'}';
}

/// Maps an exception / status from a Work-Force request to a reason (null = success).
NetReason? reasonForError(Object? error, {int? status}) {
  if (status != null && status >= 500) return NetReason.http5xx;
  if (error == null) return null;
  final t = '${error.runtimeType} $error'.toLowerCase();
  if (t.contains('timeout') || t.contains('timed out')) return NetReason.timeout;
  if (t.contains('handshake') || t.contains('certificate') || t.contains('tls') || t.contains('ssl')) return NetReason.tls;
  if (t.contains('failed host lookup') || t.contains('no address associated') || t.contains('nodename')) return NetReason.dns;
  if (t.contains('refused') || t.contains('reset by peer') || t.contains('unreachable')) return NetReason.refused;
  if (t.contains('socket') || t.contains('clientexception')) return NetReason.refused;
  return null; // 4xx and app errors say nothing about the network
}

NetStrength? strengthOf(int? level0to4) {
  if (level0to4 == null) return null;
  if (level0to4 >= 3) return NetStrength.strong;
  if (level0to4 == 2) return NetStrength.moderate;
  return NetStrength.weak;
}

/// The pure decision. [serverFailures] = Work-Force request failures in a row (last [serverReason]);
/// [flapsLastMinute] = state changes counted by the caller.
NetState classify(NetFacts f, {int serverFailures = 0, NetReason? serverReason, int flapsLastMinute = 0, int flapLimit = 4}) {
  var t = f.effectiveTransport;
  // Build 97 (A16 23 Nov): Wi-Fi and mobile data switched off, but the facts still named a
  // validated Wi-Fi (the lost network's details) → "Work-Force not reachable" instead of
  // "Mobile data off". With Wi-Fi switched off there is no Wi-Fi network: decide as with none.
  if (t == 'wifi' && f.wifiEnabled == false) t = 'none';
  if (t == 'none') {
    if (f.airplane == true) return const NetState(NetKind.internetOff, reason: NetReason.airplane);
    if (f.cellOutOfService == true) return const NetState(NetKind.noSignal);
    if (f.mobileDataEnabled == false) return const NetState(NetKind.internetOff, reason: NetReason.dataOff);
    if (f.wifiEnabled == false && f.hasSim == false) return const NetState(NetKind.internetOff, reason: NetReason.wifiOff);
    return const NetState(NetKind.noSignal);
  }
  final strength = t == 'wifi' ? strengthOf(f.wifiLevel) : (t == 'cellular' ? strengthOf(f.cellLevel) : null);
  if (f.captive == true) return NetState(NetKind.connectedNoInternet, reason: NetReason.captive, strength: t == 'wifi' ? strength : null);
  if (f.validated == false) return const NetState(NetKind.connectedNoInternet, reason: NetReason.notValidated);
  if (flapsLastMinute > flapLimit) return const NetState(NetKind.unstable, reason: NetReason.flapping);
  if (serverFailures >= 2) return NetState(NetKind.serverUnreachable, reason: serverReason);
  switch (t) {
    case 'wifi': return NetState(NetKind.wifi, strength: strength);
    case 'cellular': return NetState(NetKind.mobile, strength: strength);
    case 'ethernet': return const NetState(NetKind.ethernet);
    default: return const NetState(NetKind.wifi);   // a VPN with an unknown underlying network
  }
}

/// Wording for the "Connected, no internet" case that names the transport.
String labelFor(NetState s, NetFacts f) {
  // iPhone test (30 Oct): the iPhone tells an app nothing about Airplane mode or the SIM / signal —
  // offline it read "No signal" in Airplane mode. With no such facts the honest word is "No connection".
  if (s.kind == NetKind.noSignal && f.airplane == null && f.cellOutOfService == null && f.hasSim == null && f.cellLevel == null) {
    return 'No connection';
  }
  if (s.kind == NetKind.connectedNoInternet && s.reason != NetReason.captive) {
    return f.effectiveTransport == 'wifi' ? 'Wi-Fi, no internet' : (f.effectiveTransport == 'cellular' ? 'Mobile data, no internet' : 'Connected, no internet');
  }
  if (s.kind == NetKind.wifi || s.kind == NetKind.mobile) return s.strength == NetStrength.weak ? s.label : s.label.replaceAll(RegExp(r' \((strong|moderate)\)'), '');
  return s.label;
}

/// Coalescing: a state that lasted less than [minHold] between two equal states is a handover
/// blip — it is dropped. Input/Output are (state, startedAtMs) pairs in time order.
List<MapEntry<NetState, int>> coalesce(List<MapEntry<NetState, int>> seq, {int minHoldMs = 5000}) {
  final out = <MapEntry<NetState, int>>[];
  for (final e in seq) {
    if (out.isNotEmpty && out.last.key == e.key) continue;
    if (out.length >= 2 && e.key == out[out.length - 2].key && e.value - out.last.value < minHoldMs) {
      out.removeLast();
      continue;
    }
    out.add(e);
  }
  return out;
}

/// v10.12 (P1 send): the state fields shared by the NET_STATE event and the heartbeat `network`
/// object (Work-Force §9.5): state, strength, reason top-level; the observed facts in `data`.
Map<String, dynamic> netStateFields(NetState state, NetFacts facts) => {
      'state': state.wire,
      if (state.strength != null) 'strength': state.strength!.name,
      if (state.reasonWire != null) 'reason': state.reasonWire,
      'data': facts.toObserved(),
    };

/// THE wire mapping for a NET_STATE transition (Work-Force §9.4 / §9.5 — change only here).
/// [clientRef] is the local id; it becomes the /events seed (stable on every re-send).
/// [snapshot] = the first state after app start or reboot.
Map<String, dynamic> netStateEnvelope({
  required String clientRef, required NetState state, required NetFacts facts, required String startedAt,
  required int seq, String? bootId, int? elapsedMs, String source = 'os_callback', String? endedAt, bool snapshot = false,
}) =>
    {
      'clientRef': clientRef,
      'type': 'NET_STATE',
      'at': startedAt,
      if (endedAt != null) 'endedAt': endedAt,
      'seq': seq,
      'bootId': bootId,
      'elapsedMs': elapsedMs,
      'source': source,
      'confidence': source == 'os_callback' ? 'verified' : 'estimated',
      if (snapshot) 'snapshot': true,
      ...netStateFields(state, facts),
    };
