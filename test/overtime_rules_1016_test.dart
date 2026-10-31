// Owner rules (server 16 Oct 21:00): clock-in after shift end, overtime auto clock-out, refused replies.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';

Map<String, dynamic> day(String date, String? start, String? end, String rule, {bool hasRule = true}) => {
      'date': date,
      'start': start,
      'end': end,
      'hasShiftRule': hasRule,
      'overtimeAllowed': rule == 'overtime',
      'clockIn': {'afterShiftEnd': rule},
    };

void main() {
  group('clockInRefusal', () {
    final mon = day('2026-10-12', '2026-10-12T04:00:00Z', '2026-10-12T12:00:00Z', 'refuse');
    test('inside the shift → allowed', () {
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 8), [mon], '2026-10-12'), isNull);
    });
    test('after the end with refuse → blocked', () {
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 13), [mon], '2026-10-12')?.why, 'after_shift_end');
    });
    test('after the end with overtime → allowed', () {
      final m = day('2026-10-12', '2026-10-12T04:00:00Z', '2026-10-12T12:00:00Z', 'overtime');
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 13), [m], '2026-10-12'), isNull);
    });
    test('off day with refuse → blocked all day', () {
      final off = day('2026-10-12', null, null, 'refuse');
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 6), [off], '2026-10-12')?.why, 'no_shift_day');
    });
    test('hasShiftRule false → never blocked', () {
      final off = day('2026-10-12', null, null, 'refuse', hasRule: false);
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 6), [off], '2026-10-12'), isNull);
    });
    test('night shift: allowed before its end on the next date, blocked after', () {
      final n = day('2026-10-12', '2026-10-12T17:00:00Z', '2026-10-13T01:00:00Z', 'refuse');
      final tue = day('2026-10-13', '2026-10-13T17:00:00Z', '2026-10-14T01:00:00Z', 'refuse');
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 13, 0, 30), [n, tue], '2026-10-13'), isNull);
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 13, 2), [n, tue], '2026-10-13')?.why, 'after_shift_end');
    });
    test('old server (no rule field) → never blocked', () {
      final old = {'date': '2026-10-12', 'start': '2026-10-12T04:00:00Z', 'end': '2026-10-12T12:00:00Z', 'hasShiftRule': true};
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 13), [old], '2026-10-12'), isNull);
    });
  });

  test('refusedMessage reads a 200 refused reply', () {
    expect(WfOvertimeRules.refusedMessage('{"refused":true,"accepted":false,"code":"OVERTIME_NOT_ALLOWED","message":"No overtime"}'),
        'No overtime');
    expect(WfOvertimeRules.refusedMessage('{"id":"x","sessionId":"y"}'), isNull);
  });

  test('owner rule: a shift session ends at shift end even with overtime allowed', () {
    final d = WfShiftClock.deadline(
        clockIn: DateTime.utc(2026, 10, 16, 7, 45),
        shifts: [{'start': '2026-10-16T04:00:00Z', 'end': '2026-10-16T08:35:00Z'}],
        autoClockOut: {'atShiftEnd': true, 'maxOpenHours': 16});
    expect(d!.at.toUtc(), DateTime.utc(2026, 10, 16, 8, 35));
    expect(d.reason, WfShiftClock.shiftEndReason);
  });

  test('owner rule: an overtime clock-in after shift end runs for the allowed minutes from that clock-in', () {
    final d = WfShiftClock.deadline(
        clockIn: DateTime.utc(2026, 10, 16, 9, 0),
        shifts: [{'start': '2026-10-16T04:00:00Z', 'end': '2026-10-16T08:35:00Z'}],
        autoClockOut: {'atShiftEnd': true, 'maxOpenHours': 16},
        overtimeMinutes: 10);
    expect(d!.at.toUtc(), DateTime.utc(2026, 10, 16, 9, 10));
    expect(d.reason, WfOvertimeRules.overtimeReason);
  });

  test('noteServer keeps the overtime minutes only while clocked out', () async {
    SharedPreferences.setMockInitialValues({});
    await WfOvertimeRules.noteServer({'remainingTodayMinutes': 30});
    await WfOvertimeRules.noteServer({'remainingTodayMinutes': 5}, remaining: false);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(WfOvertimeRules.kRemaining), 30);
  });

  test('NO_SHIFT: hasShiftRule false with refuse NO_SHIFT → blocked; without it → allowed', () {
    final ns = {'date': '2026-10-12', 'start': null, 'end': null, 'hasShiftRule': false,
      'clockIn': {'afterShiftEnd': 'refuse', 'refuse': 'NO_SHIFT'}};
    expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 6), [ns], '2026-10-12')?.message,
        WfOvertimeRules.noShiftText);
    final old = {'date': '2026-10-12', 'hasShiftRule': false};
    expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 12, 6), [old], '2026-10-12'), isNull);
  });

  group('NO_SHIFT only from today (prod 31 Oct, GULHA1 EMP-0005 first day)', () {
    Map<String, dynamic> noShift(String date) => {'date': date, 'start': null, 'end': null, 'hasShiftRule': false,
      'clockIn': {'afterShiftEnd': 'refuse', 'refuse': 'NO_SHIFT'}};
    // his /config: yesterday before POL-004 existed, today 09:00–18:00 PKT, Friday off
    final shifts = [
      noShift('2026-10-30'),
      day('2026-10-31', '2026-10-31T04:00:00Z', '2026-10-31T13:00:00Z', 'refuse'),
      day('2026-11-01', '2026-11-01T04:00:00Z', '2026-11-01T13:00:00Z', 'refuse'),
    ];
    test('yesterday without a shift does not block today\'s shift', () {
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 6, 16), shifts, '2026-10-31'), isNull);
    });
    test('before and after today\'s shift: today\'s own rules decide', () {
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 3), shifts, '2026-10-31'), isNull);
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 14), shifts, '2026-10-31')?.why, 'after_shift_end');
    });
    test('today without a shift still blocks, even with a shift tomorrow', () {
      final s = [noShift('2026-10-31'), day('2026-11-01', '2026-11-01T04:00:00Z', '2026-11-01T13:00:00Z', 'refuse')];
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 6), s, '2026-10-31')?.message,
          WfOvertimeRules.noShiftText);
    });
    test('a night shift from yesterday still running wins over today without a shift', () {
      final s = [day('2026-10-30', '2026-10-30T17:00:00Z', '2026-10-31T01:00:00Z', 'refuse'), noShift('2026-10-31')];
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 0, 30), s, '2026-10-31'), isNull);
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 2), s, '2026-10-31')?.why, 'no_shift_rule');
    });
    test('an assignment ending today: after today\'s shift its own rule decides, not tomorrow\'s entry', () {
      final s = [day('2026-10-31', '2026-10-31T04:00:00Z', '2026-10-31T13:00:00Z', 'overtime'), noShift('2026-11-01')];
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 14), s, '2026-10-31'), isNull);
    });
    test('the server sends refuse on today\'s entry only (S1): yesterday without refuse changes nothing', () {
      final s = [{'date': '2026-10-30', 'start': null, 'end': null, 'hasShiftRule': false}, ...shifts.skip(1)];
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 6, 16), s, '2026-10-31'), isNull);
    });
    test('Haris at 11:16 PKT: allowed, and the selfie is asked for (POL-006 from 31 Oct)', () {
      final today = {...shifts[1], 'dayRules': {'selfie': {'clockIn': true, 'clockOut': true}}};
      final cfg = {'shifts': [shifts[0], today, shifts[2]], 'selfie': {'clockIn': true, 'clockOut': true}};
      final at = DateTime.utc(2026, 10, 31, 6, 16);
      expect(WfOvertimeRules.clockInRefusal(at, cfg['shifts'] as List, '2026-10-31'), isNull);
      expect(WfConfig.selfieRuleAt(cfg, at, clockIn: true), isTrue);
    });
  });

  group('NOT_EMPLOYED: before the joining date (server day kind not_employed)', () {
    final join = day('2026-11-02', '2026-11-02T04:00:00Z', '2026-11-02T13:00:00Z', 'refuse');
    test('kind not_employed today → refused with its own words', () {
      final s = [{'date': '2026-10-31', 'kind': 'not_employed', 'start': null, 'end': null, 'hasShiftRule': false}, join];
      final r = WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 6), s, '2026-10-31');
      expect(r?.why, 'not_employed');
      expect(r?.message, WfOvertimeRules.notEmployedText);
    });
    test('refuse NOT_EMPLOYED today (no kind) → refused the same', () {
      final s = [{'date': '2026-10-31', 'start': null, 'end': null, 'clockIn': {'refuse': 'NOT_EMPLOYED'}}, join];
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 10, 31, 6), s, '2026-10-31')?.why, 'not_employed');
    });
    test('not_employed yesterday never blocks the first working day', () {
      final s = [{'date': '2026-11-01', 'kind': 'not_employed', 'hasShiftRule': false, 'clockIn': {'refuse': 'NOT_EMPLOYED'}}, join];
      expect(WfOvertimeRules.clockInRefusal(DateTime.utc(2026, 11, 2, 5), s, '2026-11-02'), isNull);
    });
    test('the server refusal code has words in every place it is shown', () {
      expect(WfOvertimeRules.refusedText('NOT_EMPLOYED'), WfOvertimeRules.notEmployedText);
      expect(WfOvertimeRules.isNotEmployedDay({'kind': 'workday'}), isFalse);
    });
  });

  test('SESSION_CLOSED is kept until home closes the session', () async {
    SharedPreferences.setMockInitialValues({});
    await WfOvertimeRules.noteServerClosed({'sessionId': 's1', 'at': '2026-10-12T12:15:00Z', 'reason': 'shift_end_server'});
    expect((await WfOvertimeRules.pendingServerClosed())?['sessionId'], 's1');
    await WfOvertimeRules.clearServerClosed();
    expect(await WfOvertimeRules.pendingServerClosed(), isNull);
  });

  test('overtime used comes off the day: 10 allowed, 5 used → 5 left', () async {
    final start = DateTime.now().subtract(const Duration(minutes: 5, seconds: 10));
    SharedPreferences.setMockInitialValues({
      WfShiftClock.kOtStart: start.toIso8601String(),
      WfShiftClock.kAt: start.add(const Duration(minutes: 10)).millisecondsSinceEpoch,
      WfOvertimeRules.kRemaining: 10,
    });
    await WfShiftClock.disarm();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(WfOvertimeRules.kRemaining), 5);
    expect(prefs.getString(WfShiftClock.kOtStart), isNull);
  });
}
