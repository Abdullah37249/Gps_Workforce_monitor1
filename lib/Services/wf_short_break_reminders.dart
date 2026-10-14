// ═══════════════════════════════════════════════════════════════════════════
// wf_short_break_reminders.dart — run 2 (F26, owner's ruling): a short break reminds, then ends.
//
//   limit − 2 min  → "2 minutes of your break left"
//   limit          → "Your break time is over — end your break"
//   limit + 5 min  → the app ends it (BREAK_END at that moment, data.autoEnded = true, no selfie)
//
// The reminders are scheduled at break start (they ring even when the app is closed) and
// cancelled when the break ends.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

const Duration kShortBreakAutoEndAfter = Duration(minutes: 5);
const Duration kShortBreakWarnBefore = Duration(minutes: 2);

/// Pure: when the app ends a short break whose limit is [plannedEnd].
DateTime shortBreakAutoEndAt(DateTime plannedEnd) => plannedEnd.add(kShortBreakAutoEndAfter);

/// Pure: the reminders to schedule (only those still ahead of [now]).
List<({int id, DateTime at, String title, String body})> shortBreakReminders(DateTime plannedEnd, DateTime now) => [
      (id: WfShortBreakReminders.idWarn, at: plannedEnd.subtract(kShortBreakWarnBefore),
          title: '2 minutes of your break left', body: 'Get ready to end your break.'),
      (id: WfShortBreakReminders.idOver, at: plannedEnd,
          title: 'Your break time is over',
          body: 'Open the app and end your break. It ends by itself in 5 minutes.'),
    ].where((r) => r.at.isAfter(now)).toList();

class WfShortBreakReminders {
  WfShortBreakReminders._();

  static const int idWarn = 7301, idOver = 7302;
  static const String _channel = 'wf_short_break';
  static bool _tzReady = false;

  static Future<void> schedule(DateTime plannedEnd) async {
    try {
      if (!_tzReady) { tz_data.initializeTimeZones(); _tzReady = true; }
      final plugin = FlutterLocalNotificationsPlugin();   // initialised by the app at start (home screen)
      await plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.createNotificationChannel(
          const AndroidNotificationChannel(_channel, 'Short breaks', description: 'Your short break is ending', importance: Importance.max));
      for (final r in shortBreakReminders(plannedEnd, DateTime.now())) {
        Future<void> at(AndroidScheduleMode mode) => plugin.zonedSchedule(r.id, r.title, r.body, tz.TZDateTime.from(r.at, tz.local),
            const NotificationDetails(android: AndroidNotificationDetails(_channel, 'Short breaks',
                importance: Importance.max, priority: Priority.high, category: AndroidNotificationCategory.reminder)),
            androidScheduleMode: mode,
            uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
        try {
          await at(AndroidScheduleMode.exactAllowWhileIdle);
        } catch (_) {
          await at(AndroidScheduleMode.inexactAllowWhileIdle);   // exact alarms not allowed on this phone
        }
      }
    } catch (e) {
      debugPrint('⚠️ [SB] reminders not scheduled: $e (the screen still shows the countdown)');
    }
  }

  static Future<void> cancel() async {
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.cancel(idWarn);
      await plugin.cancel(idOver);
    } catch (_) {}
  }
}
