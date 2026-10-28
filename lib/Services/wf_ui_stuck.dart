// ═══════════════════════════════════════════════════════════════════════════
// wf_ui_stuck.dart — v10.10 (owner point 11): taps that get no answer are reported as "UI stuck".
//
// Only when /config.uiStuck.enabled is true (off until the server sends it):
//   uiStuck { enabled, taps (default 4), withinSec (default 2), spinnerSec (default 8) }
//   • Detection: a global pointer route counts taps; [taps] taps within [withinSec] on the same
//     spot (≤ 32 px apart) while the screen (route) stays the same = stuck; or a loading
//     indicator (AppBusyMarker) on screen for longer than [spinnerSec] (MOBILE_API §28).
//   • Screenshot: the app's own top screen only (the route's RepaintBoundary), never other apps.
//     No screenshot on sign-in, password, selfie / face / camera and permission screens.
//   • Sent: POST /files kind ui_stuck (PNG ≤ 1 MB, only when online), then the event
//     UI_STUCK { screen, taps, seconds, lastAction, appVersion, online, screenshotFileId? }
//     through the offline event queue (consent-gated). At most one per screen every 5 minutes.
//   • If the server refuses the file kind, reports go on without a screenshot; if it refuses the
//     event, reporting stops until the config changes (configVersion).
// Started from WfAppSession.init(), so main.dart is unchanged. Nothing here touches GPS.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/app_busy.dart';
import 'wf_api.dart';
import 'wf_perf.dart';
import '../ui/secure_screen.dart';

/// The /config.uiStuck rules (defaults: off).
class UiStuckRules {
  final bool enabled;
  final int taps;
  final int withinSec;
  final int spinnerSec;
  const UiStuckRules({this.enabled = false, this.taps = 4, this.withinSec = 2, this.spinnerSec = 8});

  factory UiStuckRules.of(Map<String, dynamic>? cfg) {
    final u = cfg?['uiStuck'];
    if (u is! Map) return const UiStuckRules();
    int n(dynamic v, int d, int lo, int hi) {
      final x = v is num ? v.toInt() : int.tryParse('$v');
      return x == null ? d : x.clamp(lo, hi);
    }
    return UiStuckRules(
      enabled: u['enabled'] == true,
      taps: n(u['taps'], 4, 3, 20),
      withinSec: n(u['withinSec'], 2, 1, 10),
      spinnerSec: n(u['spinnerSec'], 8, 3, 120),
    );
  }
}

/// Pure tap counter: true when [rules.taps] taps fall within [rules.withinSec] on one spot and
/// one screen.
class UiStuckDetector {
  final UiStuckRules rules;
  final List<(DateTime, Offset, String)> _taps = [];
  UiStuckDetector(this.rules);

  static const double sameSpotPx = 32;

  bool tap(DateTime at, Offset pos, String screen) {
    _taps.removeWhere((t) =>
        at.difference(t.$1) > Duration(seconds: rules.withinSec) ||
        t.$3 != screen ||
        (t.$2 - pos).distance > sameSpotPx);
    _taps.add((at, pos, screen));
    if (_taps.length >= rules.taps) {
      _taps.clear();
      return true;
    }
    return false;
  }

  int get pending => _taps.length;
}

class WfUiStuck {
  WfUiStuck._();

  static const String _kLastByScreen = 'wf_ui_stuck_last';
  static const String _kOffVersion = 'wf_ui_stuck_off_version';
  static const Duration perScreen = Duration(minutes: 5);

  static UiStuckRules _rules = const UiStuckRules();
  static UiStuckDetector? _detector;
  static bool _started = false;
  static bool _reporting = false;
  static String _lastAction = '';
  static String? _configVersion;
  static Timer? _spinnerTimer;
  static DateTime? _spinnerReportedFor;

  /// True while the company has the report switched on.
  static bool get enabled => _rules.enabled;

  /// Shown under the consent notice while [enabled].
  static const String consentNote =
      'If the app seems stuck (several taps with no answer), a picture of this app\'s screen may be '
      'sent to your company to fix the problem. Other apps, sign-in and selfie screens are never included.';

  /// Screens never photographed (matched against the route name, lower case).
  // Audit 23 Oct (F10-04): also salary / loan / expense / profile / documents / self-service.
  static const List<String> privateScreens = [
    'login', 'sign', 'password', 'selfie', 'face', 'camera', 'code', 'permission', 'consent',
    'salary', 'payslip', 'slip', 'loan', 'advance', 'expense', 'claim', 'profile',
    'document', 'selfservice', 'self_service',
  ];

  /// Pure: may this screen be photographed?
  static bool screenshotAllowed(String screen) {
    final s = screen.toLowerCase();
    return !privateScreens.any(s.contains);
  }

  /// Pure: is [screen] allowed to report again, given the last report times?
  static bool dueFor(String screen, Map<String, dynamic> lastByScreen, DateTime now) {
    final last = DateTime.tryParse('${lastByScreen[screen] ?? ''}');
    return last == null || now.difference(last) >= perScreen;
  }

  static void start() {
    if (_started) return;
    _started = true;
    unawaited(reloadRules());
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  /// Re-reads /config.uiStuck (call after a config refresh).
  static Future<void> reloadRules() async {
    try {
      final cfg = await WfConfig.cached();
      _configVersion = '${cfg?['configVersion'] ?? ''}';
      final prefs = await SharedPreferences.getInstance();
      final offFor = prefs.getString(_kOffVersion);
      var r = UiStuckRules.of(cfg);
      if (offFor != null && offFor == _configVersion) r = const UiStuckRules();   // refused: wait for a new config
      _rules = r;
      _detector = r.enabled ? UiStuckDetector(r) : null;
      _spinnerTimer?.cancel();
      _spinnerTimer = r.enabled ? Timer.periodic(const Duration(seconds: 2), (_) => _checkSpinner()) : null;
    } catch (_) {}
  }

  static String _screen() {
    final r = Get.currentRoute;
    return r.isEmpty ? '/' : r;
  }

  static void _onPointer(PointerEvent e) {
    if (e is! PointerUpEvent) return;
    final screen = _screen();
    _lastAction = 'tap ${e.position.dx.round()},${e.position.dy.round()} on $screen';
    final d = _detector;
    if (d == null || _reporting) return;
    if (d.tap(DateTime.now(), e.position, screen)) unawaited(_report(screen));
  }

  /// A loading indicator on screen for longer than spinnerSec counts as stuck (once per spinner).
  static void _checkSpinner() {
    if (_reporting || _detector == null) return;
    final since = AppBusy.longestSince();
    if (since == null || since == _spinnerReportedFor) return;
    if (!AppBusy.stuckFor(since, Duration(seconds: _rules.spinnerSec), DateTime.now())) return;
    _spinnerReportedFor = since;
    unawaited(_report(_screen(), spinnerSeconds: DateTime.now().difference(since).inSeconds));
  }

  static Future<void> _report(String screen, {int? spinnerSeconds}) async {
    _reporting = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      Map<String, dynamic> last = {};
      try { last = Map<String, dynamic>.from(jsonDecode(prefs.getString(_kLastByScreen) ?? '{}') as Map); } catch (_) {}
      final now = DateTime.now();
      if (!dueFor(screen, last, now)) return;
      last[screen] = now.toIso8601String();
      await prefs.setString(_kLastByScreen, jsonEncode(last));

      String version = '';
      try {
        final p = await PackageInfo.fromPlatform();
        version = '${p.version}+${p.buildNumber}';
      } catch (_) {}

      String? fileId;
      var online = true;
      // Audit 23 Oct (F10-04): never while a FLAG_SECURE screen is open (route names can be stale)
      if (screenshotAllowed(screen) && SecureScreen.count == 0) {
        final png = await _screenshot();
        if (png != null) {
          try {
            fileId = await WfApi.uploadFile(png, kind: 'ui_stuck', seed: 'ui_stuck|$screen|${now.millisecondsSinceEpoch}', at: now);
          } on WfApiError catch (e) {
            // §28: 409 UI_STUCK_OFF = the company switched it off → stop (the event would be refused
            // too); 400 = too big / wrong type → this report goes without a picture.
            if (e.code == 'UI_STUCK_OFF') {
              await refusedForGood();
              return;
            }
          } catch (_) {
            online = false;   // no internet: the report goes without a picture
          }
        }
      }
      await WfApi.eventPostQueued('UI_STUCK', {
        'screen': screen,
        if (WfPerf.currentScreen != null) 'screenKey': WfPerf.currentScreen,   // APP-3b (29 Oct): the §36 name
        'taps': spinnerSeconds == null ? _rules.taps : 0,
        'seconds': spinnerSeconds ?? _rules.withinSec,
        'lastAction': spinnerSeconds == null ? _lastAction : 'loading for ${spinnerSeconds}s after: $_lastAction',
        'appVersion': version,
        'online': online,
        if (fileId != null) 'screenshotFileId': fileId,
        'at_utc': now.toUtc().toIso8601String(),
      });
    } catch (e) {
      debugPrint('⚠️ [UiStuck] $e');
    } finally {
      _reporting = false;
    }
  }

  /// The server refused UI_STUCK for good: stop until the config changes.
  static Future<void> refusedForGood() async {
    try {
      await (await SharedPreferences.getInstance()).setString(_kOffVersion, _configVersion ?? '');
      _detector = null;
    } catch (_) {}
  }

  /// PNG of the top screen of our app (≤ 1 MB, scaled down if needed), or null.
  static Future<Uint8List?> _screenshot() async {
    try {
      final boundary = _topBoundary();
      if (boundary == null || !boundary.hasSize) return null;
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final dpr = view.devicePixelRatio;
      for (final ratio in [dpr * 0.6, dpr * 0.4, dpr * 0.25]) {
        final img = await boundary.toImage(pixelRatio: ratio);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        if (data == null) return null;
        final bytes = data.buffer.asUint8List();
        if (bytes.length <= 1000 * 1024) return bytes;
      }
    } catch (_) {}
    return null;
  }

  /// The last full-screen RenderRepaintBoundary in the tree (the top route's).
  static RenderRepaintBoundary? _topBoundary() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return null;
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final screen = view.physicalSize / view.devicePixelRatio;
    RenderRepaintBoundary? found;
    void visit(Element e) {
      final ro = e.renderObject;
      if (ro is RenderRepaintBoundary && ro.hasSize &&
          ro.size.width >= screen.width - 1 && ro.size.height >= screen.height * 0.8) {
        found = ro;
      }
      e.visitChildElements(visit);
    }
    root.visitChildElements(visit);
    return found;
  }
}
