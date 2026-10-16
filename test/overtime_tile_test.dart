// Home card "Overtime" tile: the server's truth for today (WfOvertimeRules.overtimeTileText).
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';

void main() {
  const today = '2026-10-16';
  Map<String, dynamic> cfg({Map? entry, Map? overtime, Map? now}) => {
        if (overtime != null) 'overtime': overtime,
        if (now != null) 'overtimeNow': now,
        'shifts': [
          {'date': '2026-10-15', 'overtimeAllowed': false},
          if (entry != null) {'date': today, ...entry},
        ],
      };

  test('unknown without /config or without today\'s entry', () {
    expect(WfOvertimeRules.overtimeTileText(null, today), isNull);
    expect(WfOvertimeRules.overtimeTileText(cfg(), today), isNull);
    expect(WfOvertimeRules.overtimeTileText(cfg(entry: {'start': 'x'}), today), isNull);
  });

  test('allowed with the minutes left from overtimeNow', () {
    final c = cfg(entry: {'overtimeAllowed': true}, now: {'remainingTodayMinutes': 45});
    expect(WfOvertimeRules.overtimeTileText(c, today, keptRemaining: 10), 'Allowed · 45 min left');
  });

  test('allowed: kept server minutes when overtimeNow is absent, else plain', () {
    expect(WfOvertimeRules.overtimeTileText(cfg(entry: {'overtimeAllowed': true}), today, keptRemaining: 10),
        'Allowed · 10 min left');
    expect(WfOvertimeRules.overtimeTileText(cfg(entry: {'clockIn': {'afterShiftEnd': 'overtime'}}), today), 'Allowed');
  });

  test('not allowed: today\'s entry, the clock-in rule or the company switch', () {
    expect(WfOvertimeRules.overtimeTileText(cfg(entry: {'overtimeAllowed': false}), today), 'Not allowed');
    expect(WfOvertimeRules.overtimeTileText(cfg(entry: {'overtimeAllowed': true, 'clockIn': {'afterShiftEnd': 'refuse'}}), today),
        'Not allowed');
    expect(WfOvertimeRules.overtimeTileText(cfg(entry: {'overtimeAllowed': true}, overtime: {'enabled': false}), today),
        'Not allowed');
  });

  test('zero minutes left is still shown', () {
    final c = cfg(entry: {'overtimeAllowed': true}, now: {'remainingTodayMinutes': 0});
    expect(WfOvertimeRules.overtimeTileText(c, today), 'Allowed · 0 min left');
  });
}
