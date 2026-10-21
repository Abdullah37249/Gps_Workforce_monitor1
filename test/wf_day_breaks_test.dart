import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_breaks.dart';

void main() {
  final policy = [
    {'name': 'Tea', 'durationMinutes': 15, 'paid': true, 'window': null},
  ];
  final jumma = {'name': 'Jumma', 'durationMinutes': 60, 'paid': true, 'window': {'start': '13:00', 'end': '14:00'}};

  test('day with its own breaks uses them, not the policy', () {
    final r = WfDayBreaks.select({'breaks': [jumma], 'breaksFrom': 'shift', 'maxBreaksPerDay': 3},
        fallback: policy, fallbackMax: 9);
    expect(r.breaks.single['name'], 'Jumma');
    expect(r.breaks.single['start'], '13:00');
    expect(r.breaks.single['minutes'], 60);
    expect(r.maxBreaksPerDay, 3);
    expect(r.noBreak, isFalse);
  });

  test('[] = no break that day, policy not shown', () {
    final r = WfDayBreaks.select({'breaks': [], 'breaksFrom': 'none'}, fallback: policy);
    expect(r.breaks, isEmpty);
    expect(r.noBreak, isTrue);
  });

  test('breaksFrom none hides any listed breaks', () {
    final r = WfDayBreaks.select({'breaks': policy, 'breaksFrom': 'none'});
    expect(r.breaks, isEmpty);
    expect(r.noBreak, isTrue);
  });

  test('missing breaks key falls back to the top-level policy list (old server)', () {
    final r = WfDayBreaks.select({'date': '2026-10-23'}, fallback: policy, fallbackMax: 2);
    expect(r.breaks.single['name'], 'Tea');
    expect(r.maxBreaksPerDay, 2);
    expect(r.noBreak, isFalse);
  });

  test('Friday vs Saturday from /config and /me/shift', () {
    final cfg = {
      'breaks': policy,
      'shifts': [
        {'date': '2026-10-23', 'breaks': [jumma], 'breaksFrom': 'shift'},
        {'date': '2026-10-24', 'breaks': [], 'breaksFrom': 'none'},
      ],
    };
    expect(WfDayBreaks.fromConfig(cfg, '2026-10-23').breaks.single['name'], 'Jumma');
    expect(WfDayBreaks.fromConfig(cfg, '2026-10-24').noBreak, isTrue);
    expect(WfDayBreaks.fromConfig(cfg, '2026-10-24').breaks, isEmpty);
    final me = {'breaks': policy, 'week': cfg['shifts']};
    final week = (me['week'] as List).cast<Map>();
    expect(WfDayBreaks.fromMeShift(me, week[0]).breaks.single['name'], 'Jumma');
    expect(WfDayBreaks.fromMeShift(me, week[1]).breaks, isEmpty);
  });
}
