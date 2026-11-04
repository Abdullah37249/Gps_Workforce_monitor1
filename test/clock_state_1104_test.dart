// Prod 4 Nov (MSFAB1 EMP-0007, build 86): after the native automatic clock-out (location off,
// 14:14) the home card showed "Clocked in" again at the next start. F1–F3 (owner approved).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:GPS_Workforce_Monitor/Services/wf_clock_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_native_clockout.dart';

void main() {
  group('F1 mayRestoreClockIn', () {
    const t = '2026-11-04T10:02:45.000';
    test('a normal open session restores', () {
      expect(mayRestoreClockIn(clockInTime: t, isClockedIn: true, timerFrozen: false, criticalEventPending: false), isTrue);
    });
    test('an old install without the flag still restores', () {
      expect(mayRestoreClockIn(clockInTime: t, isClockedIn: null, timerFrozen: null, criticalEventPending: null), isTrue);
    });
    test('MSFAB1 case: native clock-out set isClockedIn=false and left the clock-in time', () {
      expect(mayRestoreClockIn(clockInTime: t, isClockedIn: false, timerFrozen: true, criticalEventPending: true), isFalse);
    });
    test('clocked out alone, frozen alone or pending alone each block it', () {
      expect(mayRestoreClockIn(clockInTime: t, isClockedIn: false, timerFrozen: false, criticalEventPending: false), isFalse);
      expect(mayRestoreClockIn(clockInTime: t, isClockedIn: true, timerFrozen: true, criticalEventPending: false), isFalse);
      expect(mayRestoreClockIn(clockInTime: t, isClockedIn: true, timerFrozen: false, criticalEventPending: true), isFalse);
    });
    test('no clock-in time = nothing to restore', () {
      expect(mayRestoreClockIn(clockInTime: null, isClockedIn: true, timerFrozen: false, criticalEventPending: false), isFalse);
      expect(mayRestoreClockIn(clockInTime: ' ', isClockedIn: true, timerFrozen: false, criticalEventPending: false), isFalse);
    });
  });

  group('F3 serverClosedSession', () {
    final clockIn = DateTime.parse('2026-11-04T05:02:45Z');
    Map<String, dynamic> day(List<Map<String, dynamic>> s) => {'clockSessions': s};
    final closed = {
      'id': 'S1', 'open': false,
      'in': {'at': '2026-11-04T05:02:45.000Z'},
      'out': {'at': '2026-11-04T09:14:12.000Z', 'reason': 'location_off'},
    };

    test('matched by session id and closed → the session', () {
      expect(serverClosedSession(day([closed]), sessionId: 'S1')?['id'], 'S1');
    });
    test('matched by the clock-in instant when the id is gone (removed after the clock-out was sent)', () {
      expect(serverClosedSession(day([closed]), sessionId: null, clockIn: clockIn)?['id'], 'S1');
      expect(serverClosedSession(day([closed]), clockIn: clockIn.add(const Duration(seconds: 60)))?['id'], 'S1');
    });
    test('the same session still open → null (nothing to change)', () {
      final open = {...closed, 'open': true, 'out': null};
      expect(serverClosedSession(day([open]), sessionId: 'S1', clockIn: clockIn), isNull);
    });
    test('an earlier closed session never ends a newer clock-in', () {
      expect(serverClosedSession(day([closed]), sessionId: 'S2', clockIn: clockIn.add(const Duration(hours: 2))), isNull);
    });
    test('the matching session decides even when another one is closed', () {
      final open2 = {'id': 'S2', 'open': true, 'in': {'at': '2026-11-04T10:00:00.000Z'}, 'out': null};
      expect(serverClosedSession(day([closed, open2]), sessionId: 'S2'), isNull);
    });
    test('closed without a clock-out time, or a bad day → null', () {
      final noOut = {...closed, 'out': {'reason': 'x'}};
      expect(serverClosedSession(day([noOut]), sessionId: 'S1'), isNull);
      expect(serverClosedSession(null, sessionId: 'S1'), isNull);
      expect(serverClosedSession({'clockSessions': 'x'}, sessionId: 'S1'), isNull);
      expect(serverClosedSession(day([closed])), isNull);   // nothing to match with
    });
  });

  group('F2 endedClockInCleared', () {
    Future<SharedPreferences> prefs(Map<String, Object> v) async {
      SharedPreferences.setMockInitialValues(v);
      return SharedPreferences.getInstance();
    }

    test('native clock-out of the current clock-in → the clock-in time goes, ids and flags stay', () async {
      final p = await prefs({
        'isClockedIn': false, 'currentAttendanceId': 'IN-1', 'clockInTime': '2026-11-04T10:02:45.000',
        'has_critical_event_pending': true, 'is_timer_frozen': true,
      });
      expect(await WfNativeClockOut.endedClockInCleared(p, 'IN-1'), isTrue);
      expect(p.getString('clockInTime'), isNull);
      expect(p.getString('currentAttendanceId'), 'IN-1');
      expect(p.getBool('has_critical_event_pending'), isTrue);
      expect(p.getBool('is_timer_frozen'), isTrue);
    });
    test('still clocked in, or a newer clock-in → untouched', () async {
      var p = await prefs({'isClockedIn': true, 'currentAttendanceId': 'IN-1', 'clockInTime': 'x'});
      expect(await WfNativeClockOut.endedClockInCleared(p, 'IN-1'), isFalse);
      expect(p.getString('clockInTime'), 'x');
      p = await prefs({'isClockedIn': false, 'currentAttendanceId': 'IN-2', 'clockInTime': 'x'});
      expect(await WfNativeClockOut.endedClockInCleared(p, 'IN-1'), isFalse);
      expect(p.getString('clockInTime'), 'x');
      p = await prefs({'currentAttendanceId': 'IN-1', 'clockInTime': 'x'});   // flag unknown
      expect(await WfNativeClockOut.endedClockInCleared(p, 'IN-1'), isFalse);
    });
  });
}
