// E2E phone test 21 Nov (METAX1, server settings changed live): the app fixes.
import 'package:GPS_Workforce_Monitor/Repositories/short_break_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/background_tracker.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timeline.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_early_out.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_worked_today.dart';
import 'package:GPS_Workforce_Monitor/ui/app_toast.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('any-time lunch (POL-001 with a 60-min lunch, no window)', () {
    final day = WfDayBreaks.select({'breaks': [
      {'id': 'lunch', 'name': 'Lunch Break', 'start': null, 'end': null, 'minutes': 60, 'kind': 'normal'},
      {'id': 'prayer', 'name': 'Prayer Break', 'start': null, 'end': null, 'minutes': 15, 'kind': 'short'},
      {'id': 'smoke', 'name': 'Smoking Break', 'minutes': 10, 'kind': 'short'},
    ]});

    test('the Lunch tab finds it', () {
      final l = WfDayBreaks.anyTimeLunch(day.breaks);
      expect(l?['id'], 'lunch');
      expect(l?['minutes'], 60);
    });

    test('the Short breaks tab no longer lists it a second time', () {
      expect(ShortBreakRepository.modelsOf(day.breaks, null).map((m) => m.breakType), ['Prayer Break', 'Smoking Break']);
    });

    test('a lunch with a window, a short break or a 0-minute lunch is not an any-time lunch', () {
      expect(WfDayBreaks.anyTimeLunch(WfDayBreaks.select({'breaks': [
        {'id': 'l', 'name': 'Lunch', 'kind': 'normal', 'window': {'start': '13:00', 'end': '14:00'}, 'durationMinutes': 60},
      ]}).breaks), isNull);
      expect(WfDayBreaks.anyTimeLunch(WfDayBreaks.select({'breaks': [
        {'id': 't', 'name': 'Tea', 'minutes': 15},
      ]}).breaks), isNull);
      expect(WfDayBreaks.anyTimeLunch(WfDayBreaks.select({'breaks': [
        {'id': 'l', 'name': 'Lunch', 'kind': 'lunch', 'minutes': 0},
      ]}).breaks), isNull);
      // the older contract's kind 'lunch' counts too
      expect(WfDayBreaks.anyTimeLunch(WfDayBreaks.select({'breaks': [
        {'id': 'l', 'name': 'Lunch', 'kind': 'lunch', 'durationMinutes': 45},
      ]}).breaks)?['minutes'], 45);
    });
  });

  test('a break event sent after a failed try or > 2 min late goes as offline', () {
    final at = DateTime.utc(2026, 11, 21, 10, 37, 4);
    expect(WfBreaks.isOfflineSend(tried: false, at: at, now: at.add(const Duration(seconds: 3))), isFalse);
    expect(WfBreaks.isOfflineSend(tried: true, at: at, now: at.add(const Duration(seconds: 3))), isTrue);
    // the DS test: ended 15:37:04 with the network blocked, sent 15:38:55
    expect(WfBreaks.isOfflineSend(tried: false, at: at, now: at.add(const Duration(minutes: 3))), isTrue);
  });

  group('location ageS on clock-in / clock-out', () {
    final when = DateTime.utc(2026, 11, 21, 11, 10);
    test('the fix\'s own age', () {
      expect(WfApi.fixAgeAt(when.subtract(const Duration(seconds: 14)), when), 14);
      expect(WfApi.fixAgeAt(when, when), 0);
      expect(WfApi.fixAgeAt(when.add(const Duration(seconds: 3)), when), 0);   // clock skew
      expect(WfApi.fixAgeAt(when.add(const Duration(minutes: 1)), when), isNull);
    });
    test('a fresh fix (0) is sent — it was dropped and the server stored null', () {
      expect(WfApi.punchAgeS(kept: 0), 0);
      expect(WfApi.punchAgeS(fromFix: 0), 0);
    });
    test('order: reused last good fix, then the age kept with the record, then the fix\'s own', () {
      expect(WfApi.punchAgeS(lastKnown: 40, kept: 5, fromFix: 1), 40);
      expect(WfApi.punchAgeS(kept: 277, fromFix: 1), 277);
      expect(WfApi.punchAgeS(fromFix: 9), 9);
      expect(WfApi.punchAgeS(), isNull);
    });
  });

  test('a geofence refusal for a weak fix says weak GPS, not "outside your location"', () {
    expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"GEOFENCE_REFUSED","message":"You were outside your allowed location","geo":{"reason":"WEAK_GPS"}}'),
        WfOvertimeRules.refusedText('WEAK_GPS'));
    expect(WfOvertimeRules.weakGpsRefusal({'receipt': {'status': 'refused', 'code': 'WEAK_GPS'}}), isTrue);
    expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"GEOFENCE_REFUSED","message":"Outside","geo":{"reason":"OUTSIDE"}}'), 'Outside');
  });

  test('errors and warnings stay 5 s, the rest 3 s', () {
    expect(AppToast.defaultDuration(ToastTone.error), const Duration(seconds: 5));
    expect(AppToast.defaultDuration(ToastTone.warning), const Duration(seconds: 5));
    expect(AppToast.defaultDuration(ToastTone.success), const Duration(seconds: 3));
  });

  test('the battery question at clock-in at most once a week', () {
    final now = DateTime(2026, 11, 21, 12);
    expect(BackgroundTracker.shouldAskBattery(null, now), isTrue);
    expect(BackgroundTracker.shouldAskBattery(now.subtract(const Duration(hours: 1)), now), isFalse);
    expect(BackgroundTracker.shouldAskBattery(now.subtract(const Duration(days: 7)), now), isTrue);
  });

  test('My timeline: rows that ended before the day are dropped; "Explain this" only on the start day', () {
    final d = TimelineDay.parse({'day': '2026-11-21', 'rows': [
      {'id': 'old', 'kind': 'period', 'category': 'network', 'label': 'Wi-Fi off', 'at': '2026-10-28T05:00:00Z', 'endedAt': '2026-10-28T06:00:00Z', 'minutes': 60},
      {'id': 'open', 'kind': 'period', 'category': 'network', 'label': 'Wi-Fi off', 'at': '2026-11-10T05:00:00Z', 'minutes': 30},
      {'id': 'today', 'kind': 'period', 'category': 'network', 'label': 'Offline', 'at': '2026-11-21T07:40:00Z', 'endedAt': '2026-11-21T07:50:00Z', 'minutes': 10},
    ]});
    expect(d.rows.map((r) => r.id), ['open', 'today']);
    final day = DateTime(2026, 11, 21);
    expect(d.rows.firstWhere((r) => r.id == 'open').canExplainOn(day), isFalse);
    expect(d.rows.firstWhere((r) => r.id == 'today').canExplainOn(day), isTrue);
  });

  test('overtime: each session gets the cap minus what was already worked today', () {
    expect(WfOvertimeRules.allowedMinutes(10, 10, 0), 10);
    expect(WfOvertimeRules.allowedMinutes(10, 10, 3), 7);    // the server still said 10 (rounded day)
    expect(WfOvertimeRules.allowedMinutes(4, 10, 3), 4);     // the server knows less is left
    expect(WfOvertimeRules.allowedMinutes(null, 10, 12), -2);
    expect(WfOvertimeRules.allowedMinutes(10, null, 3), 10);
  });

  test('overtime tile: minutes left never above cap minus today\'s used', () {
    final cfg = {'overtime': {'dailyCapMinutes': 10}};
    expect(WfOvertimeRules.tileWithUsed('Allowed · 10 min left', cfg, 13), 'Allowed · 0 min left');
    expect(WfOvertimeRules.tileWithUsed('Allowed · 10 min left', cfg, 3), 'Allowed · 7 min left');
    expect(WfOvertimeRules.tileWithUsed('Not allowed', cfg, 3), 'Not allowed');
    expect(WfOvertimeRules.tileWithUsed('Allowed · 10 min left', cfg, 0), 'Allowed · 10 min left');
  });

  test('owner 21 Nov: a clock-out before the shift starts is not an early exit', () {
    final start = DateTime(2026, 11, 21, 17, 5), end = DateTime(2026, 11, 21, 17, 25);
    expect(WfEarlyOut.minutesEarly(end, DateTime(2026, 11, 21, 16, 57), shiftStart: start), 0);
    expect(WfEarlyOut.minutesEarly(end, DateTime(2026, 11, 21, 17, 8), shiftStart: start), 17);
    expect(WfEarlyOut.minutesEarly(end, DateTime(2026, 11, 21, 16, 57)), 28);   // start unknown: as before
    final shifts = [{'date': '2026-11-21', 'start': '2026-11-21T12:05:00Z', 'end': '2026-11-21T12:25:00Z'}];
    expect(WfShiftClock.shiftStartFor(DateTime.utc(2026, 11, 21, 11, 58), shifts), DateTime.utc(2026, 11, 21, 12, 5));
  });

  group('owner 21 Nov: overtime stopped during an overtime session', () {
    final cfg = {'shifts': [{'date': '2026-11-21', 'afterShift': {'allowed': false, 'code': 'OVERTIME_LIMIT_USED'}}]};
    test('switched off / not allowed → rules changed; limit used → overtime end; allowed → goes on', () {
      expect(WfShiftClock.overtimeStopReason('Not allowed', const {}, '2026-11-21'), WfOvertimeRules.rulesChangedReason);
      expect(WfShiftClock.overtimeStopReason('Not allowed', cfg, '2026-11-21'), WfOvertimeRules.overtimeReason);
      expect(WfShiftClock.overtimeStopReason('Allowed · 0 min left', const {}, '2026-11-21'), WfOvertimeRules.overtimeReason);
      expect(WfShiftClock.overtimeStopReason('Allowed · 6 min left', const {}, '2026-11-21'), isNull);
      expect(WfShiftClock.overtimeStopReason('Allowed', const {}, '2026-11-21'), isNull);
    });
    test('overtime past midnight belongs to the shift\'s own day', () {
      final shifts = [
        {'date': '2026-11-21', 'start': '2026-11-21T17:00:00Z', 'end': '2026-11-21T22:00:00Z'},
        {'date': '2026-11-22', 'start': '2026-11-22T17:00:00Z', 'end': '2026-11-22T22:00:00Z'},
      ];
      expect(WfShiftClock.endedShiftDate(DateTime.utc(2026, 11, 22, 0, 30), shifts), '2026-11-21');
      expect(WfShiftClock.endedShiftDate(DateTime.utc(2026, 11, 21, 20), shifts), isNull);
    });
    test('the home line names it', () {
      expect(WfWorkedToday.autoOutWhy(WfOvertimeRules.rulesChangedReason), 'overtime rules changed');
      expect(WfWorkedToday.autoOutWhy(WfOvertimeRules.overtimeReason), 'overtime ended');
    });
  });
}
