// Build 97 (A16 test C1, 23 Nov, POL-013: lunch 30 min once, smoking 10, prayer 15, maxBreaksPerDay 3).
// Smoking and prayer were taken, then lunch; the lunch card went back to "Not started" and a second
// lunch started offline (4 breaks, flagged too_many_breaks on the server). Lunch is once a day and
// all breaks together count against the day's limit.
import 'dart:convert';

import 'package:GPS_Workforce_Monitor/Services/wf_break_limits.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const today = '2026-11-23';
  String lunch(String date, {String? end = '15:02:38'}) =>
      jsonEncode({'breakDate': date, 'startTime': '15:01:38', 'endTime': end});

  test('lunches finished today (a running one and other days do not count)', () {
    expect(WfBreakLimits.lunchesTaken([lunch(today)], today), 1);
    expect(WfBreakLimits.lunchesTaken([lunch(today, end: null), lunch('2026-11-22')], today), 0);
    expect(WfBreakLimits.lunchesTaken(null, today), 0);
    expect(WfBreakLimits.lunchesTaken(['not json'], today), 0);
  });

  test('short breaks taken today from the per-type counters', () {
    final c = {'sb_cnt_12_Smoking Break_$today': 1, 'sb_cnt_12_Prayer Break_$today': 1,
      'sb_cnt_12_Smoking Break_2026-11-22': 1, 'other_key': 5};
    expect(WfBreakLimits.shortTaken(c, today), 2);
  });

  test('a second lunch: refused — once a day unless maxPerDay says more', () {
    expect(WfBreakLimits.lunchRefusal(lunches: 1, shortTaken: 0)!.$1, 'Lunch already taken');
    expect(WfBreakLimits.lunchRefusal(lunches: 1, lunchMax: 2, shortTaken: 0), isNull);
    expect(WfBreakLimits.lunchRefusal(lunches: 0, shortTaken: 0), isNull);
  });

  test('the day limit counts every break: 2 short + lunch = 3 of 3', () {
    expect(WfBreakLimits.lunchRefusal(lunches: 0, shortTaken: 3, dayMax: 3)!.$2, 'You have taken all 3 break(s) allowed today.');
    expect(WfBreakLimits.lunchRefusal(lunches: 0, shortTaken: 2, dayMax: 3), isNull);   // the lunch is the 3rd
    expect(WfBreakLimits.dayLimitReached(lunches: 1, shortTaken: 2, dayMax: 3), isTrue);  // no 4th short break
    expect(WfBreakLimits.dayLimitReached(lunches: 1, shortTaken: 1, dayMax: 3), isFalse);
    expect(WfBreakLimits.dayLimitReached(lunches: 5, shortTaken: 5, dayMax: null), isFalse);
  });
}
