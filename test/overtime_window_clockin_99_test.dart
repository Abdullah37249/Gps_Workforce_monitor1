// Build 99 (iPhone test 23 Nov): from 21:00 a Monday 09:00–18:00 overtime clock-in was refused "Too early to
// clock in" — the next shift (Tuesday 09:00) is within runningShift's 12 h look-ahead, so its clock-in window
// was applied — while overtime ran until 22:00. Inside the ended shift's overtime window a clock-in is that
// shift's overtime.
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // PKT = UTC+5: Mon 09:00–18:00 = 04:00–13:00Z, overtime until 22:00 = 17:00Z; Tue 09:00 = 04:00Z
  final shifts = [
    {'date': '2026-11-23', 'start': '2026-11-23T04:00:00Z', 'end': '2026-11-23T13:00:00Z',
     'overtimeAllowed': true, 'overtimeEndAt': '2026-11-23T17:00:00Z'},
    {'date': '2026-11-24', 'start': '2026-11-24T04:00:00Z', 'end': '2026-11-24T13:00:00Z',
     'overtimeAllowed': true, 'overtimeEndAt': '2026-11-24T17:00:00Z'},
  ];

  test('21:30 on Monday is inside Monday\'s overtime window (the next shift is 11.5 h away)', () {
    expect(WfShiftClock.inOvertimeWindow(DateTime.utc(2026, 11, 23, 16, 30), shifts), isTrue);
    // the bug: the look-ahead already picks Tuesday's shift
    expect(WfShiftClock.runningShift(DateTime.utc(2026, 11, 23, 16, 30), shifts)?['date'], '2026-11-24');
  });

  test('during the shift, after the overtime end, or before the shift → not in the window', () {
    expect(WfShiftClock.inOvertimeWindow(DateTime.utc(2026, 11, 23, 10), shifts), isFalse);
    expect(WfShiftClock.inOvertimeWindow(DateTime.utc(2026, 11, 23, 17, 0), shifts), isFalse);   // 22:00 sharp
    expect(WfShiftClock.inOvertimeWindow(DateTime.utc(2026, 11, 24, 3, 40), shifts), isFalse);   // Tue 08:40
  });

  test('overtime switched off that day, or no overtime end sent → never', () {
    final off = [
      {...shifts[0], 'overtimeAllowed': false},
      {'start': '2026-11-24T04:00:00Z', 'end': '2026-11-24T13:00:00Z'},
    ];
    expect(WfShiftClock.inOvertimeWindow(DateTime.utc(2026, 11, 23, 16, 30), off), isFalse);
    expect(WfShiftClock.inOvertimeWindow(DateTime.utc(2026, 11, 24, 15), off), isFalse);
  });
}
