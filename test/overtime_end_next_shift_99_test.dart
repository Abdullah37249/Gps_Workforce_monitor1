import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';

// A16 24 Nov (build 99): overtime clock-in at 14:10 after a 13:00–14:10 shift (overtimeEndAt 14:45)
// with the next shift 01:00–03:00 the next day was armed for 03:00 instead of 14:45.
void main() {
  final shifts = [
    {'start': '2026-11-24T08:00:00Z', 'end': '2026-11-24T09:10:00Z', 'overtimeEndAt': '2026-11-24T09:45:00Z'},
    {'start': '2026-11-24T20:00:00Z', 'end': '2026-11-24T22:00:00Z', 'overtimeEndAt': '2026-11-24T22:30:00Z'},
  ];

  test('overtime clock-in does not take the next shift (within 12 h) as its own', () {
    expect(WfShiftClock.shiftEndFor(DateTime.utc(2026, 11, 24, 9, 10, 40), shifts), isNull);
    expect(WfShiftClock.shiftStartFor(DateTime.utc(2026, 11, 24, 9, 10, 40), shifts), isNull);
  });

  test('the overtime session ends at overtimeEndAt, not at the next shift end', () {
    final d = WfShiftClock.deadline(
        clockIn: DateTime.utc(2026, 11, 24, 9, 10, 40), shifts: shifts, overtimeEndAt: DateTime.utc(2026, 11, 24, 9, 45));
    expect(d!.at.toUtc(), DateTime.utc(2026, 11, 24, 9, 45));
  });

  test('after the overtime window an early clock-in still belongs to the next shift', () {
    expect(WfShiftClock.shiftEndFor(DateTime.utc(2026, 11, 24, 19, 35), shifts), DateTime.utc(2026, 11, 24, 22));
  });

  test('a clock-in inside a shift is unchanged', () {
    expect(WfShiftClock.shiftEndFor(DateTime.utc(2026, 11, 24, 8, 30), shifts), DateTime.utc(2026, 11, 24, 9, 10));
  });
}
