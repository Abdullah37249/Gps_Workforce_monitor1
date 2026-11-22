// owner (19 Oct, MASVS): no screenshots, screen recording or recents preview while a sensitive
// screen (payslip, password, selfie, profile, loan/expense) is open. Android FLAG_SECURE is set
// through MainActivity's 'secure' channel. Several secure screens can be stacked (payslip list ->
// detail), so the flag is reference-counted: it is cleared only when the last one closes.
// A missing channel (tests, iOS, old build) is ignored.
//
// Build 97 (D-186 full, owner 23 Nov): the company switch "Allow screenshots in app" (Maps → Settings
// → Mobile app; /config.allowScreenshots, 1.36 — company.allowScreenshots before) set to off blocks
// screenshots and screen recording on EVERY screen, from the start (saved) and at each /config load
// without a restart. On, missing (1.35 server) or no /config yet → allowed everywhere.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SecureScreen {
  SecureScreen._();

  static const MethodChannel channel = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/secure');

  static int _count = 0;

  /// owner (14 Nov): true in debug builds (test phones); release builds always protect.
  static bool allowScreenshots = kDebugMode;

  /// owner (18 Nov): company setting "Allow screenshots in app" (/config company.allowScreenshots).
  /// Default yes: a missing field, an old server or no /config yet never blocks screenshots.
  static bool companyAllows = true;
  static const String prefKey = 'wf_allow_screenshots';

  /// Build 97: the whole app is protected (company switch off, not a debug build).
  static bool get blocksAll => !allowScreenshots && !companyAllows;

  /// Read the saved company setting at start-up (before any screen opens); off → protected now.
  static void load(SharedPreferences prefs) {
    companyAllows = prefs.getBool(prefKey) ?? true;
    if (blocksAll) unawaited(_invoke(true));
  }

  /// Pure: the switch from /config — top-level allowScreenshots (1.36), else company.allowScreenshots;
  /// anything but false allows.
  static bool allowsFrom(Object? cfg) {
    if (cfg is! Map) return true;
    final top = cfg['allowScreenshots'];
    if (top is bool) return top;
    final c = cfg['company'];
    final v = c is Map ? c['allowScreenshots'] : null;
    return v is bool ? v : true;
  }

  /// Apply /config ([cfg] = the whole /config): saved for the next start, and the app follows it at once.
  static Future<void> applyConfig(SharedPreferences prefs, Object? cfg) async {
    final allow = allowsFrom(cfg);
    await prefs.setBool(prefKey, allow);
    if (allow == companyAllows) return;
    companyAllows = allow;
    if (!allowScreenshots) await _invoke(!allow);
  }

  /// How many secure screens are open now (also read by the UI-stuck report, Audit 23 Oct F10-04).
  static int get count => _count;

  @visibleForTesting
  static void resetForTest() {
    _count = 0;
    allowScreenshots = false;
    companyAllows = false;
  }

  /// A sensitive screen opened / closed (counted for the UI-stuck report). Build 97: the protection
  /// itself is app-wide — with the company switch off the whole window is already protected (load /
  /// applyConfig) and stays so when a sensitive screen closes; with it on nothing is blocked.
  /// Debug builds never block (owner 14 Nov: screenshots on the test phones).
  static void on() => _count++;

  static void off() {
    if (_count > 0) _count--;
  }

  static Future<void> _invoke(bool secure) async {
    try {
      await channel.invokeMethod<void>('secure', secure);
    } catch (_) {
      // channel missing or not Android: nothing to protect with, stay silent
    }
  }
}

/// Mix into the State of a sensitive screen.
mixin SecureScreenMixin<T extends StatefulWidget> on State<T> {
  @override
  void initState() {
    super.initState();
    SecureScreen.on();
  }

  @override
  void dispose() {
    SecureScreen.off();
    super.dispose();
  }
}
