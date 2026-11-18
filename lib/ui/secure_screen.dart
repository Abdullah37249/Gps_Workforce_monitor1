// owner (19 Oct, MASVS): no screenshots, screen recording or recents preview while a sensitive
// screen (payslip, password, selfie, profile, loan/expense) is open. Android FLAG_SECURE is set
// through MainActivity's 'secure' channel. Several secure screens can be stacked (payslip list ->
// detail), so the flag is reference-counted: it is cleared only when the last one closes.
// A missing channel (tests, iOS, old build) is ignored.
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

  /// Read the saved company setting at start-up (before any screen opens).
  static void load(SharedPreferences prefs) => companyAllows = prefs.getBool(prefKey) ?? true;

  /// Apply /config: saved for the next start, and an open secure screen follows it at once.
  static Future<void> applyConfig(SharedPreferences prefs, Object? company) async {
    final v = company is Map ? company['allowScreenshots'] : null;
    final allow = v is bool ? v : true;
    await prefs.setBool(prefKey, allow);
    if (allow == companyAllows) return;
    companyAllows = allow;
    if (_count > 0 && !allowScreenshots) await _invoke(!allow);
  }

  /// How many secure screens are open now (also read by the UI-stuck report, Audit 23 Oct F10-04).
  static int get count => _count;

  @visibleForTesting
  static void resetForTest() {
    _count = 0;
    allowScreenshots = false;
    companyAllows = false;
  }

  /// A secure screen opened: the first one turns FLAG_SECURE on.
  static void on() {
    _count++;
    if (_count == 1) _send(true);
  }

  /// A secure screen closed: the last one turns FLAG_SECURE off. Extra calls are ignored.
  static void off() {
    if (_count == 0) return;
    _count--;
    if (_count == 0) _send(false);
  }

  static Future<void> _send(bool secure) async {
    // owner (14 Nov): screenshots allowed on the test phones — debug builds never block them.
    // Store (release) builds keep the protection.
    if (allowScreenshots || companyAllows) return;
    await _invoke(secure);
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
