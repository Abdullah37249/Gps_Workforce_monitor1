// Build 97 (A16 23 Nov, server 1.36): a clock-in in the overtime waiting time (shift end 1:22,
// overtime counts from 1:27, ends 1:37) showed "Overtime left 14 min" — the time to the automatic
// clock-out — while only 10 min would count. Until it starts counting the tile says when.
// After the overtime end the refusal said "You have used your overtime limit" (5 of 15 min were
// left) and the tile still said "Allowed · 5 min left": both now say the overtime time ended.
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/timer_card.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_end.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime z(String s) => DateTime.parse(s);

// The A16 round: shift 13:12–13:22 PKT (08:12Z–08:22Z), waiting 5, maximum 15, end 13:37 (08:37Z),
// next clock-in opens 24 Nov 08:30 PKT (03:30Z).
Map<String, dynamic> a3({int? remaining = 5, String? next = '2026-11-24T03:30:00.000Z'}) => {
      'date': '2026-11-23', 'kind': 'workday', 'start': '2026-11-23T08:12:00.000Z', 'end': '2026-11-23T08:22:00.000Z',
      'overtime': {'waitingMinutes': 5, 'minimumMinutes': 5, 'maxMinutesPerDay': 15, 'needsApproval': false},
      'overtimeEndAt': '2026-11-23T08:37:00.000Z', 'overtimeEndBy': 'max', 'nextClockInOpensAt': next,
      'dayCapFromFirstClockIn': false,
      'afterShift': {
        'allowed': true, 'code': null, 'clockedInDuringShift': true, 'waitingMinutes': 5,
        'overtimeStartsAt': '2026-11-23T08:27:00.000Z', 'windowEndsAt': '2026-11-24T03:30:00.000Z',
        'remainingMinutes': remaining,
      },
    };

void main() {
  group('the overtime tile in a session', () {
    final end = DateTime(2026, 11, 23, 13, 37);
    final from = DateTime(2026, 11, 23, 13, 27);

    test('in the waiting time: when the overtime starts counting', () {
      final t = overtimeTileFor(DateTime(2026, 11, 23, 13, 22, 56), end, from);
      expect(t.label, 'Overtime from');
      expect(t.value, AppDateFmt.time(from));
      expect(t.value, contains('1:27'));
    });

    test('counting: the minutes left to the overtime end (= the minutes that still count)', () {
      final t = overtimeTileFor(DateTime(2026, 11, 23, 13, 30), end, from);
      expect((t.label, t.value), ('Overtime left', '7 min'));
    });

    test('a clock-in after the wait, or no start known: the minutes left at once', () {
      final at = DateTime(2026, 11, 23, 13, 28);
      expect(overtimeTileFor(at, end, at).label, 'Overtime left');
      expect(overtimeTileFor(at, end, null).value, '9 min');
    });
  });

  group('after the overtime end', () {
    test('the tile: "Ended 01:37 PM" from the end on, nothing before it', () {
      final end = DateTime(2026, 11, 23, 13, 37);
      expect(overtimeEndedValue(DateTime(2026, 11, 23, 13, 36), end), isNull);
      expect(overtimeEndedValue(end, end), 'Ended ${AppDateFmt.time(end)}');
      expect(overtimeEndedValue(DateTime(2026, 11, 23, 13, 45), end), contains('1:37'));
      expect(overtimeEndedValue(DateTime(2026, 11, 23, 13, 45), null), isNull);
    });

    test('the refusal: when it ended and when the next clock-in opens', () {
      final now = z('2026-11-23T08:45:57Z');
      final e = WfOvertimeEnd.clock(z('2026-11-23T08:37:00Z'));
      final n = WfOvertimeEnd.clock(z('2026-11-24T03:30:00Z'));
      expect(WfOvertimeEnd.endedText(a3(), now, 'en'),
          'Overtime for this shift ended at $e. You can clock in again from $n tomorrow.');
      expect(WfOvertimeEnd.endedText(a3(), now, 'ur'), contains(e));
      expect(WfOvertimeEnd.endedText(a3(), now, 'ar'), contains(n));
      // next window unknown / already open: only the first sentence
      expect(WfOvertimeEnd.endedText(a3(next: null), now, 'en'), 'Overtime for this shift ended at $e.');
      expect(WfOvertimeEnd.endedText(a3(next: '2026-11-23T08:40:00.000Z'), now, 'en'), 'Overtime for this shift ended at $e.');
      // the same day later
      expect(WfOvertimeEnd.endedText(a3(next: '2026-11-23T12:00:00.000Z'), now, 'en'),
          endsWith('You can clock in again from ${WfOvertimeEnd.clock(z('2026-11-23T12:00:00Z'))}.'));
    });

    test('a day without shift hours says "today" (as the server 1.38)', () {
      final off = {'date': '2026-11-23', 'kind': 'weekly_off', 'start': null, 'end': null,
        'overtime': {'waitingMinutes': 0, 'minimumMinutes': 15, 'maxMinutesPerDay': 240, 'needsApproval': true},
        'overtimeEndAt': '2026-11-23T10:00:00.000Z', 'nextClockInOpensAt': '2026-11-24T03:30:00.000Z'};
      final e = WfOvertimeEnd.clock(z('2026-11-23T10:00:00Z'));
      expect(WfOvertimeEnd.endedText(off, z('2026-11-23T10:05:00Z'), 'en'), startsWith('Overtime for today ended at $e.'));
      expect(WfOvertimeEnd.endedText(a3(), z('2026-11-23T08:45:57Z'), 'en'), startsWith('Overtime for this shift ended at'));
    });

    test('refused with the end words while minutes were left; limit words only before the end', () {
      final after = WfOvertimeRules.afterShiftRefusal(a3()['afterShift'], z('2026-11-23T08:45:57Z'), entry: a3(), v136: true);
      expect(after!.allowed, isFalse);
      expect(after.refusal!.why, 'after_shift_end');   // the code is unchanged
      expect(after.refusal!.message, startsWith('Overtime for this shift ended at'));
      // limit used before the end: the limit words
      final used = WfOvertimeRules.afterShiftRefusal(a3(remaining: 0)['afterShift'], z('2026-11-23T08:30:00Z'),
          entry: a3(remaining: 0), v136: true);
      expect(used!.refusal!.message, WfOvertimeEnd.limitUsedText('en'));
      // both: the end words (they say when the next clock-in opens)
      final both = WfOvertimeRules.afterShiftRefusal(a3(remaining: 0)['afterShift'], z('2026-11-23T08:45:57Z'),
          entry: a3(remaining: 0), v136: true);
      expect(both!.refusal!.message, startsWith('Overtime for this shift ended at'));
    });
  });

  // A16 round B (offline): the phone ended an overtime session itself at 2:40 because its own count
  // used the minutes up ("Allowed · 0 min left"); /config's older remainingMinutes (15) let a clock-in
  // at 2:40:45 through to the device check.
  group('the phone\'s own minutes left decide too', () {
    final at = z('2026-11-23T08:30:00Z');   // inside the overtime time (counts from 08:27Z, ends 08:37Z)

    test('0 left by the phone\'s count: refused with the limit words', () {
      final r = WfOvertimeRules.afterShiftRefusal(a3(remaining: 15)['afterShift'], at, entry: a3(remaining: 15), v136: true, phoneLeft: 0);
      expect(r!.allowed, isFalse);
      expect(r.refusal!.message, WfOvertimeEnd.limitUsedText('en'));
      expect(WfOvertimeRules.clockInRefusal(at, [a3(remaining: 15)], '2026-11-23', v136: true, phoneLeft: 0)!.message,
          WfOvertimeEnd.limitUsedText('en'));
    });

    test('minutes left by both counts, or the phone\'s unknown: allowed', () {
      expect(WfOvertimeRules.afterShiftRefusal(a3(remaining: 15)['afterShift'], at, entry: a3(remaining: 15), v136: true, phoneLeft: 5)!.allowed, isTrue);
      expect(WfOvertimeRules.afterShiftRefusal(a3(remaining: 15)['afterShift'], at, entry: a3(remaining: 15), v136: true)!.allowed, isTrue);
      expect(WfOvertimeRules.clockInRefusal(at, [a3(remaining: 15)], '2026-11-23', v136: true, phoneLeft: 5), isNull);
    });

    test('the tile\'s number', () {
      expect(WfOvertimeRules.leftInTile('Allowed · 0 min left'), 0);
      expect(WfOvertimeRules.leftInTile('Allowed · 12 min left'), 12);
      expect(WfOvertimeRules.leftInTile('Allowed'), isNull);
      expect(WfOvertimeRules.leftInTile('Not allowed'), isNull);
      expect(WfOvertimeRules.leftInTile(''), isNull);
    });
  });
}
