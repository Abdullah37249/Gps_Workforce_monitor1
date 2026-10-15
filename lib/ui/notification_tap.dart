// ═══════════════════════════════════════════════════════════════════════════
// notification_tap.dart — audit (15 Oct): one place that opens the right screen for a tapped
// local notification. Three services initialise flutter_local_notifications and the plugin keeps
// only the LAST handler, so each of them calls this first. Returns true when it opened a screen.
//
//   crm_activity:<id>  → CRM · Today (the activity's list)
// ═══════════════════════════════════════════════════════════════════════════
import 'package:get/get.dart';

import '../Screens/Crm/crm_activities_screen.dart';

/// Pure: the kind of screen a payload opens ('crm_activity'), or null.
String? notificationRoute(String? payload) {
  if (payload == null) return null;
  if (payload.startsWith('crm_activity:')) return 'crm_activity';
  return null;
}

Future<bool> openFromNotificationPayload(String? payload) async {
  switch (notificationRoute(payload)) {
    case 'crm_activity':
      Get.to(() => const CrmActivitiesScreen(), preventDuplicates: false);
      return true;
  }
  return false;
}
