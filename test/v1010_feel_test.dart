import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:GPS_Workforce_Monitor/ui/app_feedback.dart';
import 'package:GPS_Workforce_Monitor/ui/app_strings.dart';
import 'package:GPS_Workforce_Monitor/ui/nav_guard.dart';

void main() {
  group('AppFeedback', () {
    test('300 ms debounce', () {
      final t0 = DateTime(2026, 10, 9, 10);
      expect(AppFeedback.tooSoon(null, t0), isFalse);
      expect(AppFeedback.tooSoon(t0, t0.add(const Duration(milliseconds: 299))), isTrue);
      expect(AppFeedback.tooSoon(t0, t0.add(const Duration(milliseconds: 300))), isFalse);
    });
    test('taps and selections are silent; outcomes have a sound', () {
      expect(AppFeedback.soundFor(FeedbackKind.tap), isNull);
      expect(AppFeedback.soundFor(FeedbackKind.selection), isNull);
      expect(AppFeedback.soundFor(FeedbackKind.success), 'sounds/success.wav');
      expect(AppFeedback.soundFor(FeedbackKind.warning), 'sounds/warning.wav');
      expect(AppFeedback.soundFor(FeedbackKind.error), 'sounds/error.wav');
    });
    test('sound assets exist and are small', () {
      for (final f in ['success', 'warning', 'error']) {
        final file = File('assets/sounds/$f.wav');
        expect(file.existsSync(), isTrue, reason: f);
        expect(file.lengthSync(), lessThan(30 * 1024), reason: f);
      }
    });
  });

  group('NavGuard', () {
    final t0 = DateTime(2026, 10, 9, 10);
    test('a second push of the same screen within 600 ms is ignored', () {
      expect(NavGuard.allowed('HdHubScreen', t0.add(const Duration(milliseconds: 200)), lastKey: 'HdHubScreen', lastAt: t0), isFalse);
      expect(NavGuard.allowed('HdHubScreen', t0.add(const Duration(milliseconds: 700)), lastKey: 'HdHubScreen', lastAt: t0), isTrue);
    });
    test('a different screen right after is allowed', () {
      expect(NavGuard.allowed('CrmHubScreen', t0.add(const Duration(milliseconds: 100)), lastKey: 'HdHubScreen', lastAt: t0), isTrue);
    });
    test('the screen already on top is not pushed again', () {
      expect(NavGuard.allowed('SettingsScreen', t0, topRoute: '/SettingsScreen'), isFalse);
      expect(NavGuard.allowed('SettingsScreen', t0, topRoute: '/HomeScreen'), isTrue);
    });
  });

  group('AppErrors.friendly never shows raw exception text', () {
    test('network', () {
      expect(AppErrors.friendly(const SocketException('Failed host lookup: x')), startsWith('No internet'));
      expect(AppErrors.friendly(Exception('SocketException: Connection refused')), startsWith('No internet'));
    });
    test('timeout', () => expect(AppErrors.friendly(TimeoutException('t')), contains('too long')));
    test('unknown', () {
      final m = AppErrors.friendly(StateError('Bad state: no element at index 3'));
      expect(m, startsWith('Something went wrong. Please try again or contact support. Reference ID: ERR-'));   // owner 19 Oct, errors
      expect(m, isNot(contains('Bad state')));
    });
    test('null', () => expect(AppErrors.friendly(null), isNotEmpty));
  });

  group('AppDateFmt', () {
    final d = DateTime(2026, 10, 9, 14, 43);
    test('formats', () {
      expect(AppDateFmt.date(d), '09 Oct 2026');
      expect(AppDateFmt.time(d), '02:43 PM');
      expect(AppDateFmt.time(DateTime(2026, 10, 9, 0, 15)), '12:15 AM');
      expect(AppDateFmt.shortDay(d), 'Fri 09 Oct');
      expect(AppDateFmt.dateTime(d), '09 Oct 2026, 02:43 PM');
    });
    // Owner, 30 Oct (server 1.24): the server's 24-hour "HH:MM" texts shown as 12-hour
    test('clock', () {
      expect(AppDateFmt.clock('09:05'), '09:05 AM');
      expect(AppDateFmt.clock('14:30:00'), '02:30 PM');
      expect(AppDateFmt.clock('00:15'), '12:15 AM');
      expect(AppDateFmt.clock('21:00 +1'), '09:00 PM +1');
      expect(AppDateFmt.clock('2026-10-30T18:05'), '06:05 PM');
      expect(AppDateFmt.clock(null), '');
      expect(AppDateFmt.clock('soon'), 'soon');
      expect(AppDateFmt.clock('25:00'), '25:00');
      expect(AppDateFmt.clockRange('09:00', '17:30'), '09:00 AM – 05:30 PM');
      expect(AppDateFmt.clockRange('', null), '');
    });
    test('iso', () {
      expect(AppDateFmt.fromIso(null), '');
      expect(AppDateFmt.fromIso('x'), '');
      expect(AppDateFmt.fromIso(d.toIso8601String(), as: AppDateFmt.date), '09 Oct 2026');
    });
  });

  test('English break texts', () {
    expect(AppStrings.breakTooEarly('11:50 PM', '12:10 AM'), contains('11:50 PM'));
    expect('${AppStrings.clockInRequiredTitle}${AppStrings.breakEndedTitle}', isNot(contains('⛔')));
  });
}
