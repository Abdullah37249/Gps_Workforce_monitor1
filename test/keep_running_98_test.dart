// Build 98 (prod 23 Nov: in 66 of 76 shifts without points the app was stopped soon after the
// clock-in; the whole fleet records points with the old engine): the guide again after a stop
// during a shift (once a day), and "Allow all the time" first on every brand's page.
import 'package:GPS_Workforce_Monitor/Screens/settings_screen.dart';
import 'package:GPS_Workforce_Monitor/ui/keep_running_guide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  group('A. the guide after the app was stopped during a shift', () {
    final clockIn = DateTime(2026, 11, 23, 9, 2);
    Map<String, dynamic> stop(DateTime at, {bool clockedIn = true, int reason = 10}) =>
        {'atMs': at.millisecondsSinceEpoch, 'reason': reason, 'clockedIn': clockedIn};

    test('a force stop during the shift: shown', () {
      expect(keepRunningAfterStopDue(stop(DateTime(2026, 11, 23, 9, 20)), clockInAt: clockIn, today: '2026-11-23'), isTrue);
    });
    test('at most once a day', () {
      expect(keepRunningAfterStopDue(stop(DateTime(2026, 11, 23, 9, 20)), clockInAt: clockIn, today: '2026-11-23',
          shownDay: '2026-11-23'), isFalse);
      expect(keepRunningAfterStopDue(stop(DateTime(2026, 11, 24, 9, 20)), clockInAt: clockIn, today: '2026-11-24',
          shownDay: '2026-11-23'), isTrue);
    });
    test('not clocked in when it stopped, or a stop before this clock-in: not shown', () {
      expect(keepRunningAfterStopDue(stop(DateTime(2026, 11, 23, 9, 20), clockedIn: false), clockInAt: clockIn, today: '2026-11-23'), isFalse);
      expect(keepRunningAfterStopDue(stop(DateTime(2026, 11, 23, 8, 50)), clockInAt: clockIn, today: '2026-11-23'), isFalse);
      expect(keepRunningAfterStopDue(null, clockInAt: clockIn, today: '2026-11-23'), isFalse);
      expect(keepRunningAfterStopDue({'clockedIn': true}, clockInAt: clockIn, today: '2026-11-23'), isFalse);
    });
    test('the clock-in time already cleared (the shift ended): a stop while clocked in still counts', () {
      expect(keepRunningAfterStopDue(stop(DateTime(2026, 11, 23, 9, 20)), today: '2026-11-23'), isTrue);
    });
    test('the words: who stopped it, when, in English and Urdu', () {
      final byUser = keepRunningStopText(10, DateTime(2026, 11, 23, 14, 14));
      expect(byUser.$1, startsWith('The app was force-stopped at 2:14 PM during your shift'));
      expect(byUser.$1, contains('do not swipe away or force-stop'));
      expect(byUser.$2, contains('2:14 PM'));
      expect(keepRunningStopText(13, DateTime(2026, 11, 23, 14, 14)).$1, startsWith('Your phone closed the app at 2:14 PM'));
      // a permission changed (location "Allow all the time" turned off): Android closed the app
      final perm = keepRunningStopText(8, DateTime(2026, 11, 23, 11, 3));
      expect(perm.$1, contains('was changed at 11:03 AM during your shift'));
      expect(perm.$1, contains('"Allow all the time"'));
      expect(perm.$2, contains('11:03 AM'));
    });
  });

  group('C. "Allow all the time" first on every page', () {
    final brand = KeepRunningGuide.stepsForFamily(BrandFamily.vivo).$2;
    test('Android 10+ without background location: first step', () {
      final s = KeepRunningGuide.stepsToShow(brand, sdk: 34, backgroundLocation: false);
      expect(s.first, KeepRunningGuide.allowAllTheTime);
      expect(s.first.ur, isNotEmpty);
      expect(s.last, KeepRunningGuide.pauseIfUnused);
      expect(s.length, brand.length + 2);
    });
    test('already granted, or Android 9 (no such choice): not shown', () {
      expect(KeepRunningGuide.stepsToShow(brand, sdk: 34, backgroundLocation: true), isNot(contains(KeepRunningGuide.allowAllTheTime)));
      expect(KeepRunningGuide.stepsToShow(brand, sdk: 28, backgroundLocation: false), isNot(contains(KeepRunningGuide.allowAllTheTime)));
      expect(KeepRunningGuide.stepsToShow(brand, sdk: 30, backgroundLocation: true), isNot(contains(KeepRunningGuide.pauseIfUnused)));
    });
    test('every brand family gets it', () {
      for (final f in BrandFamily.values) {
        final s = KeepRunningGuide.stepsToShow(KeepRunningGuide.stepsForFamily(f).$2, sdk: 33, backgroundLocation: false);
        expect(s.first, KeepRunningGuide.allowAllTheTime, reason: '$f');
      }
    });
  });

  group('Settings: the Location row tells "while using" from "all the time"', () {
    test('all the time: Allowed', () {
      final r = SettingsScreen.locationRow(PermissionStatus.granted, PermissionStatus.granted);
      expect((r.good, r.pill, r.whileUsingOnly), (true, 'Allowed', false));
    });
    test('only while using the app: Fix, and the row says what to choose', () {
      final r = SettingsScreen.locationRow(PermissionStatus.granted, PermissionStatus.denied);
      expect((r.good, r.pill, r.whileUsingOnly), (false, 'Fix', true));
      expect(r.status, contains('Allow all the time'));
    });
    test('no location at all: Fix (the phone settings, as before)', () {
      final r = SettingsScreen.locationRow(PermissionStatus.denied, PermissionStatus.denied);
      expect((r.good, r.pill, r.whileUsingOnly), (false, 'Fix', false));
    });
  });
}
