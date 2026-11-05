import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/leave_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/leave_report_get_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('half-day hours from halfTimes', () {
    const t = {'start': '09:00', 'mid': '13:00', 'end': '18:00'};
    expect(halfDayHours(t, 'first_half'), 'Off 09:00–13:00; arrives at 13:00');
    expect(halfDayHours(t, 'second_half'), 'Works 09:00–13:00; leaves at 13:00 and does not return');
    expect(halfDayHours(null, 'first_half'), isNull);
    expect(halfDayHours(t, 'full'), isNull);
  });
  test('type and settlement on the leave list', () {
    final pending = <String, dynamic>{'leaveType': null, 'dayPart': 'first_half'};
    expect(leaveTypeName(pending), 'Half day');
    expect(leaveSettlement(pending), 'Chosen at approval');
    final done = <String, dynamic>{'leaveType': 'Annual', 'dayPart': 'first_half', 'settlementText': '0.5 day from Annual'};
    expect(leaveTypeName(done), 'Annual');
    expect(leaveSettlement(done), '0.5 day from Annual');
    expect(leaveSettlement(<String, dynamic>{'leaveType': 'Annual', 'dayPart': 'full'}), isNull);
  });
  test('NO_HALF_DAY_TYPE refusal in plain words', () {
    expect(leaveRefusalText(const WfApiError(409, 'NO_HALF_DAY_TYPE', '')), contains('approver must choose'));
  });
}
