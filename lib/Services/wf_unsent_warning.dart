// ═════════════════════════════════════════════════════════════════════════════
// WfUnsentWarning — owner 16 Oct (Hashim: app uninstalled before his records were sent)
//
// Android gives an app no chance to speak while it is being uninstalled. So while records wait
// on the phone and the server has not been reached for a while, a notice that cannot be swiped
// away says so: "N records not sent yet. Do not uninstall the app or clear its data". It goes
// away by itself once everything is sent.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_outbox.dart';

class WfUnsentWarning {
  WfUnsentWarning._();

  static const int notifId = 7330;
  static const Duration quiet = Duration(minutes: 15);   // records may wait this long unnoticed
  static bool _shown = false;
  static DateTime _lastRun = DateTime.fromMillisecondsSinceEpoch(0);

  /// Pure: the notice text, or null when none is needed.
  static String? text({required int pending, required DateTime? lastServerContact, required DateTime now}) {
    if (pending <= 0) return null;
    if (lastServerContact != null && now.difference(lastServerContact) < quiet) return null;
    return '$pending record${pending == 1 ? '' : 's'} not sent yet. Do not uninstall the app or clear '
        'its data — they would be lost. Connect to the internet to send them.';
  }

  /// Shows, updates or removes the notice (at most once a minute).
  static Future<void> update() async {
    final now = DateTime.now();
    if (now.difference(_lastRun) < const Duration(minutes: 1)) return;
    _lastRun = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final pending = WfOutbox.total(await WfOutbox.pendingCounts());
      final last = DateTime.tryParse(prefs.getString(WfApi.kLastHeartbeat) ?? '');
      final t = text(pending: pending, lastServerContact: last, now: now);
      final n = FlutterLocalNotificationsPlugin();
      if (t == null) {
        if (_shown) await n.cancel(notifId);
        _shown = false;
        return;
      }
      await n.show(
        notifId,
        'Records waiting to be sent',
        t,
        NotificationDetails(
          android: AndroidNotificationDetails('wf_unsent', 'Records not sent',
              channelDescription: 'Shown while attendance or tracking records wait on this phone',
              importance: Importance.defaultImportance,
              priority: Priority.defaultPriority,
              ongoing: true,
              autoCancel: false,
              onlyAlertOnce: true,
              styleInformation: BigTextStyleInformation(t)),
        ),
      );
      _shown = true;
    } catch (e) {
      debugPrint('⚠️ [UNSENT WARNING] $e');
    }
  }
}
