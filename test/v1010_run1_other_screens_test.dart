// v10.10 — test run 1, area "other screens" (CRM, Profile / attendance report, notifications,
// settings, company, shared widgets): the pure rules behind the fixes.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/side_drawer_screens/attendance_report_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_crm.dart';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:GPS_Workforce_Monitor/ui/display_text.dart';
import 'package:GPS_Workforce_Monitor/ui/keep_running_guide.dart';
import 'package:GPS_Workforce_Monitor/ui/unsaved_guard.dart';

void main() {
  group('Profile dates and words (P3, P7)', () {
    test('a calendar date reads "10 May 2007"; the 1900 placeholder is hidden', () {
      expect(AppDateFmt.calendarDate('2007-05-10'), '10 May 2007');
      expect(AppDateFmt.calendarDate('1900-01-05'), '');
      expect(AppDateFmt.calendarDate(null), '');
      expect(AppDateFmt.calendarDate('not a date'), '');
    });
    test('a date-only value is not moved a day by the time zone', () {
      expect(AppDateFmt.calendarDate('2026-10-05'), '05 Oct 2026');
    });
    test('month "2026-10" reads "Oct 2026" (CR12)', () {
      expect(AppDateFmt.monthYear('2026-10'), 'Oct 2026');
      expect(AppDateFmt.monthYear('2026-10-01'), 'Oct 2026');
      expect(AppDateFmt.monthYear(''), '');
    });
    test('server words become plain words', () {
      expect(PlainLabel.of('male'), 'Male');
      expect(PlainLabel.of('permanent'), 'Permanent');
      expect(PlainLabel.of('app'), 'App');
      expect(PlainLabel.of('full_time'), 'Full time');
      expect(PlainLabel.of('ON_HOLD'), 'On hold');
      expect(PlainLabel.of('Team A'), 'Team A');
      expect(PlainLabel.of(null), '');
    });
  });

  group('Notification text (N2)', () {
    test('ISO dates and 24-hour times read like the rest of the app', () {
      expect(InboxText.tidy('Your request 2026-10-26 was approved'), 'Your request 26 Oct 2026 was approved');
      expect(InboxText.tidy('Due 10 Oct 16:21'), 'Due 10 Oct 04:21 PM');
      expect(InboxText.tidy('Starts 09:05'), 'Starts 09:05 AM');
      expect(InboxText.tidy('At 00:30'), 'At 12:30 AM');
    });
    test('text already in 12-hour form is kept', () {
      expect(InboxText.tidy('Due 10 Oct 04:21 PM'), 'Due 10 Oct 04:21 PM');
      expect(InboxText.tidy('Meeting 10:00 AM'), 'Meeting 10:00 AM');
    });
    test('codes and plain numbers are not touched', () {
      expect(InboxText.tidy('TSK-00015 is due'), 'TSK-00015 is due');
      expect(InboxText.tidy(''), '');
    });
  });

  group('Unsaved form (G3)', () {
    test('changed only when a field really changed', () {
      expect(UnsavedGuard.changed({'n': ''}, {'n': '  '}), isFalse);
      expect(UnsavedGuard.changed({'n': 'Ali'}, {'n': 'Ali '}), isFalse);
      expect(UnsavedGuard.changed({'n': ''}, {'n': 'A'}), isTrue);
      expect(UnsavedGuard.changed({'n': ''}, {'n': '', 'e': 'x@y.com'}), isTrue);
      expect(UnsavedGuard.changed({'s': null}, {'s': ''}), isFalse);
    });

    testWidgets('Back on a dirty form asks; Keep editing stays, Discard leaves', (t) async {
      var dirty = true;
      await t.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(
          onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => UnsavedGuard(
            isDirty: () => dirty,
            child: const Scaffold(body: Text('FORM')),
          ))),
          child: const Text('open'),
        )))),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('FORM'), findsOneWidget);

      final nav = t.state<NavigatorState>(find.byType(Navigator));
      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Discard what you typed?'), findsOneWidget);
      await t.tap(find.text('Keep editing'));
      await t.pumpAndSettle();
      expect(find.text('FORM'), findsOneWidget);

      await nav.maybePop();
      await t.pumpAndSettle();
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      expect(find.text('FORM'), findsNothing);
      expect(find.text('open'), findsOneWidget);

      // a clean form leaves without asking
      dirty = false;
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Discard what you typed?'), findsNothing);
      expect(find.text('FORM'), findsNothing);
    });
  });

  group('CRM rules', () {
    final now = DateTime(2026, 10, 10, 12);
    test('CR3: "bad@" is not an e-mail', () {
      expect(WfCrm.isEmail('bad@'), isFalse);
      expect(WfCrm.isEmail('bad@x'), isFalse);
      expect(WfCrm.isEmail('a b@x.com'), isFalse);
      expect(WfCrm.isEmail(null), isFalse);
      expect(WfCrm.isEmail(' ali@shop.com.pk '), isTrue);
    });
    test('CR2: a planned activity in the past shows as overdue', () {
      expect(WfCrm.effectiveState({'status': 'planned', 'planned_at': '2026-10-06T10:00:00+05:00'}, now), 'overdue');
      expect(WfCrm.effectiveState({'status': 'planned', 'planned_at': '2026-10-11T10:00:00+05:00'}, now), 'planned');
      expect(WfCrm.effectiveState({'state': 'done', 'planned_at': '2026-10-06T10:00:00+05:00'}, now), 'done');
      expect(WfCrm.effectiveState({'state': 'overdue'}, now), 'overdue');
      expect(WfCrm.effectiveState({'status': 'planned'}, now), 'planned');
      expect(WfCrm.isPast('2026-10-01T09:00:00+05:00', now), isTrue);
      expect(WfCrm.isPast(null, now), isFalse);
    });
    test('CR7: an outcome is a result chip or a few words', () {
      expect(WfCrm.hasOutcome('', null), isFalse);
      expect(WfCrm.hasOutcome(' ', ''), isFalse);
      expect(WfCrm.hasOutcome('ok', null), isTrue);
      expect(WfCrm.hasOutcome(null, 'Interested'), isTrue);
    });
    test('CR6: a fix taken when the form opened is taken again at Check in', () {
      expect(WfCrm.fixTooOld(now.subtract(const Duration(seconds: 30)), now), isFalse);
      expect(WfCrm.fixTooOld(now.subtract(const Duration(minutes: 1)), now), isTrue);
    });
  });

  group('Attendance report (P1, P2, P4)', () {
    test('P1: 12:48 → 14:34 with 46 min worked says 1h was not counted', () {
      expect(AttendanceReportRules.spanMinutes('12:48', '14:34'), 106);
      expect(AttendanceReportRules.uncountedNote('12:48', '14:34', 46), '1h not counted (breaks / shift rules)');
      expect(AttendanceReportRules.uncountedNote('12:48:00', '14:34:10', 46, breakMinutes: 60), '1h break not counted');
      expect(AttendanceReportRules.uncountedNote('12:48', '14:34', 106), isNull);
      expect(AttendanceReportRules.uncountedNote('12:48', null, 46), isNull);
    });
    test('P1: a night shift spans midnight', () {
      expect(AttendanceReportRules.spanMinutes('22:00', '06:00'), 480);
      expect(AttendanceReportRules.minuteOfDay('1:05 PM'), 13 * 60 + 5);
      expect(AttendanceReportRules.minuteOfDay('12:10 AM'), 10);
      expect(AttendanceReportRules.minuteOfDay('25:00'), isNull);
    });
    test('P2: the picker day is always inside first…last', () {
      final first = DateTime(2000), last = DateTime(2026, 10, 5);
      expect(AttendanceReportRules.clampDay(DateTime(2026, 10, 10, 9), first, last), DateTime(2026, 10, 5));
      expect(AttendanceReportRules.clampDay(DateTime(1999, 1, 1), first, last), DateTime(2000));
      expect(AttendanceReportRules.clampDay(DateTime(2026, 10, 3, 18), first, last), DateTime(2026, 10, 3));
    });
    test('P4: today is not "Absent" while the day runs; no "?" out-time', () {
      expect(AttendanceReportRules.dayStatus('Absent', isToday: true, hasIn: false, hasOut: false), 'Today · not clocked in yet');
      expect(AttendanceReportRules.dayStatus('Missing clock-out', isToday: true, hasIn: true, hasOut: false), 'In progress');
      expect(AttendanceReportRules.dayStatus('Absent', isToday: false, hasIn: false, hasOut: false), 'Absent');
      expect(AttendanceReportRules.missingOut(isToday: true), 'now');
      expect(AttendanceReportRules.missingOut(isToday: false), 'no clock-out');
      expect(AttendanceReportRules.duration(106), '1h 46m');
    });
  });

  group('Keep the app running (G8)', () {
    test('Tecno / Infinix open Phone Master auto-start; Samsung has none', () {
      expect(KeepRunningGuide.autoStartScreen('TECNO', 'TECNO')?.$1, 'com.transsion.phonemaster');
      expect(KeepRunningGuide.autoStartScreen('INFINIX MOBILITY LIMITED', 'Infinix')?.$1, 'com.transsion.phonemaster');
      expect(KeepRunningGuide.autoStartScreen('samsung', 'samsung'), isNull);
    });
  });
}
