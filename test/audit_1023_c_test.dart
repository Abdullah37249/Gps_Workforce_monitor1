import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';

// Audit 23 Oct (F9-01): kept overtime minutes count only on the company day they were kept.
void main() {
  test('dayKey pads', () {
    expect(WfOvertimeRules.dayKey(DateTime(2026, 3, 4)), '2026-03-04');
  });
  test('same day value is used, including 0', () {
    expect(WfOvertimeRules.keptForToday(0, '2026-10-23', '2026-10-23'), 0);
    expect(WfOvertimeRules.keptForToday(45, '2026-10-23', '2026-10-23'), 45);
  });
  test('yesterday or undated value is ignored', () {
    expect(WfOvertimeRules.keptForToday(0, '2026-10-22', '2026-10-23'), isNull);
    expect(WfOvertimeRules.keptForToday(30, null, '2026-10-23'), isNull);
    expect(WfOvertimeRules.keptForToday(null, '2026-10-23', '2026-10-23'), isNull);
  });
}
