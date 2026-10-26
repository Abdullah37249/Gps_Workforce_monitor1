// 26 Oct (stale-data audit): pure helpers behind the Home / attendance stale-data fixes.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_today.dart';
import 'package:GPS_Workforce_Monitor/Screens/schedule_hub_screen.dart' show visitServerStatus;

void main() {
  group('day-change rule (WfConfig.legacyDayStale)', () {
    test('never applied or another day → apply again', () {
      expect(WfConfig.legacyDayStale(null, '2026-10-26'), isTrue);
      expect(WfConfig.legacyDayStale('2026-10-25', '2026-10-26'), isTrue);
    });
    test('same company day → nothing to do', () {
      expect(WfConfig.legacyDayStale('2026-10-26', '2026-10-26'), isFalse);
    });
  });

  group('loop guard (WfConfig.configDiffers)', () {
    test('no saved copy → a change', () {
      expect(WfConfig.configDiffers(null, '{}', null, '"v1"'), isTrue);
      expect(WfConfig.configDiffers('', '{}', null, '"v1"'), isTrue);
    });
    test('the same body → no change', () {
      expect(WfConfig.configDiffers('{"a":1}', '{"a":1}', '"v1"', '"v2"'), isFalse);
    });
    test('same ETag → no change; another body and ETag → change', () {
      expect(WfConfig.configDiffers('{"a":1}', '{"a":2}', '"v1"', '"v1"'), isFalse);
      expect(WfConfig.configDiffers('{"a":1}', '{"a":2}', '"v1"', '"v2"'), isTrue);
      expect(WfConfig.configDiffers('{"a":1}', '{"a":2}', null, '"v2"'), isTrue);
    });
  });

  group('overtime value choice', () {
    const today = '2026-10-26';
    final morning = DateTime(2026, 10, 26, 8);
    final noon = DateTime(2026, 10, 26, 12);
    Map<String, dynamic> cfg(int left) => {
          'overtimeNow': {'remainingTodayMinutes': left},
          'shifts': [
            {'date': today, 'overtimeAllowed': true},
          ],
        };

    test('/config overtimeNow only when fetched today and after the kept value', () {
      expect(WfOvertimeRules.cfgOvertimeNowFresh(noon, morning, today), isTrue);
      expect(WfOvertimeRules.cfgOvertimeNowFresh(noon, null, today), isTrue);
      expect(WfOvertimeRules.cfgOvertimeNowFresh(morning, noon, today), isFalse);   // heartbeat is newer
      expect(WfOvertimeRules.cfgOvertimeNowFresh(DateTime(2026, 10, 25, 23), null, today), isFalse);   // yesterday's
      expect(WfOvertimeRules.cfgOvertimeNowFresh(null, null, today), isFalse);
    });

    test('the kept (date-checked) minutes win when /config is not fresher', () {
      expect(WfOvertimeRules.overtimeTileText(cfg(45), today, keptRemaining: 10, cfgNowFresh: false),
          'Allowed · 10 min left');
      expect(WfOvertimeRules.overtimeTileText(cfg(45), today, keptRemaining: 10, cfgNowFresh: true),
          'Allowed · 45 min left');
      // /config from yesterday and nothing kept for today → no number at all
      expect(WfOvertimeRules.overtimeTileText(cfg(45), today, cfgNowFresh: false), 'Allowed');
    });
  });

  group('todayEntry rule', () {
    test('the date wins', () {
      final s = {'week': [
        {'date': '2026-10-25', 'end': '12:15', 'today': true},
        {'date': '2026-10-26', 'end': '18:00'},
      ]};
      expect(WfToday.todayEntry(s, '2026-10-26')!['end'], '18:00');
    });
    test('a dated week without today (an old 304 copy) → none, never the flagged day', () {
      final s = {'week': [
        {'date': '2026-10-19', 'end': '12:15', 'today': true},
        {'date': '2026-10-20', 'end': '18:00'},
      ]};
      expect(WfToday.todayEntry(s, '2026-10-26'), isNull);
      expect(WfToday.currentEntry(s, '2026-10-26', DateTime(2026, 10, 26, 9)), isNull);
    });
    test('a week without dates (old server) still uses the today flag', () {
      final s = {'week': [
        {'kind': 'off'},
        {'kind': 'workday', 'today': true},
      ]};
      expect(WfToday.todayEntry(s, '2026-10-26')!['kind'], 'workday');
    });
  });

  group('visit status from the server', () {
    test('pending / planned are kept as "Pending" (the server beats the phone)', () {
      expect(visitServerStatus('pending'), 'Pending');
      expect(visitServerStatus('planned'), 'Pending');
      expect(visitServerStatus('Completed'), 'Completed');
      expect(visitServerStatus(''), isNull);
      expect(visitServerStatus('something_new'), isNull);
    });
  });

  test('WfToday.reset forgets the day and the shift', () {
    WfToday.lastCompanyToday = DateTime(2026, 10, 25);
    WfToday.lastShiftFetchOk = true;
    WfToday.reset();
    expect(WfToday.lastCompanyToday, isNull);
    expect(WfToday.lastShiftFetchOk, isFalse);
  });
}
