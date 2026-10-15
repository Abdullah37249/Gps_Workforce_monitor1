// Audit (15 Oct): server visit status labels and notification tap routing.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/schedule_hub_screen.dart' show visitServerLabel;
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart' show notificationRoute;

void main() {
  test('server visit status → label; planned keeps the phone status', () {
    expect(visitServerLabel('completed'), 'Completed');
    expect(visitServerLabel('not_done'), 'Not done');
    expect(visitServerLabel('cancelled'), 'Cancelled');
    expect(visitServerLabel('missed'), 'Missed');
    expect(visitServerLabel('planned'), isNull);
  });
  test('CRM reminder taps open the CRM activities', () {
    expect(notificationRoute('crm_activity:abc'), 'crm_activity');
    expect(notificationRoute('System Clock out - On Shift end'), isNull);
    expect(notificationRoute(null), isNull);
  });
}
