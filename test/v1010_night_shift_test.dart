import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';

// v10.10 night shifts: the running shift comes from /config shifts[] (yesterday … +6 days),
// not from the phone's weekday.
void main() {
  Map<String, dynamic> sh(DateTime s, DateTime e, {List breaks = const []}) => {
        'start': s.toUtc().toIso8601String(),
        'end': e.toUtc().toIso8601String(),
        'spansMidnight': e.day != s.day,
        'kind': 'workday',
        'breaks': breaks,
      };
  final mon = sh(DateTime(2026, 10, 5, 22), DateTime(2026, 10, 6, 6), breaks: [{'start': '02:00', 'end': '02:30'}]);
  final tue = sh(DateTime(2026, 10, 6, 22), DateTime(2026, 10, 7, 6), breaks: [{'start': '23:30', 'end': '00:15'}]);
  final shifts = [mon, tue];

  test('00:30 belongs to the shift that started yesterday', () {
    expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 0, 30), shifts), same(mon));
  });

  test('after the end, the next shift (within 12 h of its start) is the running one', () {
    expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 12), shifts), same(tue));
  });

  test('shortly after the end with nothing next, the ended shift is returned', () {
    expect(WfShiftClock.runningShift(DateTime(2026, 10, 7, 7), shifts), same(tue));
  });

  test('a break earlier than the start time falls on the next date', () {
    final w = WfShiftClock.breakWindow(mon, {'start': '02:00', 'end': '02:30'})!;
    expect(w.start, DateTime(2026, 10, 6, 2));
    expect(w.end, DateTime(2026, 10, 6, 2, 30));
  });

  test('a break crossing midnight ends on the next date', () {
    final w = WfShiftClock.breakWindow(tue, {'start': '23:30', 'end': '00:15'})!;
    expect(w.start, DateTime(2026, 10, 6, 23, 30));
    expect(w.end, DateTime(2026, 10, 7, 0, 15));
  });

  test('clock-in at 00:30 is not "after shift end"; at 07:00 it is', () {
    expect(WfShiftClock.afterShiftEnd(DateTime(2026, 10, 6, 0, 30), shifts), isFalse);
    expect(WfShiftClock.afterShiftEnd(DateTime(2026, 10, 7, 7), shifts), isTrue);
  });

  test('automatic clock-out for a 00:30 clock-in is 06:00 the next morning', () {
    final d = WfShiftClock.deadline(clockIn: DateTime(2026, 10, 6, 0, 30), shifts: shifts, autoClockOut: {'atShiftEnd': true});
    expect(d!.at, DateTime(2026, 10, 6, 6));
  });

  group('more angles', () {
    test('back-to-back night shifts: 21:59 belongs to the next one, 05:59 to the current', () {
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 21, 59), shifts), same(tue));
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 5, 59), shifts), same(mon));
    });

    test('exactly at the end the shift is over (not after-shift-end before it)', () {
      expect(WfShiftClock.afterShiftEnd(DateTime(2026, 10, 6, 5, 59), shifts), isFalse);
      expect(WfShiftClock.afterShiftEnd(DateTime(2026, 10, 6, 6), shifts), isTrue);
    });

    test('day off after a night shift: 00:30 still uses the night shift', () {
      final off = {...sh(DateTime(2026, 10, 7, 9), DateTime(2026, 10, 7, 17)), 'kind': 'off'};
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 0, 30), [mon, off]), same(mon));
    });

    test('a different day shift the next morning does not replace the night shift at 00:30', () {
      final day = sh(DateTime(2026, 10, 6, 9), DateTime(2026, 10, 6, 17));
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 0, 30), [mon, day]), same(mon));
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 6, 30), [mon, day]), same(day));
    });

    test('overtime clock-in after a night shift has no shift-end deadline, only max hours', () {
      final d = WfShiftClock.deadline(clockIn: DateTime(2026, 10, 6, 6, 10), shifts: [mon],
          autoClockOut: {'atShiftEnd': true, 'maxOpenHours': 4});
      expect(d!.at, DateTime(2026, 10, 6, 10, 10));
      expect(d.reason, WfShiftClock.maxOpenReason);
    });

    test('max open hours earlier than the shift end wins', () {
      final d = WfShiftClock.deadline(clockIn: DateTime(2026, 10, 5, 22), shifts: [mon],
          autoClockOut: {'atShiftEnd': true, 'maxOpenHours': 6});
      expect(d!.at, DateTime(2026, 10, 6, 4));
    });

    test('early clock-in before a night shift ends at its end', () {
      final d = WfShiftClock.deadline(clockIn: DateTime(2026, 10, 5, 21, 40), shifts: shifts,
          autoClockOut: {'atShiftEnd': true});
      expect(d!.at, DateTime(2026, 10, 6, 6));
    });

    test('a break exactly at the start time is on the start date', () {
      final w = WfShiftClock.breakWindow(mon, {'start': '22:00', 'end': '22:15'})!;
      expect(w.start, DateTime(2026, 10, 5, 22));
    });

    test('unreadable data is ignored', () {
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 6, 1), [{'start': 'x', 'end': null}, 'junk']), isNull);
      expect(WfShiftClock.breakWindow(mon, {'start': '25:00', 'end': '02:00'}), isNull);
      expect(WfShiftClock.breakWindow(mon, {'start': '', 'end': ''}), isNull);
    });

    test('nothing near: no running shift', () {
      expect(WfShiftClock.runningShift(DateTime(2026, 10, 1), shifts), isNull);
    });
  });
}
