// ═════════════════════════════════════════════════════════════════════════════
// WfLive — the live feed (v10.3, D-101, MOBILE_API.md §22.2)
//
// While clocked in: only the NEWEST position every network.live.intervalSeconds (or the
// `next.liveSeconds` of the last reply), for the live map and instant geofence alerts. It is
// not the record (every point still goes through the history uploads): a live position that
// fails is dropped, never queued. Transport from /config.network.live, switched live when the
// config changes (Super Admin → Settings → Phones & network), no app update:
//   • https — POST {apiBase}/live → { ok, outside, next }
//   • mqtt  — one connection to live.mqtt.url (wss://… = MQTT over WebSocket on 443,
//             mqtts://… = MQTT over TLS), clientId / username from the config, the sign-in token
//             as password; publish the JSON (+ "install") to the phone's own topic, QoS from the
//             config, not retained. Broker unreachable for 60 s → live.fallback (https) until it
//             connects again; reconnects with the back-off of §22.1.
//   • off   — nothing.
// Runs in the isolate that records points (the app, or the shift service when the app is closed).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_beacon_service.dart';
import 'wf_api.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'wf_auth.dart';
import 'wf_network.dart';
import 'wf_pacing.dart';
import 'wf_tls.dart';

class WfLive {
  WfLive._();
  static final WfLive instance = WfLive._();

  Timer? _timer;
  bool _running = false;
  bool _busy = false;
  String _owner = 'app';

  // mqtt
  MqttServerClient? _client;
  String? _clientKey;          // url|clientId|username of the current connection
  bool _connecting = false;
  DateTime? _mqttDownSince;
  int _mqttAttempt = 0;
  DateTime? _nextMqttTry;

  /// What is used right now (for the status line / tests): https | mqtt | off.
  final ValueNotifier<String> transportNow = ValueNotifier<String>('off');

  /// Start (idempotent) while clocked in. [owner] 'app' or 'service' (shift foreground service).
  void start({String owner = 'app'}) {
    _owner = owner;
    WfNetwork.changed.removeListener(_onConfig);
    WfNetwork.changed.addListener(_onConfig);
    if (_running) return;
    _running = true;
    _schedule(const Duration(seconds: 2));
  }

  /// Clock-out, sign-out: stop and close the broker connection.
  Future<void> stop() async {
    _running = false;
    _timer?.cancel();
    _timer = null;
    transportNow.value = 'off';
    await _disconnect();
  }

  void _onConfig() {
    // transport / broker changed: drop the old connection, the next tick uses the new settings
    final live = WfNetwork.live;
    final key = _keyOf(live);
    if (_client != null && key != _clientKey) unawaited(_disconnect());
    _mqttDownSince = null;
    _mqttAttempt = 0;
    _nextMqttTry = null;
    if (_running) _schedule(const Duration(seconds: 1));
  }

  void _schedule(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, () async {
      await _tick();
      if (_running) _schedule(Duration(milliseconds: (WfNetwork.liveSeconds * 1000).round()));
    });
  }

  Future<bool> _clockedIn(SharedPreferences prefs) async {
    await prefs.reload();
    final flags = [
      for (final k in const ['flutter.isClockedIn', 'flutter.clockedIn', 'isClockedIn', 'clockedIn', 'prefIsClockedIn'])
        if (prefs.get(k) is bool) prefs.getBool(k)!,
    ];
    return flags.isNotEmpty && flags.every((v) => v);
  }

  /// Only the isolate holding the tracking lease sends the live feed (no double feed).
  bool _mine(SharedPreferences prefs) {
    try {
      final raw = prefs.getString('wf_tracking_lease');
      if (raw == null) return _owner == 'app';
      final j = jsonDecode(raw) as Map;
      final fresh = (j['until'] as num).toInt() > DateTime.now().millisecondsSinceEpoch;
      return !fresh || j['owner'] == _owner;
    } catch (_) {
      return _owner == 'app';
    }
  }

  Future<void> _tick() async {
    if (_busy) return;
    _busy = true;
    try {
      await WfNetwork.load();
      final prefs = await SharedPreferences.getInstance();
      if (!await _clockedIn(prefs) || await WfAuth.token() == null) {
        transportNow.value = 'off';
        await _disconnect();
        return;
      }
      if (!_mine(prefs)) return;
      if (prefs.getBool('isOnBreak') ?? false) return;   // v10.5: no live feed during a break
      final live = WfNetwork.live;
      final configured = '${live['transport'] ?? 'https'}';
      if (configured == 'mqtt') await _ensureMqtt(live);
      final now = liveTransportNow(configured: configured, fallback: '${live['fallback'] ?? 'https'}',
          mqttConnected: _isConnected, mqttDownSince: _mqttDownSince, now: DateTime.now());
      transportNow.value = now;
      if (now == 'off') return;
      final body = await _position();
      if (body == null) return;                                  // no fresh fix: nothing this time
      if (now == 'mqtt') {
        if (_isConnected) _publish(live, body);                    // otherwise dropped (still within the 60 s)
      } else {
        await _postHttps(body);
      }
    } catch (e) {
      debugPrint('⚠️ [LIVE] $e — position dropped');
    } finally {
      _busy = false;
    }
  }

  /// The newest position (a quick fix; the last known one if GPS is slow).
  /// v10.5 (audit 12): the tracker's last fix (LocationBulkTracker) — no GPS request of its own.
  /// Only when the tracker has nothing recent (e.g. it just started) the phone's last known fix.
  Future<Map<String, dynamic>?> _position() async {
    final f = await LocationBulkTracker.lastFix(maxAge: const Duration(seconds: 120));
    double? lat = f?.lat, lng = f?.lng, acc = f?.acc;
    bool mock = f?.mock ?? false;
    DateTime? at = f?.at;
    if (f == null) {
      try {
        final p = await Geolocator.getLastKnownPosition();
        if (p != null && DateTime.now().difference(p.timestamp).inSeconds <= 120) {
          lat = p.latitude; lng = p.longitude; acc = p.accuracy; mock = p.isMocked; at = p.timestamp;
        }
      } catch (_) {}
    }
    if (lat == null || lng == null || at == null || (lat.abs() < 0.001 && lng.abs() < 0.001)) return null;
    int? battery;
    try { battery = await Battery().batteryLevel; } catch (_) {}
    return {
      'at': at.toUtc().toIso8601String(), 'lat': lat, 'lng': lng, 'accuracyM': acc,
      'speedMps': null, 'bearing': null,
      'battery': battery, 'charging': null, 'mock': mock,
    };
  }

  Future<void> _postHttps(Map<String, dynamic> body) async {
    try {
      // Pixel D-132 test (19 Oct): a tick that started before a sign-out must not post without a
      // token (the server can only answer a vague TOKEN_INVALID) — checked right before sending
      if (await WfAuth.token() == null) return;
      final path = '${WfNetwork.live['path'] ?? '/live'}';
      final r = await WfApi.post(path.startsWith('/') ? path : '/live', body).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        try { WfNetwork.applyNext((jsonDecode(r.body) as Map)['next']); } catch (_) {}
      }
      // anything else: dropped (the history uploads carry the record)
    } on SocketException {
      // offline: dropped
    } on TimeoutException {
      // dropped
    }
  }

  // ── MQTT ──────────────────────────────────────────────────────────────────

  bool get _isConnected => _client?.connectionStatus?.state == MqttConnectionState.connected;

  String _keyOf(Map live) {
    final m = live['mqtt'] is Map ? live['mqtt'] as Map : const {};
    return '${live['transport']}|${m['url']}|${m['clientId']}|${m['username']}';
  }

  Future<void> _ensureMqtt(Map<String, dynamic> live) async {
    if (_isConnected || _connecting) return;
    final now = DateTime.now();
    _mqttDownSince ??= now;
    if (_nextMqttTry != null && now.isBefore(_nextMqttTry!)) return;
    final m = live['mqtt'] is Map ? Map<String, dynamic>.from(live['mqtt'] as Map) : const <String, dynamic>{};
    final url = Uri.tryParse('${m['url'] ?? ''}');
    final token = await WfAuth.token();
    // Phase 0 (17 Oct audit M2, Work-Force A10): the sign-in token is the broker password, so the
    // broker must be on this app's own server host (a broker elsewhere needs its own credential)
    final ownHost = url != null &&
        [WfAuth.baseUrl, WfNetwork.base].any((b) => Uri.tryParse(b)?.host.toLowerCase() == url.host.toLowerCase());
    if (url == null || !(url.scheme == 'wss' || url.scheme == 'mqtts') || token == null || !ownHost) {
      _nextMqttTry = now.add(WfNetwork.backoff(_mqttAttempt++));
      return;
    }
    _connecting = true;
    try {
      await _disconnect();
      final install = await SessionBeaconService.installId();
      final clientId = '${m['clientId'] ?? 'wf-$install'}';
      final MqttServerClient c;
      if (url.scheme == 'wss') {
        // MQTT over WebSocket on 443 (works through firewalls that only allow HTTPS)
        c = MqttServerClient.withPort('wss://${url.host}${url.path.isEmpty ? '/mqtt' : url.path}', clientId, url.hasPort ? url.port : 443);
        c.useWebSocket = true;
        c.websocketProtocols = MqttClientConstants.protocolsSingleDefault;
      } else {
        c = MqttServerClient.withPort(url.host, clientId, url.hasPort ? url.port : 8883);
        c.secure = true;
      }
      // owner (19 Oct, MASVS network): the broker (our host, checked above) over the pinned roots —
      // mqtts and the alternate WebSocket use this; the default WebSocket goes through WfTls's HttpOverrides
      final pinned = WfTls.contextFor(url.host);
      if (pinned != null) c.securityContext = pinned;
      c.keepAlivePeriod = (m['keepAliveSeconds'] as num?)?.toInt() ?? 60;
      c.connectTimeoutPeriod = 10000;
      c.autoReconnect = false;            // our own reconnect with back-off + jitter
      c.logging(on: false);
      c.onDisconnected = () { _mqttDownSince ??= DateTime.now(); };
      c.connectionMessage = MqttConnectMessage()
          .withClientIdentifier(clientId)
          .authenticateAs('${m['username'] ?? install}', token)   // password = the sign-in token
          .startClean();
      _client = c;
      _clientKey = _keyOf(live);
      await c.connect();
      if (_isConnected) {
        _mqttDownSince = null;
        _mqttAttempt = 0;
        _nextMqttTry = null;
        debugPrint('✅ [LIVE] MQTT connected ${url.scheme}://${url.host}');
      } else {
        throw const SocketException('mqtt not connected');
      }
    } catch (e) {
      debugPrint('⚠️ [LIVE] MQTT: $e');
      await _disconnect();
      _nextMqttTry = DateTime.now().add(WfNetwork.backoff(_mqttAttempt++));
    } finally {
      _connecting = false;
    }
  }

  void _publish(Map<String, dynamic> live, Map<String, dynamic> body) async {
    try {
      final m = live['mqtt'] is Map ? live['mqtt'] as Map : const {};
      // v10.10 (audit L4): no topic from the server → nothing to publish (was sent to "null")
      final topic = '${m['topic'] ?? ''}'.trim();
      if (topic.isEmpty || topic == 'null') return;
      final payload = jsonEncode({...body, 'install': await SessionBeaconService.installId()});
      final buf = (MqttClientPayloadBuilder()..addUTF8String(payload)).payload!;
      final qos = switch ((m['qos'] as num?)?.toInt() ?? 0) { 1 => MqttQos.atLeastOnce, 2 => MqttQos.exactlyOnce, _ => MqttQos.atMostOnce };
      _client?.publishMessage(topic, qos, buf, retain: false);
    } catch (e) {
      debugPrint('⚠️ [LIVE] publish: $e — dropped');
    }
  }

  Future<void> _disconnect() async {
    final c = _client;
    _client = null;
    _clientKey = null;
    try { c?.disconnect(); } catch (_) {}
  }
}
