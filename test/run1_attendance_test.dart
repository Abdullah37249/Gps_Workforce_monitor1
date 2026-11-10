// Run 1 (10 Oct 2026) — attendance & breaks fixes: the pure rules behind them.
import 'package:flutter_test/flutter_test.dart';

import 'package:GPS_Workforce_Monitor/main.dart' show bootSignedIn;
import 'package:GPS_Workforce_Monitor/Screens/location_session_screen.dart' show workSiteCountLabel;
import 'package:GPS_Workforce_Monitor/Screens/pre_clockin_check_dialog.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/timer_card.dart'
    show cardDurationLabel, todaySessionSummary, kClockOutReasonNoPhoto;
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart' show WfApi;
import 'package:GPS_Workforce_Monitor/ViewModels/short_break_viewmodel.dart'
    show shortBreakClock, shortBreakEndedElsewhere;

void main() {
  group('A2/A7 work-site counter', () {
    test('no raw Dart text, real counts, singular / plural', () {
      expect(workSiteCountLabel(total: 1, matches: 1, searching: false), '1 work site available');
      expect(workSiteCountLabel(total: 4, matches: 4, searching: false), '4 work sites available');
      expect(workSiteCountLabel(total: 4, matches: 0, searching: true), 'No work site matches');
      expect(workSiteCountLabel(total: 4, matches: 1, searching: true), '1 match');
      expect(workSiteCountLabel(total: 4, matches: 3, searching: true), '3 matches');
      for (final l in [
        workSiteCountLabel(total: 0, matches: 0, searching: true),
        workSiteCountLabel(total: 2, matches: 1, searching: true),
      ]) {
        expect(l.contains('['), isFalse);
        expect(l.contains('Instance of'), isFalse);
        expect(l.contains('length'), isFalse);
      }
    });
  });

  group('A3 pre-check order', () {
    test('while running: natural order', () {
      expect(precheckDisplayOrder([CheckStatus.pass, CheckStatus.fail, null], done: false), [0, 1, 2]);
    });
    test('when done: failed first, then warnings, then passes — stable', () {
      final st = [
        CheckStatus.pass, CheckStatus.warn, CheckStatus.pass, CheckStatus.fail,
        CheckStatus.warn, CheckStatus.fail, CheckStatus.pass,
      ];
      expect(precheckDisplayOrder(st, done: true), [3, 5, 1, 4, 0, 2, 6]);
    });
    test('all passed: unchanged', () {
      expect(precheckDisplayOrder(List.filled(14, CheckStatus.pass), done: true), List.generate(14, (i) => i));
    });
    test('outcome actions', () {
      Future<void> go() async {}
      expect(const CheckOutcome.pass('x').hasAction, isFalse);
      expect(CheckOutcome.fail('No work site selected', 'Select it', actionLabel: 'Select work site', onAction: go).hasAction, isTrue);
      expect(CheckOutcome.warn('Off', actionLabel: '', onAction: go).hasAction, isFalse);
      expect(const CheckOutcome.warn('Off').hasAction, isFalse);
    });
  });

  group('A5 / A10 Home card', () {
    test('durations keep their minutes unit', () {
      expect(cardDurationLabel(const Duration(hours: 6, minutes: 3)), '6 h 3 m');
      expect(cardDurationLabel(const Duration(hours: 2)), '2 h');
      expect(cardDurationLabel(const Duration(minutes: 45)), '45 min');
      expect(cardDurationLabel(const Duration(hours: -1, minutes: -5)), '1 h 5 m');
    });
    test("today's finished session is shown, yesterday's is not", () {
      final now = DateTime(2026, 10, 10, 18, 0);
      final inAt = DateTime(2026, 10, 10, 9, 2);
      final outAt = DateTime(2026, 10, 10, 17, 10);
      expect(todaySessionSummary(inAt, outAt, now)?.replaceAll('\u00A0', ' '), 'Last session 09:02 AM – 05:10 PM · 8 h 8 m');
      expect(todaySessionSummary(null, outAt, now)?.replaceAll('\u00A0', ' '), 'Clocked out at 05:10 PM');
      expect(todaySessionSummary(inAt, null, now), isNull);
      expect(todaySessionSummary(inAt.subtract(const Duration(days: 1)), outAt.subtract(const Duration(days: 1)), now), isNull);
    });
  });

  group('A1 clock-out without photo', () {
    test('kept on the row, still sent to the server as a user clock-out', () {
      expect(kClockOutReasonNoPhoto.toLowerCase(), contains('no photo'));
      expect(WfApi.mapReason(kClockOutReasonNoPhoto), 'user');
    });
  });

  group('B3 / #18 short break', () {
    test('countdown follows the wall clock (never freezes)', () {
      final start = DateTime(2026, 10, 10, 11, 57, 37);
      var c = shortBreakClock(start, 900, start.add(const Duration(seconds: 43)));
      expect(c.remaining, 857);
      expect(c.elapsed, 43);
      // 40 s later (the camera was open and cancelled) the display has moved on
      c = shortBreakClock(start, 900, start.add(const Duration(seconds: 83)));
      expect(c.remaining, 817);
      c = shortBreakClock(start, 900, start.add(const Duration(minutes: 20)));
      expect(c.remaining, 0);
      expect(c.elapsed, 900);
      c = shortBreakClock(start, 900, start.subtract(const Duration(seconds: 5)));
      expect(c.elapsed, 0);
      expect(c.remaining, 900);
    });
    test('a break the queue already ended is closed on screen', () {
      expect(shortBreakEndedElsewhere(screenOnBreak: true, ending: false, queueCurrent: null), isTrue);
      expect(shortBreakEndedElsewhere(screenOnBreak: true, ending: false, queueCurrent: {'type': 'lunch'}), isTrue);
      expect(shortBreakEndedElsewhere(screenOnBreak: true, ending: false, queueCurrent: {'type': 'short'}), isFalse);
      // not while the employee is ending it, and never when the screen shows no break
      expect(shortBreakEndedElsewhere(screenOnBreak: true, ending: true, queueCurrent: null), isFalse);
      expect(shortBreakEndedElsewhere(screenOnBreak: false, ending: false, queueCurrent: null), isFalse);
    });
  });

  group('#12 start-up sign-in', () {
    test('a slow keystore never signs the employee out', () {
      expect(bootSignedIn(flag: true, hasToken: false, tokenKnown: false), isTrue);
    });
    test('a token really missing still opens the sign-in screens', () {
      expect(bootSignedIn(flag: true, hasToken: false, tokenKnown: true), isFalse);
      expect(bootSignedIn(flag: true, hasToken: true, tokenKnown: true), isTrue);
      expect(bootSignedIn(flag: false, hasToken: true, tokenKnown: true), isFalse);
      expect(bootSignedIn(flag: false, hasToken: false, tokenKnown: false), isFalse);
    });
  });
}
