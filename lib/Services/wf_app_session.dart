// ═══════════════════════════════════════════════════════════════════════════
// wf_app_session.dart — v10.10 (MOBILE_API §9.2, Work-Force request): "Time on app".
//
// One APP_SESSION event per foreground stretch of OUR app:
//   data { seconds, startedAt, endedAt } (ISO UTC), at = endedAt.
//
//   • A stretch starts when the app is shown (resumed) and ends when it is hidden, paused or
//     closed. "inactive" alone (a dialog, a permission prompt, the notification shade) does not
//     end it.
//   • seconds come from a Stopwatch (monotonic), so a phone clock change during the stretch does
//     not change them; endedAt = startedAt + seconds.
//   • The open stretch is saved every 30 s. If the app is killed while shown, the next launch
//     closes it at the last save (a lower bound, never invented time).
//   • Stretches under 2 s are not sent. Nothing is recorded without consent (D-86; the queued
//     event path checks it).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_config_refresher.dart';
import 'wf_ui_stuck.dart';

class WfAppSession {
  WfAppSession._();

  static const String kOpen = 'wf_app_session_open';
  static const int minSeconds = 2;
  static const Duration checkpointEvery = Duration(seconds: 30);

  static AppLifecycleListener? _listener;
  static Stopwatch? _sw;
  static DateTime? _startedAt;
  static Timer? _checkpoint;
  // v10.10 (Work-Force): the first stretch starts when the user launched the app (main()), so the
  // splash and start-up time count too — not when Home appears.
  static Stopwatch? _launchSw;
  static DateTime? _launchAt;

  /// Call first thing in main() (UI launch only; background entry points don't call it).
  static void markLaunch() {
    _launchSw ??= Stopwatch()..start();
    _launchAt ??= DateTime.now().toUtc();
  }

  /// Pure: the event body for a stretch, or null when it is too short to send.
  static Map<String, dynamic>? body(DateTime startedAt, int seconds) {
    if (seconds < minSeconds) return null;
    final s = startedAt.toUtc();
    final e = s.add(Duration(seconds: seconds));
    return {
      'seconds': seconds,
      'startedAt': s.toIso8601String(),
      'endedAt': e.toIso8601String(),
      'at_utc': e.toIso8601String(),
    };
  }

  /// Pure: the stretch left open by a killed app (saved JSON), closed at its last save.
  static Map<String, dynamic>? fromSaved(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map;
      final st = DateTime.tryParse('${m['startedAt'] ?? ''}');
      final sec = (m['seconds'] as num?)?.toInt() ?? 0;
      if (st == null || sec < 0) return null;
      return body(st, sec);
    } catch (_) {
      return null;
    }
  }

  /// Call once after runApp. Closes a stretch left by a killed app, then starts the current one.
  static Future<void> init() async {
    if (_listener != null) return;
    WfConfigRefresher.start();   // v10.10 (week 2): /config on resume and every 5 min
    WfUiStuck.start();           // v10.10 (owner point 11): off until /config.uiStuck.enabled
    try {
      final prefs = await SharedPreferences.getInstance();
      final left = fromSaved(prefs.getString(kOpen));
      await prefs.remove(kOpen);
      if (left != null) await WfApi.eventPostQueued('APP_SESSION', left);
    } catch (_) {}
    _listener = AppLifecycleListener(onStateChange: (s) {
      switch (s) {
        case AppLifecycleState.resumed:
          _start();
          break;
        case AppLifecycleState.hidden:
        case AppLifecycleState.paused:
        case AppLifecycleState.detached:
          unawaited(_end());
          break;
        case AppLifecycleState.inactive:
          break;   // dialogs, prompts, notification shade: same stretch
      }
    });
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed ||
        WidgetsBinding.instance.lifecycleState == null) {
      _start();
    } else {
      // left before start-up finished: the launch time must not stretch over time in the background
      _launchSw = null;
      _launchAt = null;
    }
  }

  static void _start() {
    if (_sw != null) return;   // already running (resume after inactive)
    final launchSw = _launchSw, launchAt = _launchAt;
    _launchSw = null;
    _launchAt = null;
    if (launchSw != null && launchAt != null) {
      _sw = launchSw;          // first stretch: from the launch, splash included
      _startedAt = launchAt;
    } else {
      _sw = Stopwatch()..start();
      _startedAt = DateTime.now().toUtc();
    }
    _checkpoint?.cancel();
    _checkpoint = Timer.periodic(checkpointEvery, (_) => unawaited(_save()));
    unawaited(_save());
  }

  static Future<void> _save() async {
    final sw = _sw, st = _startedAt;
    if (sw == null || st == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kOpen, jsonEncode({'startedAt': st.toIso8601String(), 'seconds': sw.elapsed.inSeconds}));
    } catch (_) {}
  }

  static Future<void> _end() async {
    final sw = _sw, st = _startedAt;
    if (sw == null || st == null) return;
    _sw = null;
    _startedAt = null;
    _checkpoint?.cancel();
    _checkpoint = null;
    sw.stop();
    final sec = sw.elapsed.inSeconds;
    final b = body(st, sec);
    try {
      final prefs = await SharedPreferences.getInstance();
      // The final length is saved first: if the app is killed while sending, the next launch
      // sends the same body (same clientRef seed, so the server keeps one).
      await prefs.setString(kOpen, jsonEncode({'startedAt': st.toIso8601String(), 'seconds': sec}));
      if (b != null) await WfApi.eventPostQueued('APP_SESSION', b);
      await prefs.remove(kOpen);
    } catch (_) {}
  }
}
