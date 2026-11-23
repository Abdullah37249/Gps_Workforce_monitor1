// Contract (15 Oct): "today" from the server — pure helpers of WfToday.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_today.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_worked_today.dart';

void main() {
  group('serverNowFrom', () {
    test('server time + elapsed since received', () {
      final n = WfToday.serverNowFrom('2026-10-15T21:00:00Z', '2026-10-15T10:00:00', DateTime(2026, 10, 15, 10, 5));
      expect(n, DateTime.utc(2026, 10, 15, 21, 5));
    });
    test('null without a heartbeat or after the phone clock went back', () {
      expect(WfToday.serverNowFrom(null, null, DateTime.now()), isNull);
      expect(WfToday.serverNowFrom('2026-10-15T21:00:00Z', '2026-10-15T10:00:00', DateTime(2026, 10, 15, 9)), isNull);
    });
  });

  group('/me/shift today', () {
    final shift = {
      'week': [
        {'date': '2026-10-14', 'kind': 'workday', 'start': '22:00', 'end': '06:00', 'spansMidnight': true},
        {'date': '2026-10-15', 'kind': 'workday', 'start': '09:00', 'end': '17:00', 'today': true},
        {'date': '2026-10-16', 'kind': 'off'},
      ]
    };
    test('date wins; a dated week without today is an old copy (26 Oct)', () {
      expect(WfToday.todayEntry(shift, '2099-01-01'), isNull);
      expect(WfToday.todayEntry({'week': [{'kind': 'workday', 'today': true}]}, '2099-01-01')!['kind'], 'workday');
      final noFlag = {'week': [{'date': '2026-10-16', 'kind': 'off'}]};
      expect(WfToday.todayEntry(noFlag, '2026-10-16')!['kind'], 'off');
      expect(WfToday.todayEntry(null, '2026-10-16'), isNull);
    });
    test('times: HH:mm and night shift', () {
      final t = WfToday.entryTimes(shift['week']![1])!;
      expect(t.start, DateTime(2026, 10, 15, 9));
      expect(t.end, DateTime(2026, 10, 15, 17));
      final n = WfToday.entryTimes(shift['week']![0])!;
      expect(n.end, DateTime(2026, 10, 15, 6));
      expect(WfToday.entryTimes(shift['week']![2]), isNull);
      expect(WfToday.entryTimes({'date': '2026-10-15', 'kind': 'workday', 'start': '09:00', 'end': '17:00', 'leave': {'part': 'full'}}), isNull);
    });
    test('yesterday\'s night shift while it runs', () {
      final s = {'week': [shift['week']![0], {...shift['week']![1]}..remove('today')]};
      expect(WfToday.currentEntry(s, '2026-10-15', DateTime(2026, 10, 15, 3))!['date'], '2026-10-14');
      expect(WfToday.currentEntry(s, '2026-10-15', DateTime(2026, 10, 15, 8))!['date'], '2026-10-15');
    });
  });

  group('/me/day', () {
    final day = {
      'workedMinutes': 125,
      'clockSessions': [
        {'id': 'a', 'open': false, 'workedMinutes': 60, 'out': {'reason': 'shift_end', 'at': '2026-10-15T10:00:00Z', 'reasonLabel': 'Shift end'}},
        {'id': 'b', 'open': false, 'workedMinutes': 30, 'out': {'reason': 'user', 'at': '2026-10-15T11:00:00Z'}},
        {'id': 'c', 'open': true, 'workedMinutes': 35, 'out': null},
      ]
    };
    test('worked = server minutes + open session since fetch', () {
      final f = DateTime(2026, 10, 15, 12);
      final w = WfToday.workedFromDay(day, f, f.add(const Duration(seconds: 90)));
      expect(w.seconds, 125 * 60 + 90);
      expect(w.sessions, 3);
      expect(WfWorkedToday.todayLine(w.seconds, w.sessions), 'Total today 2 h 06 m · 3 sessions');
    });
    test('last automatic clock-out', () {
      expect(WfToday.autoOutFromDay({'clockSessions': [
        {'out': {'reason': 'location_off', 'local': '2:15 PM', 'reasonLabel': 'Location turned off'}}
      ]}, (d) => 'x'), 'Clocked out automatically at 2:15 PM (user turned location off)');
      // owner 10 Nov: the latest clock-out was the employee's own — the earlier shift end is not shown
      expect(WfToday.autoOutFromDay(day, (d) => 'T'), isNull);
      expect(WfToday.autoOutFromDay({'clockSessions': [
        {'out': {'reason': 'location_off', 'local': '09:45'}},
        {'out': {'reason': 'user', 'local': '11:19'}},
      ]}, (d) => 'x'), isNull);
      expect(WfToday.autoOutFromDay({'clockSessions': [
        {'out': {'reason': 'user', 'local': '09:45'}},
        {'out': {'reason': 'location_off', 'local': '11:19'}},
        {'open': true, 'out': null},
      ]}, (d) => 'x'), 'Clocked out automatically at x (user turned location off)');   // E2E 21 Nov: a bare 24-h time is formatted like the rest
      // E2E 21 Nov: "16:10" from the server → the app's 12-hour style
      expect(WfToday.autoOutFromDay({'clockSessions': [
        {'out': {'reason': 'shift_end', 'local': '16:10'}},
      ]}, (d) => '${d.hour}:${d.minute}'), startsWith('Clocked out automatically at 16:10'));
      expect(WfToday.autoOutFromDay({'clockSessions': []}, (d) => 'T'), isNull);
    });
    test('estimated mark', () {
      expect(WfWorkedToday.estimated('Today 5 m'), 'Today 5 m (estimated)');
      expect(WfWorkedToday.estimated(''), '');
    });
  });

  group('/attendance/status', () {
    test('shapes', () {
      expect(WfToday.statusItems([{'clientRef': 'a'}]).single['clientRef'], 'a');
      expect(WfToday.statusItems({'items': [{'clientRef': 'b'}]}).single['clientRef'], 'b');
      expect(WfToday.statusItems({'c': {'stored': true}}).single['clientRef'], 'c');
    });
    test('verdicts', () {
      expect(WfToday.verdict(null), 'Not received yet');
      expect(WfToday.verdict({'stored': false, 'message': 'Not received by the server yet'}), 'Not received yet');
      expect(WfToday.verdict({'stored': true, 'accepted': true, 'flags': ['selfie_missing', 'offline']}),
          'Accepted · selfie missing, made offline');
      expect(WfToday.verdict({'stored': true, 'accepted': false, 'refusedBy': ['geofence'], 'flags': []}),
          'Refused (geofence)');
    });
  });
}
