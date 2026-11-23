// Build 99 (iPhone test 23 Nov): off duty, the Overtime tile said "Allowed · 195 min left" (the day's
// 240 − 45 used) while the overtime window ended at 22:00, 89 min away. It now never says more than the
// minutes left in the window.
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final end = DateTime(2026, 11, 23, 22, 0);

  test('the window ends sooner than the minutes left → the window wins', () {
    expect(WfOvertimeRules.capToWindow('Allowed · 195 min left', DateTime(2026, 11, 23, 20, 31), end),
        'Allowed · 89 min left');
    expect(WfOvertimeRules.capToWindow('Allowed · 240 min left', DateTime(2026, 11, 23, 19, 30), end),
        'Allowed · 150 min left');
  });

  test('fewer minutes left than the window → unchanged', () {
    expect(WfOvertimeRules.capToWindow('Allowed · 30 min left', DateTime(2026, 11, 23, 20, 31), end),
        'Allowed · 30 min left');
  });

  test('no window, a window already over, or another text → unchanged', () {
    final now = DateTime(2026, 11, 23, 20, 31);
    expect(WfOvertimeRules.capToWindow('Allowed · 195 min left', now, null), 'Allowed · 195 min left');
    expect(WfOvertimeRules.capToWindow('Allowed · 195 min left', DateTime(2026, 11, 23, 22, 5), end),
        'Allowed · 195 min left');   // "Ended 10:00 PM" shows instead
    expect(WfOvertimeRules.capToWindow('Not allowed', now, end), 'Not allowed');
    expect(WfOvertimeRules.capToWindow('Allowed', now, end), 'Allowed');
  });

  test('the last minute of the window shows 0, never a negative number', () {
    expect(WfOvertimeRules.capToWindow('Allowed · 195 min left', DateTime(2026, 11, 23, 21, 59, 30), end),
        'Allowed · 0 min left');
  });
}
