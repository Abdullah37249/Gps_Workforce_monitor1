// Owner (15 Oct): the employee's day, session by session (GET /me/day clockSessions[]).
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_sessions.dart';

void main() {
  final day = {
    'clockSessions': [
      {'id': 'a', 'open': false, 'in': {'at': '2026-10-15T04:31:39Z', 'location': 'Afzaal Awais Farooq & Co.', 'inside': true},
        'out': {'at': '2026-10-15T04:46:00Z', 'reason': 'location_off', 'offline': true, 'sentAt': '2026-10-15T04:48:03Z'},
        'breaks': [], 'workedMinutes': 14},
      {'id': 'b', 'open': false, 'in': {'at': '2026-10-15T05:00:02Z', 'location': 'Afzaal Awais Farooq & Co.'},
        'out': {'at': '2026-10-15T09:15:00Z', 'reason': 'shift_end'}, 'breaks': [{}, {}], 'breakMinutes': 40, 'workedMinutes': 215},
      {'id': 'c', 'open': true, 'in': {'at': '2026-10-15T09:24:10Z'}, 'out': null},
    ],
  };

  test('three sessions, each with its place and how it ended', () {
    final l = ClockSession.listFrom(day);
    expect(l.length, 3);
    expect(l[0].place, 'Afzaal Awais Farooq & Co.');
    expect(l[0].ended, 'Clocked out automatically: user turned location off');
    expect(l[0].automatic, isTrue);
    expect(l[0].outP!.sentLater, 'sent later (2 min)');
    expect(l[1].ended, 'Clocked out automatically at shift end');
    expect(l[1].breakCount, 2);
    expect(l[2].ended, 'In progress');
    expect(l[2].place, 'Place not recorded');
    final sameDay = DateTime.parse('2026-10-15T09:24:10Z').toLocal().add(const Duration(minutes: 5));
    expect(l[2].times(sameDay).endsWith('– now'), isTrue);
    // Infinix offline test (30 Oct): a saved copy's open session on the next day is not "now"
    expect(l[2].times(sameDay.add(const Duration(days: 1))).endsWith('– no clock-out'), isTrue);
    expect(l[2].runningAt(sameDay.add(const Duration(days: 1))), isFalse);
  });

  test('server label wins; user clock-out is not automatic', () {
    final s = ClockSession.from({'open': false, 'in': {'at': '2026-10-15T04:00:00Z'},
      'out': {'at': '2026-10-15T05:00:00Z', 'reason': 'user', 'reasonLabel': 'Clocked out by you'}});
    expect(s.ended, 'Clocked out by you');
    expect(s.automatic, isFalse);
    expect(sessionMinutes(65), '1 h 05 m');
  });
}
