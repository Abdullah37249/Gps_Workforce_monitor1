// ═════════════════════════════════════════════════════════════════════════════
// WfStatus — the ONE ongoing notification while clocked in (v10.3, D-101, MOBILE_API.md §22.4)
//
//   "On duty"                  · "Tracking every 30 s · 3 waiting"
//   "Travelling · Client visit" · "Tracking every 30 s · 0 waiting"
// Interval from /config.tracking, "waiting" = points on the phone not yet accepted (§21.2).
// The text is written to preferences (`wf_status_title` / `wf_status_text`), which the native
// LocationMonitorService shows on its notification, and to the shift foreground service, which
// uses the SAME notification id (1001) and channel — so the phone shows a single notification.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'wf_breaks.dart';
import 'wf_travel.dart';

class WfStatus {
  WfStatus._();

  /// Shared with LocationMonitorService.NOTIFICATION_ID / CHANNEL_ID (one notification).
  static const int notificationId = 1001;
  static const String channelId = 'location_monitor_channel';

  static String _lastTitle = '', _lastText = '';

  static Future<(String, String)> compute() async {
    final prefs = await SharedPreferences.getInstance();
    final every = prefs.getInt('gps_post_interval_seconds') ?? 30;
    var waiting = 0;
    try { waiting = await DBHelper().getUnsentPointCount(); } catch (_) {}
    final travel = WfTravel.current.value;
    // Run 2 (F27): during a break the notice said "On duty · Tracking every 60 s" — tracking is
    // paused then (§8), so it says so.
    if (prefs.getBool(WfBreaks.kOnBreak) ?? false) {
      return (trT('On break', 'في استراحة'), trT('Tracking paused until the break ends', 'التتبع متوقف حتى نهاية الاستراحة'));
    }
    final title = travel != null
        ? trT('Travelling · ${travel['reason'] ?? ''}', 'مسافر · ${travel['reason'] ?? ''}')
        : trT('On duty', 'في العمل');
    final text = trT('Tracking every ${every < 10 ? 10 : every} s · $waiting waiting', 'التتبع كل ${every < 10 ? 10 : every} ث · $waiting بانتظار الإرسال');
    return (title, text);
  }

  /// Refresh both notifications' text (cheap; only posts when it changed).
  static Future<void> refresh() async {
    try {
      final (title, text) = await compute();
      if (title == _lastTitle && text == _lastText) return;
      _lastTitle = title;
      _lastText = text;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('wf_status_title', title);   // native: flutter.wf_status_title
      await prefs.setString('wf_status_text', text);     // native: flutter.wf_status_text
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(notificationTitle: title, notificationText: text);
      }
    } catch (_) {}
  }
}
