// Build 92 (prod 12 Nov, INDUG1 EMP-0004): a shift-end clock-out left from 11 Nov was applied to
// the 12 Nov 09:24 session; the open session was not offered while records waited; a queued
// clock-in could go before yesterday's clock-out.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Models/attendanceOut_model.dart';
import 'package:GPS_Workforce_Monitor/Models/attendance_Model.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/session_beacon_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_native_clockout.dart';

void main() {
  group('leftover automatic clock-out', () {
    test('the same clock-in → it ends the current session (as before)', () {
      expect(WfNativeClockOut.leftoverAction('A-11nov', 'A-11nov'), 'current');
    });
    test('EMP-0004: yesterday\'s clock-out while today\'s session is current → older, never applied to today', () {
      expect(WfNativeClockOut.leftoverAction('A-11nov', 'B-12nov'), 'older');
      expect(WfNativeClockOut.isOlder('A-11nov', 'B-12nov'), isTrue);
    });
    test('no clock-in id → unmatched (HR review), never guessed', () {
      expect(WfNativeClockOut.leftoverAction('', 'B-12nov'), 'unmatched');
      expect(WfNativeClockOut.leftoverAction('', ''), 'unmatched');
    });
    test('no current id on the phone → it is that session\'s own clock-out', () {
      expect(WfNativeClockOut.leftoverAction('A-11nov', ''), 'current');
    });
    test('current id read in the native order', () async {
      SharedPreferences.setMockInitialValues({'attendanceId': 'old', 'currentAttendanceId': 'new'});
      final p = await SharedPreferences.getInstance();
      expect(WfNativeClockOut.currentIdOf(p), 'new');
    });
    test('clearPending removes only the event, never the session state', () async {
      SharedPreferences.setMockInitialValues({
        'has_critical_event_pending': true, 'fastClockOutData': '{"fast_attendanceId":"A"}', 'event_at_utc': 'x',
        'isClockedIn': true, 'currentAttendanceId': 'B', 'clockInTime': '2026-11-12T09:24:03',
      });
      final p = await SharedPreferences.getInstance();
      await WfNativeClockOut.clearPending(p);
      expect(p.getBool('has_critical_event_pending'), isNull);
      expect(p.getString('fastClockOutData'), isNull);
      expect(p.getBool('isClockedIn'), isTrue);
      expect(p.getString('currentAttendanceId'), 'B');
      expect(p.getString('clockInTime'), '2026-11-12T09:24:03');
    });
  });

  group('open session offered after "already clocked in"', () {
    test('EMP-0004: same install, phone shows clocked out, other records waiting → offered', () {
      expect(SessionBeaconService.offerable(sameInstall: true, phoneClockedIn: false, outWaitingForIt: false), isTrue);
    });
    test('the phone still shows that session → not offered', () {
      expect(SessionBeaconService.offerable(sameInstall: true, phoneClockedIn: true, outWaitingForIt: false), isFalse);
    });
    test('its own clock-out waits on this phone → not offered', () {
      expect(SessionBeaconService.offerable(sameInstall: true, phoneClockedIn: false, outWaitingForIt: true), isFalse);
    });
    test('another install\'s session → offered', () {
      expect(SessionBeaconService.offerable(sameInstall: false, phoneClockedIn: true, outWaitingForIt: false), isTrue);
    });
  });

  group('attendance sent in the order it happened', () {
    test('clock-out time: the UTC instant first, the local time of older rows otherwise', () {
      final a = AttendanceOutModel(attendance_out_id: 'A', at_utc: '2026-11-11T13:00:00.000Z',
          attendance_out_time: DateTime(2026, 11, 12, 9, 0));
      expect(AttendanceOutRepository.occurredAt(a), DateTime.utc(2026, 11, 11, 13));
      final b = AttendanceOutModel(attendance_out_id: 'B', attendance_out_time: DateTime(2026, 11, 11, 18));
      expect(AttendanceOutRepository.occurredAt(b), DateTime(2026, 11, 11, 18));
    });
    test('clock-in time likewise', () {
      final a = AttendanceModel(attendance_in_id: 'I', at_utc: '2026-11-12T04:24:03.000Z');
      expect(AttendanceRepository.occurredAt(a), DateTime.utc(2026, 11, 12, 4, 24, 3));
    });
    test('yesterday 18:00 clock-out is before today\'s 09:24 clock-in (sent first)', () {
      final out = AttendanceOutRepository.occurredAt(
          AttendanceOutModel(attendance_out_id: 'A', at_utc: '2026-11-11T13:00:00.000Z'))!;
      final inn = AttendanceRepository.occurredAt(AttendanceModel(attendance_in_id: 'B', at_utc: '2026-11-12T04:24:03.000Z'))!;
      expect(out.isBefore(inn), isTrue);
    });
  });

  group('open session from the 409 reply', () {
    test('EMP-0004: the session named in ALREADY_CLOCKED_IN is offered as open', () {
      final s = ServerSession.fromRefusal({'sessionId': '9e41c5ee', 'clockInAt': '2026-11-12T13:58:56.861Z',
        'installId': '0293e630', 'onBreak': false})!;
      expect(s.attendanceId, '9e41c5ee');
      expect(s.status, 'OPEN');
      expect(s.clockInTime, DateTime.utc(2026, 11, 12, 13, 58, 56, 861));
      expect(s.outRowExists, isFalse);
    });
    test('no session in the reply → nothing to offer', () {
      expect(ServerSession.fromRefusal(null), isNull);
      expect(ServerSession.fromRefusal({'sessionId': ''}), isNull);
      expect(ServerSession.fromRefusal({'sessionId': 'x'}), isNull);
    });
  });

  group('build 94: stale lost-session offer (Pixel 14 Nov)', () {
    test('clocked out here at 13:16 after the 13:11 session began → not offered', () {
      expect(SessionBeaconService.closedHereSince(DateTime.utc(2026, 11, 14, 13, 11), DateTime.utc(2026, 11, 14, 13, 16, 38)), isTrue);
    });
    test('last clock-out here before that session began → still offered (real lost session)', () {
      expect(SessionBeaconService.closedHereSince(DateTime.utc(2026, 11, 14, 13, 24), DateTime.utc(2026, 11, 14, 13, 21)), isFalse);
    });
    test('no clock-out on this phone → offered', () {
      expect(SessionBeaconService.closedHereSince(DateTime.utc(2026, 11, 14, 13, 11), null), isFalse);
    });
  });
}
