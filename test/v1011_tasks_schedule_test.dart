// v10.11 (test run 1): tasks, timesheet, chats and schedule — pure helpers.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_tasks.dart';
import 'package:GPS_Workforce_Monitor/Screens/schedule_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/navigation_screen.dart';

void main() {
  group('TK1 liveClockedMinutes', () {
    final day = DateTime(2026, 10, 10);
    test('server 0 while clocked in → time since clock-in', () {
      expect(liveClockedMinutes(serverMinutes: 0, day: day, clockIn: DateTime(2026, 10, 10, 11, 0), clockedIn: true, now: DateTime(2026, 10, 10, 12, 23)), 83);
    });
    test('server null and clocked in → open session', () {
      expect(liveClockedMinutes(serverMinutes: null, day: day, clockIn: DateTime(2026, 10, 10, 11, 47), clockedIn: true, now: DateTime(2026, 10, 10, 12, 25)), 38);
    });
    test('server larger wins (never doubled)', () {
      expect(liveClockedMinutes(serverMinutes: 200, day: day, clockIn: DateTime(2026, 10, 10, 11, 0), clockedIn: true, now: DateTime(2026, 10, 10, 12, 0)), 200);
    });
    test('not clocked in → server value / null', () {
      expect(liveClockedMinutes(serverMinutes: 146, day: DateTime(2026, 10, 6), clockIn: null, clockedIn: false, now: DateTime(2026, 10, 10)), 146);
      expect(liveClockedMinutes(serverMinutes: null, day: day, clockIn: null, clockedIn: false, now: DateTime(2026, 10, 10, 12)), isNull);
    });
    test('overnight clock-in is clipped to the day', () {
      expect(liveClockedMinutes(serverMinutes: 0, day: day, clockIn: DateTime(2026, 10, 9, 22, 0), clockedIn: true, now: DateTime(2026, 10, 10, 1, 30)), 90);
    });
    test('another day than the open session → server only', () {
      expect(liveClockedMinutes(serverMinutes: 30, day: DateTime(2026, 10, 8), clockIn: DateTime(2026, 10, 10, 9), clockedIn: true, now: DateTime(2026, 10, 10, 12)), 30);
    });
  });

  group('TK5 addWorkError', () {
    test('empty description', () => expect(addWorkError(kind: 'meeting', minutes: 30, note: '  '), 'Write what you did.'));
    test('no time', () => expect(addWorkError(kind: 'meeting', minutes: 0, note: 'x'), 'Choose how long you worked.'));
    test('task without task', () => expect(addWorkError(kind: 'task', minutes: 30, note: ''), 'Choose the task.'));
    test('ok', () {
      expect(addWorkError(kind: 'task', taskId: 't1', minutes: 30, note: ''), isNull);
      expect(addWorkError(kind: 'meeting', minutes: 30, note: 'Standup'), isNull);
    });
  });

  group('TK3 dedupeSystemMessages', () {
    test('back-to-back identical system lines are shown once', () {
      final m = [
        {'kind': 'system', 'body': 'The task is overdue (was due 01 Oct 17:00)'},
        {'kind': 'system', 'body': 'The task is overdue (was due 01 Oct 17:00)'},
        {'kind': 'text', 'body': 'hi'},
        {'kind': 'system', 'body': 'The task is overdue (was due 01 Oct 17:00)'},
      ];
      expect(dedupeSystemMessages(m).length, 3);
    });
    test('identical user messages are kept', () {
      final m = [
        {'kind': 'text', 'body': 'ok'},
        {'kind': 'text', 'body': 'ok'},
      ];
      expect(dedupeSystemMessages(m).length, 2);
    });
  });

  group('TK7 chat days', () {
    final now = DateTime(2026, 10, 10, 12);
    test('labels', () {
      expect(chatDayLabel(DateTime(2026, 10, 10, 1), now), 'Today');
      expect(chatDayLabel(DateTime(2026, 10, 9, 23), now), 'Yesterday');
      expect(chatDayLabel(DateTime(2026, 10, 1, 11, 58), now), 'Thu 01 Oct');
      expect(chatDayLabel(DateTime(2025, 12, 31), now), '31 Dec 2025');
    });
    test('startsNewDay', () {
      expect(startsNewDay(null, DateTime(2026, 10, 1)), isTrue);
      expect(startsNewDay(DateTime(2026, 10, 1, 9), DateTime(2026, 10, 1, 18)), isFalse);
      expect(startsNewDay(DateTime(2026, 10, 1, 23), DateTime(2026, 10, 2, 0, 5)), isTrue);
    });
  });

  group('TK11/TK12 humanizeDatesIn', () {
    final now = DateTime(2026, 10, 10);
    test('date-time', () => expect(humanizeDatesIn('due 2026-10-10 16:21', now: now), 'due 10 Oct 2026, 04:21 PM'));
    test('T separator', () => expect(humanizeDatesIn('due 2026-10-10T09:05', now: now), 'due 10 Oct 2026, 09:05 AM'));
    test('date only', () => expect(humanizeDatesIn('from 2026-10-01', now: now), 'from 01 Oct 2026'));
    test('other year keeps the year', () => expect(humanizeDatesIn('2025-01-02 08:00', now: now), '02 Jan 2025, 08:00 AM'));
    test('text without dates unchanged', () => expect(humanizeDatesIn('TSK-00013 started', now: now), 'TSK-00013 started'));
  });

  group('TK4 performance wording', () {
    test('tidyPlurals', () {
      expect(tidyPlurals('3 task(s) are overdue'), '3 tasks are overdue');
      expect(tidyPlurals('1 task(s) is overdue'), '1 task is overdue');
      expect(tidyPlurals('2 person(s) have 3 or more overdue'), '2 people have 3 or more overdue');
      expect(tidyPlurals('1 person(s) has'), '1 person has');
      expect(tidyPlurals('your task(s)'), 'your tasks');
    });
    test('showFinding', () {
      final team = {'title': '0 person(s) have 3 or more overdue'};
      final mine = {'title': '3 task(s) are overdue right now'};
      expect(showFinding(team, isLead: false), isFalse);
      expect(showFinding(team, isLead: true), isFalse);
      expect(showFinding({'title': '2 person(s) have 3 or more overdue'}, isLead: true), isTrue);
      expect(showFinding(mine, isLead: false), isTrue);
    });
    test('periodRangeText', () {
      expect(periodRangeText('2026-10-01', '2026-10-10'), '01 – 10 Oct 2026');
      expect(periodRangeText('2026-09-28', '2026-10-04'), '28 Sep – 04 Oct 2026');
      expect(periodRangeText('2025-12-29', '2026-01-04'), '29 Dec 2025 – 04 Jan 2026');
    });
    test('activity labels', () {
      expect(activityFieldLabel('due_at'), 'Due');
      expect(activityFieldLabel('assignees'), 'People');
      expect(activityFieldLabel('some_field'), 'Some field');
      expect(activityActionLabel('auto_time'), 'time recorded automatically');
      expect(activityActionLabel('status_change'), 'status change');
    });
  });

  group('SC1 monthGrid', () {
    test('October 2026 has every day 1–31 (5 rows, Monday first)', () {
      final g = monthGrid(DateTime(2026, 10, 10));
      final days = g.expand((r) => r).whereType<DateTime>().map((d) => d.day).toList();
      expect(days, List.generate(31, (i) => i + 1));
      expect(g.length, 5);
      expect(g.first.indexWhere((d) => d != null), 3);   // 1 Oct 2026 is a Thursday
      expect(g.every((r) => r.length == 7), isTrue);
    });
    test('November 2026 includes 29 and 30', () {
      final days = monthGrid(DateTime(2026, 11)).expand((r) => r).whereType<DateTime>().map((d) => d.day).toList();
      expect(days.last, 30);
      expect(days.length, 30);
    });
    test('six-row month (Aug 2026 starts on a Saturday)', () {
      expect(monthGrid(DateTime(2026, 8)).length, 6);
    });
  });

  group('SC6 week', () {
    test('weekDaysOf is Mon–Sun', () {
      final w = weekDaysOf(DateTime(2026, 10, 10));
      expect(w.first, DateTime(2026, 10, 5));
      expect(w.last, DateTime(2026, 10, 11));
      expect(w.length, 7);
    });
    test('across a month end', () {
      final w = weekDaysOf(DateTime(2026, 11, 1));
      expect(w.first, DateTime(2026, 10, 26));
      expect(w.last, DateTime(2026, 11, 1));
    });
  });

  group('SC7/SC8/SC11', () {
    test('scheduleDayText', () {
      expect(scheduleDayText('2026-10-09', now: DateTime(2026, 10, 10)), 'Fri 09 Oct');
      expect(scheduleDayText('2026-10-09T00:00:00Z', now: DateTime(2026, 10, 10)), 'Fri 09 Oct');
      expect(scheduleDayText('2025-10-09', now: DateTime(2026, 10, 10)), 'Thu 09 Oct 2025');
      expect(scheduleDayText(null), '—');
      expect(scheduleDayText(''), '—');
    });
    test('distanceText', () {
      expect(distanceText(850), '850 m');
      expect(distanceText(1530), '1.5 km');
      expect(distanceText(109325), '109 km');
    });
    test('visitStatusForDisplay', () {
      final now = DateTime(2026, 10, 10, 12);
      expect(visitStatusForDisplay('Pending', DateTime(2026, 10, 9), now), 'Missed');
      expect(visitStatusForDisplay('Pending', DateTime(2026, 10, 10), now), 'Pending');
      expect(visitStatusForDisplay('Completed', DateTime(2026, 10, 9), now), 'Completed');
      expect(visitStatusForDisplay('Pending', null, now), 'Pending');
    });
  });

  group('SC3/SC10 navigation', () {
    test('a double tap is one tap', () {
      final t0 = DateTime(2026, 10, 10, 12, 12, 39);
      expect(acceptNavTap(null, t0), isTrue);
      expect(acceptNavTap(t0, t0.add(const Duration(milliseconds: 250))), isFalse);
      expect(acceptNavTap(t0, t0.add(const Duration(seconds: 2))), isTrue);
    });
    test('stop line never repeats the label', () {
      expect(stopLineText(name: '', address: '46GP+Q4 Ahmedpur East', lat: 1, lng: 2), '46GP+Q4 Ahmedpur East');
      expect(stopLineText(name: 'KFC', address: 'x', lat: 1, lng: 2), 'KFC');
      expect(stopLineText(name: '', address: '', lat: 31.5204, lng: 74.3587), '31.5204, 74.3587');
    });
  });
}
