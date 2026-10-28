// Work-Force policy sync audit (28 Oct): clock-in buffer, per-day rules, maxPerDay null = once.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/short_break_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_clock_in_window.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

Map<String, dynamic> cfg({Map? dayRules, Map? top}) => {
  if (top != null) 'clockIn': top,
  'selfie': {'clockIn': true, 'clockOut': false},
  'shifts': [
    {'date': '2026-10-28', 'start': '2026-10-28T04:00:00Z', 'end': '2026-10-28T13:00:00Z', if (dayRules != null) 'dayRules': dayRules},
  ],
};

void main() {
  final rules = {'clockIn': {'minutesBeforeShift': 30, 'allowAfterShiftStartMinutes': 60}};
  final earlier = DateTime.utc(2026, 10, 27, 5);   // yesterday's clock-in

  test('too early: CLOCKIN_NOT_OPEN before start − minutesBeforeShift', () {
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 3, 29), cfg(dayRules: rules))?.code, WfClockInWindow.notOpen);
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 3, 30), cfg(dayRules: rules)), isNull);
  });

  test('too late: CLOCKIN_CLOSED only for the shift\'s first clock-in, and only when the history is known', () {
    final late = DateTime.utc(2026, 10, 28, 5, 1);
    expect(WfClockInWindow.check(late, cfg(dayRules: rules), lastClockIn: earlier)?.code, WfClockInWindow.closed);
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 5), cfg(dayRules: rules), lastClockIn: earlier), isNull);
    // clocked in this shift already (then out): again is allowed
    expect(WfClockInWindow.check(late, cfg(dayRules: rules), lastClockIn: DateTime.utc(2026, 10, 28, 4, 2)), isNull);
    // nothing known on this phone: the server decides
    expect(WfClockInWindow.check(late, cfg(dayRules: rules)), isNull);
  });

  test('the day\'s dayRules win; top-level only without them; none = no limit', () {
    final top = {'minutesBeforeShift': 10};
    final at = DateTime.utc(2026, 10, 28, 3, 40);
    expect(WfClockInWindow.check(at, cfg(dayRules: rules, top: top)), isNull);
    expect(WfClockInWindow.check(at, cfg(top: top))?.code, WfClockInWindow.notOpen);
    expect(WfClockInWindow.check(at, cfg()), isNull);
    expect(WfClockInWindow.check(at, cfg(dayRules: {'clockIn': {'minutesBeforeShift': null}})), isNull);
  });

  test('selfie rule: the day\'s dayRules.selfie, else the top-level block', () {
    final now = DateTime.utc(2026, 10, 28, 6);
    expect(WfConfig.selfieRuleAt(cfg(), now, clockIn: true), isTrue);
    final c = cfg(dayRules: {'selfie': {'clockIn': false, 'clockOut': true}});
    expect(WfConfig.selfieRuleAt(c, now, clockIn: true), isFalse);
    expect(WfConfig.selfieRuleAt(c, now, clockIn: false), isTrue);
    expect(WfConfig.selfieRuleAt(null, now, clockIn: true), isTrue);
  });

  test('short break maxPerDay: null = once; missing key (older server) = the day limit', () {
    final day = WfDayBreaks.select({'breaks': [
      {'id': 'a', 'name': 'Prayer', 'kind': 'short', 'durationMinutes': 10, 'maxPerDay': null},
      {'id': 'b', 'name': 'Tea', 'kind': 'short', 'durationMinutes': 10},
    ], 'maxBreaksPerDay': 3});
    expect(ShortBreakRepository.modelsOf(day.breaks, day.maxBreaksPerDay).map((m) => m.countLimit), [1, 3]);
  });

  test('Work-Force (28 Oct): with dayRules 0 is a real limit; only a null allowAfter means none', () {
    final zero = {'clockIn': {'minutesBeforeShift': 0, 'allowAfterShiftStartMinutes': 0}};
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 3, 59), cfg(dayRules: zero))?.code, WfClockInWindow.notOpen);
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 4), cfg(dayRules: zero), lastClockIn: earlier), isNull);   // at the start
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 4, 1), cfg(dayRules: zero), lastClockIn: earlier)?.code, WfClockInWindow.closed);
    // clocked in at the start, out, back again: allowed
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 6), cfg(dayRules: zero), lastClockIn: DateTime.utc(2026, 10, 28, 4)), isNull);
    final open = {'clockIn': {'minutesBeforeShift': 0, 'allowAfterShiftStartMinutes': null}};
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 12), cfg(dayRules: open), lastClockIn: earlier), isNull);
    expect(WfClockInWindow.text((code: WfClockInWindow.notOpen, minutes: 0, start: DateTime.utc(2026))), 'You can clock in when your shift starts.');
  });

  test('older server (top-level block only): 0 still means no limit, as before', () {
    final at = DateTime.utc(2026, 10, 28, 2);
    expect(WfClockInWindow.check(at, cfg(top: {'minutesBeforeShift': 0, 'allowAfterShiftStartMinutes': 0}), lastClockIn: earlier), isNull);
    expect(WfClockInWindow.check(DateTime.utc(2026, 10, 28, 8), cfg(top: {'minutesBeforeShift': 0, 'allowAfterShiftStartMinutes': 0}), lastClockIn: earlier), isNull);
  });

  test('Timekeeper photoExempt: no photo for any mark, whatever the person rows say', () {
    final ex = TkRules.fromJson({'photoAtIn': true, 'photoAtOut': true, 'photoExempt': true});
    expect(ex.photoFor('in'), isFalse);
    expect(WfTimekeeper.photoNeeded(ex, {'photo_required_in': true}, 'in'), isFalse);
    final normal = TkRules.fromJson({'photoAtIn': true});
    expect(normal.photoExempt, isFalse);
    expect(WfTimekeeper.photoNeeded(normal, {}, 'in'), isTrue);
    expect(WfTimekeeper.photoNeeded(normal, {'photo_required_in': false}, 'in'), isFalse);
  });

  test('Timekeeper: clock-in window refusals in plain words', () {
    expect(WfTimekeeper.errorWords('CLOCKIN_NOT_OPEN', null), startsWith('Too early'));
    expect(WfTimekeeper.notCountedWords('CLOCKIN_CLOSED'), startsWith('Too late'));
  });
}
