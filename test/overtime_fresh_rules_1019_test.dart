// Owner (19 Oct): an overtime clock-in needs the company rules updated TODAY; a normal shift
// clock-in still works fully offline.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';

void main() {
  // Tue 20 Oct: shift 09:00–18:00 (UTC here for simplicity); Wed 21 Oct: day off (no start)
  final shifts = [
    {'date': '2026-10-20', 'start': '2026-10-20T09:00:00Z', 'end': '2026-10-20T18:00:00Z'},
    {'date': '2026-10-21', 'start': null, 'end': null},
    {'date': '2026-10-22', 'start': '2026-10-22T09:00:00Z', 'end': '2026-10-22T18:00:00Z'},
  ];

  test('overtime clock-in: after the shift end, or on a day without a shift', () {
    expect(WfOvertimeRules.isOvertimeClockIn(DateTime.utc(2026, 10, 20, 18, 5), shifts, '2026-10-20'), isTrue);
    expect(WfOvertimeRules.isOvertimeClockIn(DateTime.utc(2026, 10, 21, 10), shifts, '2026-10-21'), isTrue);
  });

  test('a normal shift clock-in (during or early for a shift) is never an overtime clock-in', () {
    expect(WfOvertimeRules.isOvertimeClockIn(DateTime.utc(2026, 10, 20, 10), shifts, '2026-10-20'), isFalse);
    expect(WfOvertimeRules.isOvertimeClockIn(DateTime.utc(2026, 10, 20, 8, 40), shifts, '2026-10-20'), isFalse);
    expect(WfOvertimeRules.isOvertimeClockIn(DateTime.utc(2026, 10, 22, 8), shifts, '2026-10-22'), isFalse);
  });

  test('rules count as old unless the server confirmed them today', () {
    expect(WfOvertimeRules.rulesTooOld(null, '2026-10-20'), isTrue);
    expect(WfOvertimeRules.rulesTooOld(DateTime(2026, 10, 19, 23, 50), '2026-10-20'), isTrue);
    expect(WfOvertimeRules.rulesTooOld(DateTime(2026, 10, 20, 0, 5), '2026-10-20'), isFalse);
    expect(WfOvertimeRules.rulesTooOld(DateTime(2026, 10, 20, 17, 59), '2026-10-20'), isFalse);
  });

  test('the message tells the employee what to do', () {
    expect(WfOvertimeRules.staleRulesText, startsWith('Connect to the internet to clock in for overtime'));
  });
}
