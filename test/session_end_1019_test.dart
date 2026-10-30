// Owner D-132 (19 Oct, MOBILE_API §5.6): clock out first, then sign out — done by the SERVER at
// closedAt; the phone never sends its own clock-out and the sign-in screen says why and when.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_session_end.dart';

void main() {
  final at = DateTime(2026, 10, 19, 15, 42);   // local 3:42 PM

  test('admin sign-out with an open shift: signed out and the shift ended at the time', () {
    expect(WfSessionEnd.message(reason: 'admin_signout', clockOut: true, closedAt: at),
        'Your company signed you out on this phone. Your company ended your shift at 03:42 PM.');
  });

  test('takeover: clock in again on the new phone', () {
    final m = WfSessionEnd.messageOf({'reason': 'signed_in_elsewhere', 'clockOut': true, 'closedAt': at.toUtc().toIso8601String()});
    expect(m, contains('You signed in on another phone'));
    expect(m, contains('ended your shift at 03:42 PM'));
    expect(m, endsWith('Clock in again on the new phone.'));
  });

  test('no shift open: no shift sentence', () {
    expect(WfSessionEnd.message(reason: 'device_revoked', clockOut: false),
        isNot(contains('ended your shift')));
  });

  test('401 / 403 codes map to the reasons; app access off keeps the company\'s words', () {
    expect(WfSessionEnd.reasonOfCode('TOKEN_REVOKED'), 'admin_signout');
    expect(WfSessionEnd.reasonOfCode('EMPLOYEE_INACTIVE'), 'employee_inactive');
    expect(WfSessionEnd.reasonOfCode('SIGNED_IN_ELSEWHERE'), 'signed_in_elsewhere');
    final m = WfSessionEnd.messageOf({'message': 'HR moved your attendance to a timekeeper.', 'clockOut': true,
        'closedAt': at.toUtc().toIso8601String()}, code: 'APP_ACCESS_OFF');
    expect(m, startsWith('HR moved your attendance to a timekeeper.'));
    expect(m, contains('3:42 PM'));
  });

  test('a later plain 401 never replaces the reason and the server clock-out (Pixel test)', () {
    final kept = {'reason': 'admin_signout', 'clockOut': true};
    expect(WfSessionEnd.replaces(kept, {'reason': null, 'clockOut': false}), isFalse);   // TOKEN_INVALID
    expect(WfSessionEnd.replaces(kept, {'reason': 'signed_in_elsewhere', 'clockOut': true}), isTrue);
    expect(WfSessionEnd.replaces(null, {'reason': null, 'clockOut': false}), isTrue);
    expect(WfSessionEnd.replaces({'reason': null, 'clockOut': false}, {'reason': 'admin_signout', 'clockOut': true}), isTrue);
  });

  test('the phone never sends a clock-out at a remote sign-out', () {
    final login = File('lib/Repositories/LoginRepositories/login_repository.dart').readAsStringSync();
    expect(login.contains('fastSaveAttendanceOut'), isFalse);
    final api = File('lib/Services/wf_api.dart').readAsStringSync();
    final i = api.indexOf("case 'SIGNED_IN_ELSEWHERE':");
    final block = api.substring(i, api.indexOf("case 'UPDATE_APP':", i));
    expect(block.contains('clockOut('), isFalse);
    expect(block.contains('WfSessionEnd.note'), isTrue);
  });
}
