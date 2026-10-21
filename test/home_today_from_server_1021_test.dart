// 21 Oct (iPhone, EMP-0009): after a re-sign-in Home rebuilds "Today …" from the server's sessions.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_sessions.dart';

Map<String, dynamic> sess(String id, String inAt, String? outAt, int worked, {String? ref}) => {
      'id': id, 'open': outAt == null, 'workedMinutes': worked,
      'in': {'at': inAt, if (ref != null) 'clientRef': ref},
      'out': outAt == null ? null : {'at': outAt, 'reason': 'user'},
    };

void main() {
  final day = {
    'clockSessions': [
      sess('s1', '2026-10-21T09:00:00', '2026-10-21T09:05:00', 5),
      sess('s2', '2026-10-21T10:00:00', '2026-10-21T10:04:00', 4),
      sess('s3', '2026-10-21T12:00:00', '2026-10-21T12:05:00', 5),
      sess('s4', '2026-10-21T15:00:00', '2026-10-21T15:05:00', 5),
      sess('s5', '2026-10-21T17:34:00', '2026-10-21T17:58:00', 23, ref: 'r5'),
    ]
  };
  final now = DateTime(2026, 10, 21, 18, 5);

  test('empty phone after sign-in: all five server sessions, last 5:34–5:58', () {
    final t = todayFromSpans(mergeDaySpans(DaySpan.fromServerDay(day), const []), now)!;
    expect(t.count, 5);
    expect(t.minutes, 42);
    expect(t.lastIn, DateTime(2026, 10, 21, 17, 34));
    expect(t.lastOut, DateTime(2026, 10, 21, 17, 58));
  });

  test('phone copy of a server session is not counted twice (time, id or clientRef)', () {
    final local = [
      DaySpan(inAt: DateTime(2026, 10, 21, 17, 34, 40), outAt: DateTime(2026, 10, 21, 17, 58)),
      DaySpan(id: 's1', inAt: DateTime(2026, 10, 21, 8, 0), outAt: DateTime(2026, 10, 21, 9, 5)),
      DaySpan(ref: 'r5', inAt: DateTime(2026, 10, 21, 17, 0), outAt: DateTime(2026, 10, 21, 17, 58)),
    ];
    expect(todayFromSpans(mergeDaySpans(DaySpan.fromServerDay(day), local), now)!.count, 5);
  });

  test('an unsent phone session is added and becomes the latest', () {
    final local = [DaySpan(inAt: DateTime(2026, 10, 21, 18, 0), outAt: DateTime(2026, 10, 21, 18, 3))];
    final t = todayFromSpans(mergeDaySpans(DaySpan.fromServerDay(day), local), now)!;
    expect(t.count, 6);
    expect(t.minutes, 45);
    expect(t.lastOut, DateTime(2026, 10, 21, 18, 3));
  });

  test('phone clock-out fills an open server session', () {
    final d = {'clockSessions': [sess('a', '2026-10-21T17:00:00', null, 10)]};
    final m = mergeDaySpans(DaySpan.fromServerDay(d), [DaySpan(inAt: DateTime(2026, 10, 21, 17, 0), outAt: DateTime(2026, 10, 21, 17, 30))]);
    expect(m.single.outAt, DateTime(2026, 10, 21, 17, 30));
    expect(todayFromSpans(m, now)!.minutes, 30);
  });

  test('nothing today / bad reply → null, never throws', () {
    expect(todayFromSpans(mergeDaySpans(DaySpan.fromServerDay(null), const []), now), isNull);
    expect(DaySpan.fromServerDay({'clockSessions': 'x'}), isEmpty);
    expect(todayFromSpans([DaySpan(inAt: DateTime(2026, 10, 20, 9), outAt: DateTime(2026, 10, 20, 10))], now), isNull);
  });
}
