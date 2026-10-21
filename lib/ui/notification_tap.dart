// ═══════════════════════════════════════════════════════════════════════════
// notification_tap.dart — audit (15 Oct): one place that opens the right screen for a tapped
// local notification. Three services initialise flutter_local_notifications and the plugin keeps
// only the LAST handler, so each of them calls this first. Returns true when it opened a screen.
//
//   crm_activity:<id>  → CRM · Today (the activity's list)
//   survey:<id>        → Surveys, opening that survey (16 Oct)
// ═══════════════════════════════════════════════════════════════════════════
import 'package:get/get.dart';

import '../Screens/Crm/crm_activities_screen.dart';
import '../Screens/SelfService/surveys_screen.dart';
import '../Screens/notifications_inbox_screen.dart';

/// Pure: the kind of screen a payload opens ('crm_activity'), or null.
String? notificationRoute(String? payload) {
  if (payload == null) return null;
  if (payload.startsWith('crm_activity:')) return 'crm_activity';
  if (payload.startsWith('survey:')) return 'survey';
  if (payload.startsWith('inbox:')) return 'inbox';   // a Work-Force push (NOTIFY)
  return null;
}

// Contract (15 Oct): inbox events the server added on 15 Oct → a route key. Pure (tested).
//   payslip · attendance · shift · home (allocations) · schedule · fleet · fo_visits · fo_plan ·
//   crm_deal · crm_quotation · crm_target · message (phone authorisation: text only).
// Server batch (next release): crm_activity (CRM · My activities; no single-activity screen) ·
//   fo_beat_changed → fo_plan · review (performance review by its refId) · account_deactivated /
//   app_access_off / password_reset_by_admin → message (the sign-out follows; WfSessionEnd).
//   null = not one of these (the inbox keeps its own mapping / the text dialog).
/// Keys whose screen needs a fresh /config first.
const Set<String> kInboxRoutesReloadConfig = {'shift', 'home', 'fleet'};

String? inboxRoute(String? event, String? refType) {
  final e = event ?? '';
  final t = refType ?? '';
  switch (e) {
    case 'payslip_ready' || 'salary_paid':
      return 'payslip';
    // §7 (D-107 C): an early leave approved / rejected (opens My month)
    case 'overtime_approved' || 'overtime_rejected' || 'attendance_corrected' || 'attendance_correction_rejected' ||
        'early_exit_approved' || 'early_exit_rejected':
      return 'attendance';
    case 'shift_changed':
      return 'shift';
    case 'allocation_added' || 'allocation_ended':
      return 'home';
    case 'visit_planned' || 'visit_changed' || 'visit_cancelled':
      return 'schedule';
    case 'fleet_vehicle_assigned' || 'fleet_vehicle_unassigned' || 'fleet_checked_out' || 'fleet_defect_fixed':
      return 'fleet';
    case 'fo_visit_cancelled':
      return 'fo_visits';
    case 'fo_beat_assigned' || 'fo_beat_changed' || 'fo_beat_ended':
      return 'fo_plan';
    case 'crm_deal_assigned' || 'crm_deal_reassigned':
      return 'crm_deal';
    case 'crm_quote_accepted' || 'crm_quote_rejected':
      return 'crm_quotation';
    case 'crm_target_set':
      return 'crm_target';
    case 'crm_activity_assigned':
      return 'crm_activity';
    case 'performance_review_opened' || 'performance_review_published':
      return 'review';
    case 'account_deactivated' || 'app_access_off' || 'password_reset_by_admin':
      return 'message';   // the SIGN_OUT right after it signs out; the text is kept for sign-in
    case 'survey_open':
      return 'survey';   // Surveys (16 Oct): opens the survey (refId)
    case 'tk_open_after_shift':
      return 'tk_attendance';   // Contract (16 Oct): "Clock-out not marked" → Timekeeper Attendance
    case 'phone_authorized' || 'phone_rejected' || 'phone_revoked':
      return 'message';   // revoked: the normal 401 handling signs out — never from the inbox
  }
  // by refType when the event name is new / missing
  return switch (t) {
    'payslip' => 'payslip',
    // prod v1.9.0 (Work-Force 21 Oct): early_exit_* rows carry refType early_exit
    'overtime' || 'attendance_correction' || 'manual_attendance' || 'early_exit' => 'attendance',
    'roster' || 'policy' => 'shift',
    'geo_allocation' => 'home',
    'geo_schedule' => 'schedule',
    'vehicle' || 'vehicle_checkout' || 'work_order' => 'fleet',
    'fo_visit' => 'fo_visits',
    'fo_beat' => 'fo_plan',
    'crm_deal' => 'crm_deal',
    'crm_quotation' => 'crm_quotation',
    'crm_target' => 'crm_target',
    'crm_activity' => 'crm_activity',
    'performance_review' => 'review',
    'employee_device' || 'employee' => 'message',   // prod v1.9.0: account / password notices
    'survey' => 'survey',
    _ => null,
  };
}

Future<bool> openFromNotificationPayload(String? payload) async {
  switch (notificationRoute(payload)) {
    case 'crm_activity':
      Get.to(() => const CrmActivitiesScreen(), preventDuplicates: false);
      return true;
    case 'survey':
      final id = payload!.substring('survey:'.length);
      Get.to(() => SurveysScreen(openId: id.isEmpty ? null : id), preventDuplicates: false);
      return true;
    case 'inbox':
      Get.to(() => const NotificationsInboxScreen());
      return true;
  }
  return false;
}
