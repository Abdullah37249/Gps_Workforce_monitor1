// Build 97 — D-186 full release (server 1.36.0, MOBILE_API §38). Shapes from the Dev Server's
// captured replies (23 Nov): shift 9:00 AM–5:00 PM PKT (04:00Z–12:00Z), waiting 30, minimum 15,
// daily 120, weekly 600, no approval.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_end.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';

Map<String, dynamic> afterShift({bool allowed = true, String? code, bool clockedIn = false, int? remaining = 120}) => {
      'allowed': allowed, 'code': code,
      'message': code == null ? null : 'Clock-in after shift end is not allowed for you. Please contact your admin.',
      'whenAbsent': false, 'whenWorkedPart': false, 'clockedInDuringShift': clockedIn, 'waitingMinutes': 30,
      'overtimeStartsAt': '2026-11-23T12:30:00.000Z', 'windowEndsAt': '2026-11-24T03:30:00.000Z',
      'remainingMinutes': remaining,
    };

Map<String, dynamic> today({Map<String, dynamic>? as, bool overtime = true}) => {
      'date': '2026-11-23', 'kind': 'workday', 'start': '2026-11-23T04:00:00.000Z', 'end': '2026-11-23T12:00:00.000Z',
      'spansMidnight': false,
      'overtime': overtime ? {'waitingMinutes': 30, 'minimumMinutes': 15, 'maxMinutesPerDay': 120, 'needsApproval': false} : null,
      'overtimeEndAt': '2026-11-23T14:00:00.000Z', 'overtimeEndBy': 'max', 'nextClockInOpensAt': '2026-11-24T03:30:00.000Z',
      'dayCapFromFirstClockIn': false, 'overtimeAllowed': true, 'clockIn': {'afterShiftEnd': 'overtime'}, 'hasShiftRule': true,
      'dayRules': {'clockIn': {'minutesBeforeShift': 30, 'allowAfterShiftStartMinutes': null}},
      'afterShift': as ?? afterShift(),
    };

Map<String, dynamic> weeklyOff({String? endAt}) => {
      'date': '2026-11-23', 'kind': 'weekly_off', 'start': null, 'end': null, 'hasShiftRule': true,
      'overtime': {'waitingMinutes': 0, 'minimumMinutes': 15, 'maxMinutesPerDay': 240, 'needsApproval': true},
      'overtimeEndAt': endAt, 'nextClockInOpensAt': '2026-11-24T03:30:00.000Z', 'dayCapFromFirstClockIn': true,
      'clockIn': {'afterShiftEnd': 'overtime'}, 'afterShift': null,
    };

DateTime z(String s) => DateTime.parse(s);

void main() {
  group('1.36 or 1.35', () {
    test('generatedAt decides', () {
      expect(WfOvertimeEnd.v136({'generatedAt': '2026-11-22T21:05:53.420Z'}), isTrue);
      expect(WfOvertimeEnd.v136({'configVersion': 'x'}), isFalse);
      expect(WfOvertimeEnd.v136(null), isFalse);
    });
  });

  group('session end (overtime.autoClockOutAt computed on the phone)', () {
    test('the entry: after the shift; none inside it; the day off', () {
      expect(WfOvertimeEnd.entryFor(z('2026-11-23T12:10:00Z'), [today()], '2026-11-23')?['date'], '2026-11-23');
      expect(WfOvertimeEnd.entryFor(z('2026-11-23T08:00:00Z'), [today()], '2026-11-23'), isNull);
      expect(WfOvertimeEnd.entryFor(z('2026-11-23T08:00:00Z'), [weeklyOff()], '2026-11-23')?['kind'], 'weekly_off');
      // past the next shift's window → not this shift's overtime
      expect(WfOvertimeEnd.entryFor(z('2026-11-24T03:40:00Z'), [today()], '2026-11-24'), isNull);
    });
    test('waiting-time clock-in 5:10 PM: counts from 5:30 PM, ends at the date end 7:00 PM', () {
      final ci = z('2026-11-23T12:10:00Z');
      expect(WfOvertimeEnd.countsFrom(ci, today()), z('2026-11-23T12:30:00Z'));
      expect(WfOvertimeEnd.sessionEnd(clockIn: ci, entry: today(), minutesLeft: 120), z('2026-11-23T14:00:00Z'));
    });
    test('after the waiting time 5:40 PM with 60 min left → 6:40 PM (1.35 would give 7:40 PM)', () {
      expect(WfOvertimeEnd.sessionEnd(clockIn: z('2026-11-23T12:40:00Z'), entry: today(), minutesLeft: 60),
          z('2026-11-23T13:40:00Z'));
    });
    test('no minutes known → the date end; no overtime that day → none', () {
      expect(WfOvertimeEnd.sessionEnd(clockIn: z('2026-11-23T12:40:00Z'), entry: today()), z('2026-11-23T14:00:00Z'));
      expect(WfOvertimeEnd.sessionEnd(clockIn: z('2026-11-23T12:40:00Z'), entry: today(overtime: false)), isNull);
    });
    test('day off counted from the first clock-in: + 23 h 59 m, 1 min before the next window, minutes', () {
      final e = weeklyOff();
      expect(WfOvertimeEnd.sessionEnd(clockIn: z('2026-11-23T05:00:00Z'), entry: e, minutesLeft: 240),
          z('2026-11-23T09:00:00Z'));
      expect(WfOvertimeEnd.sessionEnd(clockIn: z('2026-11-23T05:00:00Z'), entry: e),
          z('2026-11-24T03:29:00Z'));
      expect(WfOvertimeEnd.sessionEnd(clockIn: z('2026-11-23T05:00:00Z'), entry: {...e, 'nextClockInOpensAt': null},
          firstClockIn: z('2026-11-23T02:00:00Z')), z('2026-11-24T01:59:00Z'));
    });
    test('minutes left = smallest of day / week / month', () {
      expect(WfOvertimeEnd.leftOf({'remainingTodayMinutes': 120, 'remainingWeekMinutes': 45, 'remainingMonthMinutes': null}), 45);
      expect(WfOvertimeEnd.leftOf({'remainingTodayMinutes': 120}), 120);
      expect(WfOvertimeEnd.leftOf({}), isNull);
    });
    test('the deadline uses the overtime end instead of clock-in + minutes', () {
      final d = WfShiftClock.deadline(clockIn: z('2026-11-23T12:10:00Z'), shifts: [today()],
          autoClockOut: {'atShiftEnd': true, 'atOvertimeEnd': true, 'maxOpenHours': 16},
          overtimeMinutes: 120, overtimeEndAt: z('2026-11-23T14:00:00Z'));
      expect(d!.at.toUtc(), z('2026-11-23T14:00:00Z'));
      expect(d.reason, WfOvertimeRules.overtimeReason);
      // 1.35 (no overtime end): clock-in + minutes as before
      final old = WfShiftClock.deadline(clockIn: z('2026-11-23T12:40:00Z'), shifts: [today()],
          autoClockOut: {'atShiftEnd': true, 'maxOpenHours': 16}, overtimeMinutes: 120);
      expect(old!.at.toUtc(), z('2026-11-23T14:40:00Z'));
    });
    test('a shift session still ends at the shift end', () {
      final d = WfShiftClock.deadline(clockIn: z('2026-11-23T04:05:00Z'), shifts: [today()],
          autoClockOut: {'atShiftEnd': true, 'atOvertimeEnd': true, 'maxOpenHours': 16}, overtimeEndAt: z('2026-11-23T14:00:00Z'));
      expect(d!.at.toUtc(), z('2026-11-23T12:00:00Z'));
      expect(d.reason, WfShiftClock.shiftEndReason);
    });
    test('below the minimum', () {
      expect(WfShiftClock.belowMinimum(z('2026-11-23T12:30:00Z'), z('2026-11-23T12:44:00Z'), 15), isTrue);
      expect(WfShiftClock.belowMinimum(z('2026-11-23T12:30:00Z'), z('2026-11-23T12:45:00Z'), 15), isFalse);
      expect(WfShiftClock.belowMinimum(z('2026-11-23T12:30:00Z'), z('2026-11-23T12:31:00Z'), null), isFalse);
    });
  });

  group('offline clock-in after the shift end (§38 order)', () {
    final worked = afterShift(allowed: true, clockedIn: true);
    test('1.36: the waiting time is accepted', () {
      final r = WfOvertimeRules.afterShiftRefusal(worked, z('2026-11-23T12:10:00Z'), entry: today(as: worked), v136: true);
      expect(r!.allowed, isTrue);
    });
    test('1.35: the waiting time is refused with the start time', () {
      final r = WfOvertimeRules.afterShiftRefusal(worked, z('2026-11-23T12:10:00Z'), entry: today(as: worked));
      expect(r!.allowed, isFalse);
      expect(r.refusal!.message, startsWith('Your overtime starts at ${WfOvertimeEnd.clock(z('2026-11-23T12:30:00Z'))}.'));
      expect(WfOvertimeRules.afterShiftRefusal(worked, z('2026-11-23T12:35:00Z'), entry: today(as: worked))!.allowed, isTrue);
    });
    test('1.36: at or after the date\'s overtime end → OVERTIME_LIMIT_USED (the words: the time ended)', () {
      final r = WfOvertimeRules.afterShiftRefusal(worked, z('2026-11-23T14:00:00Z'), entry: today(as: worked), v136: true);
      expect(r!.allowed, isFalse);
      // A16 23 Nov: minutes were left — "ended at …", not "used your overtime limit"
      expect(r.refusal!.message, WfOvertimeEnd.endedText(today(as: worked), z('2026-11-23T14:00:00Z'), 'en'));
      expect(r.refusal!.message, startsWith('Overtime for this shift ended at'));
      // 1.35 has no date end: still allowed
      expect(WfOvertimeRules.afterShiftRefusal(worked, z('2026-11-23T14:30:00Z'), entry: today(as: worked))!.allowed, isTrue);
    });
    test('no minutes left → OVERTIME_LIMIT_USED (both)', () {
      final none = afterShift(clockedIn: true, remaining: 0);
      expect(WfOvertimeRules.afterShiftRefusal(none, z('2026-11-23T12:40:00Z'), entry: today(as: none))!.allowed, isFalse);
      expect(WfOvertimeRules.afterShiftRefusal(none, z('2026-11-23T12:40:00Z'), entry: today(as: none), v136: true)!.allowed, isFalse);
    });
    test('scenario 1: the phone clocked in during the shift → the after-shift policy is skipped', () {
      final s2 = afterShift(allowed: false, code: 'AFTER_SHIFT_NOT_ALLOWED');
      final e = today(as: s2);
      final n = z('2026-11-23T12:40:00Z');
      expect(WfOvertimeRules.afterShiftRefusal(s2, n, entry: e, v136: true)!.allowed, isFalse);
      expect(WfOvertimeRules.afterShiftRefusal(s2, n, entry: e, v136: true, ownClockIns: [z('2026-11-23T03:40:00Z')])!.allowed,
          isTrue, reason: '20 min early, inside minutesBeforeShift 30');
      expect(WfOvertimeRules.afterShiftRefusal(s2, n, entry: e, v136: true, ownClockIns: [z('2026-11-23T03:20:00Z')])!.allowed,
          isFalse, reason: '40 min early does not count');
      // the other checks still apply after scenario 1
      expect(WfOvertimeRules.afterShiftRefusal(s2, z('2026-11-23T14:05:00Z'), entry: e, v136: true,
          ownClockIns: [z('2026-11-23T04:02:00Z')])!.allowed, isFalse);
    });
    test('scenario 1 never lifts "overtime not allowed"', () {
      final no = {...afterShift(allowed: false), 'code': 'OVERTIME_NOT_ALLOWED', 'message': 'Overtime is not allowed for you. Please contact your admin.'};
      final r = WfOvertimeRules.afterShiftRefusal(no, z('2026-11-23T12:40:00Z'), entry: today(as: no),
          ownClockIns: [z('2026-11-23T04:02:00Z')], v136: true);
      expect(r!.refusal!.message, 'Overtime is not allowed for you. Please contact your admin.');
    });
    test('clockInRefusal end to end; weekly off past its end (1.36)', () {
      final worked = afterShift(clockedIn: true);
      expect(WfOvertimeRules.clockInRefusal(z('2026-11-23T12:10:00Z'), [today(as: worked)], '2026-11-23', v136: true), isNull);
      expect(WfOvertimeRules.clockInRefusal(z('2026-11-23T12:10:00Z'), [today(as: worked)], '2026-11-23'), isNotNull);
      expect(WfOvertimeRules.clockInRefusal(z('2026-11-23T14:10:00Z'), [today(as: worked)], '2026-11-23', v136: true)!.message,
          WfOvertimeEnd.endedText(today(as: worked), z('2026-11-23T14:10:00Z'), 'en'));
      final off = weeklyOff(endAt: '2026-11-23T10:00:00.000Z');
      expect(WfOvertimeRules.clockInRefusal(z('2026-11-23T09:00:00Z'), [off], '2026-11-23', v136: true), isNull);
      expect(WfOvertimeRules.clockInRefusal(z('2026-11-23T10:00:00Z'), [off], '2026-11-23', v136: true), isNotNull);
      expect(WfOvertimeRules.clockInRefusal(z('2026-11-23T10:00:00Z'), [off], '2026-11-23'), isNull, reason: '1.35: no date end');
    });
    test('the tile no longer says Not allowed after a clock-in during the shift', () {
      final s2 = afterShift(allowed: false, code: 'AFTER_SHIFT_NOT_ALLOWED');
      final cfg = {'overtime': {'enabled': true}, 'shifts': [today(as: s2)]};
      expect(WfOvertimeRules.overtimeTileText(cfg, '2026-11-23'), 'Not allowed');
      expect(WfOvertimeRules.overtimeTileText(cfg, '2026-11-23', ownClockIns: [z('2026-11-23T04:02:00Z')]), 'Allowed');
    });
    test('1.36 tile: minutes left = smallest of day / week / month', () {
      final cfg = {'generatedAt': 'x', 'overtime': {'enabled': true}, 'shifts': [today(as: afterShift(clockedIn: true))],
          'overtimeNow': {'remainingTodayMinutes': 120, 'remainingWeekMinutes': 30}};
      expect(WfOvertimeRules.overtimeTileText(cfg, '2026-11-23'), 'Allowed · 30 min left');
      expect(WfOvertimeRules.overtimeTileText({...cfg}..remove('generatedAt'), '2026-11-23'), 'Allowed · 120 min left');
    });
    test('own clock-ins kept: 3 days, newest 20', () {
      final now = z('2026-11-23T12:00:00Z');
      final list = [for (var i = 0; i < 25; i++) now.subtract(Duration(hours: i)).toIso8601String(), '2026-11-19T00:00:00.000Z'];
      final keep = WfOvertimeRules.keepOwn(list, now);
      expect(keep.length, 20);
      expect(keep.contains('2026-11-19T00:00:00.000Z'), isFalse);
      expect(keep.last, now.toIso8601String());
    });
  });

  group('wording (§38 table)', () {
    test('captured waiting reply → session + counts from + minimum', () {
      final as = {'overtime': true, 'case': 'worked_part', 'pendingApproval': false, 'overtimeEndsAt': '2026-11-21T14:00:00.000Z',
          'overtimeStartsAt': '2026-11-21T12:30:00.000Z', 'waiting': true, 'minimumMinutes': 15, 'noteCode': 'overtime_waiting',
          'note': 'Overtime session. Overtime counts from 5:30 PM.'};
      final t = WfOvertimeEnd.clock(z('2026-11-21T12:30:00Z'));
      expect(WfOvertimeEnd.replyNote(as, 'en'), 'Overtime session. Overtime counts from $t. Overtime below 15 minutes is not counted.');
      expect(WfOvertimeEnd.replyNote(as, 'ur'), 'اوور ٹائم سیشن۔ اوور ٹائم $t سے شمار ہوگا۔ 15 منٹ سے کم اوور ٹائم شمار نہیں ہوتا۔');
      expect(WfOvertimeEnd.replyNote(as, 'ar'), 'جلسة عمل إضافي. يُحتسب العمل الإضافي من $t. لا يُحتسب العمل الإضافي الأقل من 15 دقيقة.');
    });
    test('after the waiting time; with approval', () {
      expect(WfOvertimeEnd.replyNote({'overtime': true, 'noteCode': 'overtime_session', 'minimumMinutes': 15, 'note': 'Overtime session.'}, 'en'),
          'Overtime session. Overtime below 15 minutes is not counted.');
      expect(WfOvertimeEnd.replyNote({'overtime': true, 'noteCode': 'overtime_session_approval', 'pendingApproval': true}, 'en'),
          'Overtime session — paid only after approval.');
    });
    test('1.35 replies (no noteCode) map by the English note; others as sent', () {
      expect(WfOvertimeEnd.replyNote({'overtime': true, 'note': 'Overtime session.'}, 'ar'), 'جلسة عمل إضافي.');
      expect(WfOvertimeEnd.replyNote({'overtime': true, 'note': 'Overtime session — paid only after approval.'}, 'en'),
          'Overtime session — paid only after approval.');
      expect(WfOvertimeEnd.replyNote({'overtime': true}, 'en'), 'Overtime session — paid only after approval.');
      expect(WfOvertimeEnd.replyNote({'overtime': true, 'note': 'Something new.'}, 'ur'), 'Something new.');
      expect(WfOvertimeEnd.replyNote({'overtime': false}, 'en'), isNull);
      expect(WfOvertimeRules.afterShiftNoteOf({'afterShift': {'overtime': true, 'note': 'Overtime session.'}}), 'Overtime session.');
    });
    test('offline note from the day\'s rules', () {
      final t = WfOvertimeEnd.clock(z('2026-11-23T12:30:00Z'));
      expect(WfOvertimeEnd.localNote(z('2026-11-23T12:10:00Z'), today(), 'en'),
          'Overtime session. Overtime counts from $t. Overtime below 15 minutes is not counted.');
      expect(WfOvertimeEnd.localNote(z('2026-11-23T12:40:00Z'), today(), 'en'), 'Overtime session. Overtime below 15 minutes is not counted.');
      expect(WfOvertimeEnd.localNote(z('2026-11-23T12:40:00Z'), today(overtime: false), 'en'), isNull);
    });
    test('limit used and waiting for approval in three languages', () {
      expect(WfOvertimeEnd.limitUsedText('en'), 'You have used your overtime limit for this shift. Please contact your admin.');
      expect(WfOvertimeEnd.limitUsedText('ur'), startsWith('آپ اس شفٹ'));
      expect(WfOvertimeEnd.waitingForApproval('ar'), 'بانتظار الموافقة');
      expect(WfOvertimeEnd.lang(), 'en');
    });
  });
}
