// v10.12 (P3): Device Health Check — auto-open triggers (pure) and the screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/device_health_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health_trigger.dart';

const _base = DeviceStamp(build: '120', sdk: 34, release: '14', location: 'always', notifications: true);

HealthCheck _c(String k, bool? ok, {HealthFix fix = HealthFix.none}) =>
    HealthCheck(k, ok, const {}, null, title: 'T $k', explain: 'E $k', fix: fix);

void main() {
  group('healthAutoReason', () {
    test('first sign-in', () => expect(healthAutoReason(null, _base), HealthAutoReason.firstSignIn));
    test('nothing changed', () => expect(healthAutoReason(_base, _base), isNull));
    test('app update', () => expect(
        healthAutoReason(_base, const DeviceStamp(build: '121', sdk: 34, release: '14', location: 'always', notifications: true)),
        HealthAutoReason.appUpdate));
    test('OS update (SDK or release)', () {
      expect(healthAutoReason(_base, const DeviceStamp(build: '120', sdk: 35, release: '14', location: 'always', notifications: true)),
          HealthAutoReason.osUpdate);
      expect(healthAutoReason(_base, const DeviceStamp(build: '120', sdk: 34, release: '14.1', location: 'always', notifications: true)),
          HealthAutoReason.osUpdate);
    });
    test('permission change', () {
      expect(healthAutoReason(_base, const DeviceStamp(build: '120', sdk: 34, release: '14', location: 'whileInUse', notifications: true)),
          HealthAutoReason.permissionChange);
      expect(healthAutoReason(_base, const DeviceStamp(build: '120', sdk: 34, release: '14', location: 'always', notifications: false)),
          HealthAutoReason.permissionChange);
    });
    test('unreadable value is not a change', () => expect(healthAutoReason(_base, const DeviceStamp(build: '120')), isNull));
    test('stamp round trip', () {
      final s = DeviceStamp.fromJson('{"build":"120","sdk":34,"release":"14","location":"always","notifications":true}')!;
      expect(healthAutoReason(_base, s), isNull);
      expect(DeviceStamp.fromJson('junk'), isNull);
    });
  });

  group('shouldAutoShowHealth', () {
    test('no reason: none', () => expect(shouldAutoShowHealth(reason: null, needsAttention: 3, busy: false), HealthAutoAction.none));
    test('all good: record only', () =>
        expect(shouldAutoShowHealth(reason: HealthAutoReason.appUpdate, needsAttention: 0, busy: false), HealthAutoAction.record));
    test('something to fix: show', () =>
        expect(shouldAutoShowHealth(reason: HealthAutoReason.osUpdate, needsAttention: 2, busy: false), HealthAutoAction.show));
    test('never over a clock-in dialog', () =>
        expect(shouldAutoShowHealth(reason: HealthAutoReason.firstSignIn, needsAttention: 2, busy: true), HealthAutoAction.wait));
  });

  test('summary text', () {
    expect(healthSummary([_c('a', true), _c('b', null)]), 'All good');
    expect(healthSummary([_c('a', false), _c('b', true)]), '1 thing needs attention');
    expect(healthSummary([_c('a', false), _c('b', false)]), '2 things need attention');
  });

  testWidgets('screen: summary, checks, fix button, check again', (t) async {
    var reads = 0;
    Future<List<HealthCheck>> gather() async {
      reads++;
      return [_c('gps_on', false, fix: HealthFix.locationSettings), _c('network', true), _c('notifications', false, fix: HealthFix.notificationSettings)];
    }

    await t.pumpWidget(MaterialApp(home: DeviceHealthScreen(gather: gather)));
    await t.pumpAndSettle();
    expect(find.text('Device Health Check'), findsOneWidget);
    expect(find.text('2 things need attention'), findsOneWidget);
    expect(find.text('T gps_on'), findsOneWidget);
    expect(find.text('E network'), findsOneWidget);
    expect(find.text('Turn on'), findsOneWidget);
    expect(find.text('Allow'), findsOneWidget);
    expect(reads, 1);
    await t.tap(find.text('Check again'));
    await t.pumpAndSettle();
    expect(reads, 2);
  });
}
