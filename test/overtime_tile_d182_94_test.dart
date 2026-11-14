import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';

Map<String, dynamic> cfg(Map<String, dynamic> after) => {
  'overtime': {'enabled': true},
  'overtimeNow': {'remainingTodayMinutes': 240},
  'shifts': [{'date': '2026-11-14', 'overtimeAllowed': true, 'afterShift': after}],
};

void main() {
  test('Pixel 14 Nov: afterShift not allowed → tile says Not allowed, not "240 min left"', () {
    expect(WfOvertimeRules.overtimeTileText(cfg({'allowed': false, 'code': 'AFTER_SHIFT_NOT_ALLOWED'}), '2026-11-14'), 'Not allowed');
  });
  test('limit used → Not allowed', () {
    expect(WfOvertimeRules.overtimeTileText(cfg({'allowed': false, 'code': 'OVERTIME_LIMIT_USED'}), '2026-11-14'), 'Not allowed');
  });
  test('not started yet → older fields decide (as before)', () {
    expect(WfOvertimeRules.overtimeTileText(cfg({'allowed': false, 'code': 'OVERTIME_NOT_STARTED'}), '2026-11-14'), 'Allowed · 240 min left');
  });
  test('allowed → minutes left', () {
    expect(WfOvertimeRules.overtimeTileText(cfg({'allowed': true}), '2026-11-14'), 'Allowed · 240 min left');
  });
}
