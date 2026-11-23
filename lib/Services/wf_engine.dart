import 'dart:convert';
// wf_engine.dart — which tracking engine records this shift (MOBILE_API §37 "Engine").
//
// Step 1 (10 Nov): every point, heartbeat and clock-in says which engine recorded it.
// Stage 1 (owner "go ahead", 14 Nov): the new native engine (WfFusedEngine.kt, Fused provider,
// activity recognition, stationary anchor) runs when the server says so for this employee:
//   /config.engine = {android, ios, changedAt}, resolved per employee (test override > company > old).
//   The engine is fixed for a shift AT CLOCK-IN (cached /config, then the clock-in reply's
//   engine {android, ios} is the truth for that session). A change mid-shift waits for the next
//   clock-in. iPhone stays on the old engine (iPhone engine parked).
// The engine in force is kept in prefs (`wf_engine_active`), read by the native service and by every
// Dart engine of the app (screen, background tracker, headless senders).
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_policy.dart';

class WfEngine {
  WfEngine._();

  static const String legacy = 'old';   // server's name for the old engine (/config.engine)
  static const String legacyVersion = '1';
  static const String fused = 'new';    // the server counts anything but old/legacy as new
  static const String fusedVersion = '1.0.0';
  static const String kActive = 'wf_engine_active';

  static String _active = legacy;

  /// The engine recording now (as last loaded from prefs in this Dart engine).
  static String get current => _active;
  static String get currentVersion => _active == fused ? fusedVersion : legacyVersion;
  static bool get isNew => _active == fused;

  /// Reads the engine in force (other Dart engines may have set it). Called by [WfPolicy.reload].
  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _active = p.getString(kActive) == fused ? fused : legacy;
    } catch (_) {}
  }

  /// Pure: the server understands engine fields — its /config has an `engine` block.
  static bool supportedBy(Map<String, dynamic>? cfg) => cfg?['engine'] is Map;

  /// Pure: the engine the server asks this phone to run ("new" only for Android and only when said).
  static String wanted(dynamic engineBlock, {bool android = true}) {
    if (!android || engineBlock is! Map) return legacy;
    return '${engineBlock['android'] ?? ''}' == fused ? fused : legacy;
  }

  /// Pure: {engine, engineVersion} for a request, or {} while the server does not know them.
  static Map<String, String> fieldsFor(Map<String, dynamic>? cfg, {String? engine, String? version}) {
    if (!supportedBy(cfg)) return const {};
    final e = engine ?? current;
    return {'engine': e, 'engineVersion': version ?? (e == fused ? fusedVersion : legacyVersion)};
  }

  static Map<String, String> get fields => fieldsFor(WfPolicy.snapshot);

  static Future<void> _set(String e) async {
    _active = e;
    try { await (await SharedPreferences.getInstance()).setString(kActive, e); } catch (_) {}
  }

  /// At clock-in (before tracking starts): the engine from the cached /config — works offline.
  static Future<void> decideAtClockIn() async {
    await WfPolicy.ensureLoaded();
    await _set(wanted(WfPolicy.snapshot?['engine'], android: Platform.isAndroid));
  }

  /// The clock-in reply's engine is the truth for this session. Returns true when it differs from
  /// what was started (the native service picks it up at its next start; never mid-shift otherwise).
  static Future<bool> fromClockInReply(Map? reply, {bool? android}) async {
    final b = reply?['engine'];
    if (b is! Map) return false;
    final e = wanted(b, android: android ?? Platform.isAndroid);
    if (e == _active) return false;
    await _set(e);
    return true;
  }

  /// At clock-out: nothing to keep — the next clock-in decides again.
  static Future<void> clearAtClockOut() async {
    await _set(legacy);
    try { (await SharedPreferences.getInstance()).remove(kConsent); } catch (_) {}
  }

  /// §39: engineConsent {asked, granted, at} on the clock-in — only when the permission was asked
  /// at this clock-in (the server keeps the first answer and never refuses a clock-in for it).
  static const String kConsent = 'wf_engine_consent';

  static Map<String, dynamic> consentBody({required bool granted, required DateTime at}) =>
      {'asked': true, 'granted': granted, 'at': at.toUtc().toIso8601String()};

  static Future<void> rememberConsent(bool granted, DateTime at) async {
    try { await (await SharedPreferences.getInstance()).setString(kConsent, jsonEncode(consentBody(granted: granted, at: at))); } catch (_) {}
  }

  /// Clock-in body fields: {engineConsent: …} when something was asked, else empty.
  static Future<Map<String, dynamic>> consentFields() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(kConsent);
      if (raw == null) return const {};
      return {'engineConsent': jsonDecode(raw)};
    } catch (_) {
      return const {};
    }
  }
}
