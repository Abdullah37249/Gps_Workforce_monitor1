// Phase 0 (17 Oct audit): release-blocker fixes — pure rules.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_repository.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_wipe.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/ViewModels/attendance_view_model.dart';

void main() {
  group('C1: old native location buffer is imported by Dart (never by plain native SQLite)', () {
    test('records map to queued points; no position or 0,0 is skipped; session unknown', () {
      const json = '''[
        {"locationtracking_id":"KT-1","locationtracking_date":"2026-10-12","locationtracking_time":"09:00:05",
         "user_id":"E1","booker_name":"Ali","designation":"","company_code":"METAX1",
         "lat_in":31.5,"lng_in":74.3,"accuracy":12.5,"timestamp_ms":1760259605000},
        {"lat_in":0.0,"lng_in":0.0,"locationtracking_id":"KT-2"},
        {"lng_in":74.3},
        {"lat_in":"31.6","lng_in":"74.4","at_utc":"2026-10-12T04:01:00.000Z","company_code":null,"accuracy":0}
      ]''';
      final rows = DBHelper.legacyNativePointRows(json, companyCode: 'NOW1', nowMs: 99);
      expect(rows.length, 2);
      expect(rows[0]['locationtracking_id'], 'KT-1');
      expect(rows[0]['at_utc'], '2025-10-12T09:00:05.000Z');
      expect(rows[0]['accuracy'], 12.5);
      expect(rows[0]['designation'], 'GPS');
      expect(rows[0]['company_code'], 'METAX1');
      expect(rows[0]['posted'], 0);
      expect(rows[0].containsKey('session_id'), isTrue);
      expect(rows[0]['session_id'], isNull);
      expect(rows[1]['locationtracking_id'], 'LEGACY-99-3');
      expect(rows[1]['lat_in'], 31.6);
      expect(rows[1]['at_utc'], '2026-10-12T04:01:00.000Z');
      expect(rows[1]['company_code'], 'NOW1');          // "null" in the file → the company now
      expect(rows[1].containsKey('accuracy'), isFalse);  // 0 = no accuracy, never "perfect"
    });
    test('an empty file gives nothing; a non-array is refused (the file is kept aside)', () {
      expect(DBHelper.legacyNativePointRows('  ', nowMs: 1), isEmpty);
      expect(() => DBHelper.legacyNativePointRows('{"a":1}', nowMs: 1), throwsFormatException);
      expect(() => DBHelper.legacyNativePointRows('[1,', nowMs: 1), throwsFormatException);
    });
  });

  group('A1/A2/E3: clock replies are read honestly', () {
    test('clock-in: already clocked in and a stored-but-refused 200 are refusals, not successes', () {
      expect(AttendanceRepository.classifyForTest(409, '{"code":"ALREADY_CLOCKED_IN","message":"Already clocked in"}'), 'rejected');
      expect(AttendanceRepository.classifyForTest(200,
          '{"refused":true,"accepted":false,"code":"GEOFENCE_REFUSED","sessionId":null,"geo":{"reason":"OUTSIDE"}}'), 'rejected');
      expect(AttendanceRepository.classifyForTest(200, '{"id":"a","receipt":{"status":"refused","code":"SELFIE_REQUIRED"}}'), 'rejected');
      expect(AttendanceRepository.classifyForTest(200, '{"id":"a","sessionId":"s","duplicate":false}'), 'success');
      expect(AttendanceRepository.classifyForTest(200, '{"id":"a","duplicate":true,"receipt":{"status":"stored"}}'), 'success');
      expect(AttendanceRepository.classifyForTest(409, '{"code":"CONSENT_REQUIRED"}'), 'retryable');
      expect(AttendanceRepository.classifyForTest(409, '{"code":"GEOFENCE_REFUSED"}'), 'rejected');
    });
    test('clock-out: a coded 409 refuses it; only ALREADY_CLOCKED_OUT and an old uncoded duplicate count as stored', () {
      for (final c in ['AFTER_SIGN_OUT', 'APP_DISABLED', 'EMPLOYEE_INACTIVE', 'NOT_CLOCKED_IN']) {
        expect(AttendanceOutRepository.classifyForTest(409, '{"code":"$c"}'), 'rejected', reason: c);
      }
      expect(AttendanceOutRepository.classifyForTest(409, '{"code":"CONSENT_REQUIRED"}'), 'retryable');
      expect(AttendanceOutRepository.classifyForTest(409, '{"code":"ALREADY_CLOCKED_OUT"}'), 'success');
      expect(AttendanceOutRepository.classifyForTest(200, '{"refused":true,"code":"ALREADY_CLOCKED_OUT"}'), 'success');
      expect(AttendanceOutRepository.classifyForTest(200, '{"refused":true,"code":"GEOFENCE_REFUSED","message":"x"}'), 'rejected');
      expect(AttendanceOutRepository.classifyForTest(409, '{"status":"DUPLICATE"}'), 'success');
      expect(AttendanceOutRepository.classifyForTest(200, '{"id":"o1"}'), 'success');
    });
    test('C2: a clock-out waits only while its clock-in is unsent or to be retried', () {
      expect(AttendanceOutRepository.clockInBlocksClockOut(0), isTrue);
      expect(AttendanceOutRepository.clockInBlocksClockOut(2), isTrue);
      expect(AttendanceOutRepository.clockInBlocksClockOut(1), isFalse);
      expect(AttendanceOutRepository.clockInBlocksClockOut(3), isFalse);   // refused: stored refused too
      expect(AttendanceOutRepository.clockInBlocksClockOut(null), isFalse); // no row: never blocked for ever
    });
    test('the employee is told the real reason', () {
      expect(AttendanceViewModel.clockInRefusalText(code: 'ALREADY_CLOCKED_IN', message: 'x', status: 409),
          contains('already clocked in on the server'));
      expect(AttendanceViewModel.clockInRefusalText(code: 'ALREADY_CLOCKED_IN', message: 'x', status: 409, clockOutWaiting: true),
          contains('last clock-out has not reached it yet'));
      expect(AttendanceViewModel.clockInRefusalText(code: 'GEOFENCE_REFUSED', message: 'Outside the site', status: 409, distanceM: 312.4),
          'Outside the site (312 m away)');
      expect(AttendanceViewModel.clockInRefusalText(code: '', message: '', status: 400), 'Clock-in refused (400)');
      expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"GEOFENCE_REFUSED"}'),
          'The server did not accept this clock-in (GEOFENCE_REFUSED).');
      expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"OVERTIME_NOT_ALLOWED"}'), contains('overtime is not allowed'));
      expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"NO_SHIFT"}'), WfOvertimeRules.noShiftText);
    });
  });

  group('E1/E2: a sign-out never promises what it cannot keep', () {
    test('visit results in the queue are counted as not kept', () {
      expect(WfOutbox.notKeptVisitActions([
        '{"id":"1","type":"start","visitId":"v"}',
        '{"id":"2","type":"complete","visitId":"v","outcome":"done"}',
        'not json',
      ]), 1);
    });
    test('the question names what is deleted', () {
      expect(WfWipe.unsentText(3, 0), contains('they stay on this phone (encrypted)'));
      final t = WfWipe.unsentText(3, 1);
      expect(t, contains('2 records stay on this phone'));
      expect(t, contains('1 record (visit results or vehicle forms) can be sent only while you are signed in'));
      expect(WfWipe.unsentText(1, 1), isNot(contains('stay on this phone')));
    });
  });
}

