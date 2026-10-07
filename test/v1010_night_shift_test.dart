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
}
