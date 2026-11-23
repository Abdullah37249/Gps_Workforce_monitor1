// ═════════════════════════════════════════════════════════════════════════════
// WfSetup — first sign-in set-up (MOBILE_API §30.4, owner 2026-10-16)
//
// Right after a sign-in the phone is not ready to clock in until the server confirms, through
// POST /setup, that permissions, rules, the time check and a first location are in order. The
// gate is the phone's own (the server never refuses a clock record for it). It is set at sign-in
// only, so a phone already in use is never stopped by an update.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'wf_location_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_time_check.dart';

class SetupCheck {
  final String key, text, fix;
  final bool ok, required;
  const SetupCheck({required this.key, required this.ok, required this.required, required this.text, required this.fix});
  factory SetupCheck.fromJson(Map m) => SetupCheck(
        key: '${m['key'] ?? ''}',
        ok: m['ok'] == true,
        required: m['required'] != false,
        text: '${m['text'] ?? ''}',
        fix: '${m['fix'] ?? ''}',
      );
}

class SetupResult {
  final bool ready;
  final List<SetupCheck> checks;
  const SetupResult(this.ready, this.checks);

  /// The first failed required check (null = none).
  SetupCheck? get firstFailed {
    for (final c in checks) {
      if (c.required && !c.ok) return c;
    }
    return null;
  }
}

class WfSetup {
  WfSetup._();

  static const String kRequired = 'wf_setup_required';   // true from sign-in until ready
  static const String kLast = 'wf_setup_last';            // the last /setup reply

  /// Build 97 (23 Nov, DCODE): the server's "ready" of this run, kept in memory too — a reload
  /// that was on its way while it was saved put the old "required" back in memory, and the clock-in
  /// that had just opened the set-up screen stopped (WfPrefsGuard closes that race for every value).
  static bool _readyThisRun = false;

  /// Called after a successful sign-in (and so after a Reset device, which needs one).
  static Future<void> markRequired() async {
    _readyThisRun = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kRequired, true);
    await prefs.remove(kLast);
  }

  static Future<bool> required() async {
    if (_readyThisRun) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kRequired) ?? false;
  }

  @visibleForTesting
  static void resetForTest() => _readyThisRun = false;

  /// Text of the first failed check while set-up is not finished (for the sync line).
  static Future<String?> firstFailedText() async {
    if (!await required()) return null;
    final r = await last();
    return r?.firstFailed?.text ?? 'not checked yet';
  }

  static Future<SetupResult?> last() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(kLast);
      return s == null ? null : parse(s);
    } catch (_) {
      return null;
    }
  }

  /// Pure: a /setup reply.
  static SetupResult? parse(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map) return null;
      return SetupResult(j['ready'] == true,
          [for (final c in (j['checks'] as List? ?? const [])) if (c is Map) SetupCheck.fromJson(c)]);
    } catch (_) {
      return null;
    }
  }

  /// Pure: the §30.4 location value.
  static String locationValue({required bool always, required bool whileUsing}) =>
      always ? 'always' : (whileUsing ? 'while_using' : 'denied');

  /// Owner (21 Oct, Pixel): the check still running (null = none). The first clock-in after a
  /// fresh start left the set-up screen before its check (a GPS fix of up to 25 s) had answered;
  /// the check then cleared the gate in the background, but the tap had already given up silently.
  /// [SetupScreen.open] waits for it, and a second check while one runs joins it.
  static Future<SetupResult?>? inFlight;

  /// Reads what the phone can tell now and sends it. Null = not sent (no internet / error).
  static Future<SetupResult?> check() {
    final running = inFlight;
    if (running != null) return running;
    final f = _check();
    inFlight = f;
    f.whenComplete(() { if (identical(inFlight, f)) inFlight = null; });
    return f;
  }

  static Future<SetupResult?> _check() async {
    final body = <String, dynamic>{};
    try {
      final always = (await Permission.locationAlways.status).isGranted;
      final whileUsing = (await Permission.locationWhenInUse.status).isGranted;
      body['permissions'] = {
        'location': locationValue(always: always, whileUsing: whileUsing),
        'notifications': (await Permission.notification.status).isGranted,
        'batteryUnrestricted': (await Permission.ignoreBatteryOptimizations.status).isGranted,
        'camera': (await Permission.camera.status).isGranted,
        'activity': (await Permission.activityRecognition.status).isGranted,
      };
    } catch (_) {}
    final cfg = await WfConfig.cached();
    final prefs = await SharedPreferences.getInstance();
    body['configVersion'] = WfApi.heartbeatConfigVersion(cfg?['configVersion'], prefs.getString(WfConfig.kEtag));
    try {
      final t = await WfTimeCheck.run();
      body['time'] = {'offsetMs': t.offsetMs, 'autoTime': t.autoTime, 'autoZone': t.autoZone};
    } catch (_) {}
    try {
      if (await Geolocator.isLocationServiceEnabled()) {
        final p = await Geolocator.getCurrentPosition(
            locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 25)));
        body['firstFix'] = {'at': p.timestamp.toUtc().toIso8601String(), 'accuracyM': p.accuracy, 'mock': p.isMocked};
      }
    } catch (_) {}
    try {
      final r = await WfApi.post('/setup', body);
      if (r.statusCode != 200) return null;
      final res = parse(r.body);
      if (res == null) return null;
      if (res.ready) _readyThisRun = true;
      await prefs.setString(kLast, r.body);
      if (res.ready) await prefs.setBool(kRequired, false);
      return res;
    } catch (e) {
      debugPrint('⚠️ [SETUP] $e');
      return null;
    }
  }
}
