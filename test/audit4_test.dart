// Audit 4 (16 Oct server changes): balance object, /attendance/today, CRM reminder refs,
// Help Desk fieldId, 413 FILE_TOO_LARGE.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_repository.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_fields.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';
import 'package:GPS_Workforce_Monitor/Screens/leave_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';

void main() {
  group('LEAVE_BALANCE balance {available, requested}', () {
    test('object', () {
      expect(leaveBalanceNote({'balance': {'available': 2, 'requested': 5}}), 'available: 2 days (requested 5 days)');
      const e = WfApiError(409, 'LEAVE_BALANCE', 'Not enough balance', data: {'balance': {'available': 1.5, 'requested': 3}});
      expect(errorText(e), 'Not enough balance (available: 1.5 days (requested 3 days))');
      expect(leaveRefusalText(e), 'Not enough balance (available: 1.5 days (requested 3 days))');
      expect(errorText(e), isNot(contains('{')));
    });
    test('number / top-level available / OVER_BALANCE', () {
      expect(leaveBalanceNote({'balance': 1}), 'available: 1 day');
      expect(leaveBalanceNote({'available': 4, 'requested': 6}), 'available: 4 days (requested 6 days)');
      expect(leaveBalanceNote({'data': {'balance': {'available': 0}}}), 'available: 0 days');
      expect(leaveBalanceNote({'balance': {'requested': 3}}), isNull);
      expect(leaveBalanceNote(null), isNull);
      const e = WfApiError(409, 'OVER_BALANCE', '', data: {'balance': 3});
      expect(leaveRefusalText(e), 'Not enough leave balance for these dates. (available: 3 days)');
    });
  });

  group('GET /attendance/today serial', () {
    const prefix = 'C1-ATD-E7';
    final refs = {'r1': 1, 'r2': 2, 'r3': 3};
    test('max of own clock-ins by clientRef', () {
      const body = '{"items":[{"id":"x","clientRef":"r1","eventType":"CLOCK_IN"},'
          '{"id":"y","clientRef":"r2","eventType":"clock_out"},{"id":"z","clientRef":"r3","eventType":"clock_in","refused":true}]}';
      expect(AttendanceRepository.todaySerialMax(body, refs, prefix), 1);
    });
    test('by id prefix; none; unreadable', () {
      expect(AttendanceRepository.todaySerialMax('{"items":[{"id":"C1-ATD-E7-16-Oct-26-004","eventType":"clock-in"}]}', refs, prefix), 4);
      expect(AttendanceRepository.todaySerialMax('{"items":[]}', refs, prefix), 0);
      expect(AttendanceRepository.todaySerialMax('<html>', refs, prefix), isNull);
    });
  });

  test('CRM: server id → phone clientRefs (reminder cancel)', () {
    expect(WfFieldOps.refsIn({'a': 's1', 'b': 's2', 'c': 's1'}, 's1'), ['a', 'c']);
    expect(WfFieldOps.refsIn({'a': WfFieldOps.refusedId}, WfFieldOps.refusedId), isEmpty);
  });

  test('Help Desk custom field error: fieldId and custom.<id>', () {
    expect(hdCustomFieldOf('custom', {'fields': [{'path': 'custom', 'fieldId': 'f9', 'message': 'x'}]}), 'f9');
    expect(hdCustomFieldOf('custom.f2', null), 'f2');
    expect(hdCustomFieldOf('custom', {'fields': [{'path': 'custom'}]}), '');
    expect(hdCustomFieldOf('subject', null), isNull);
  });

  test('413 FILE_TOO_LARGE in plain words', () {
    expect(WfApi.isTooLarge(413), isTrue);
    expect(WfApi.isTooLarge(400, 'FILE_TOO_LARGE'), isTrue);
    expect(WfApi.isTooLarge(400, 'VALIDATION_FAILED'), isFalse);
    expect(WfApi.isHold(413, 'FILE_TOO_LARGE'), isFalse);   // refused, never retried forever
    expect(errorText(const WfApiError(413, 'HTTP_413', 'Something went wrong (413). Please try again.')), 'The file is too large');
    expect(errorText(const WfApiError(413, 'FILE_TOO_LARGE', 'The file is too large', field: 'file')), 'The file is too large');
    expect(errorText(const WfApiError(413, 'FILE_TOO_LARGE', 'The file must be 5 MB or smaller.')), startsWith('The file is too large'));
  });
}
