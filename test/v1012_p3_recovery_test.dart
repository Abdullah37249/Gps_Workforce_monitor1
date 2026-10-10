// v10.12 (P3): self-recovery — backoff with jitter, run outcome, alerts only when action is needed.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_recovery.dart';

void main() {
  group('backoffDelay', () {
    test('no failure: no wait', () => expect(backoffDelay(0, 0.7), Duration.zero));
    test('first failure: 7.5..15 s', () {
      expect(backoffDelay(1, 0), const Duration(milliseconds: 7500));
      expect(backoffDelay(1, 1), const Duration(seconds: 15));
    });
    test('doubles', () {
      expect(backoffDelay(2, 1), const Duration(seconds: 30));
      expect(backoffDelay(3, 1), const Duration(seconds: 60));
      expect(backoffDelay(4, 0), const Duration(seconds: 60));
    });
    test('never more than 15 min, never less than half the cap', () {
      for (final n in [7, 8, 20, 50, 1000]) {
        for (final j in [0.0, 0.3, 1.0, 5.0, -1.0, double.nan]) {
          final d = backoffDelay(n, j);
          expect(d <= const Duration(minutes: 15), true);
          expect(d >= const Duration(seconds: 450), true);
        }
      }
    });
    test('jitter spreads phones apart', () => expect(backoffDelay(3, 0.1) != backoffDelay(3, 0.9), true));
  });

  group('runOutcome', () {
    test('nothing left is success', () => expect(runOutcome(50, 0), RunOutcome.success));
    test('fewer left is success', () => expect(runOutcome(50, 10), RunOutcome.success));
    test('same or more left is failure', () {
      expect(runOutcome(50, 50), RunOutcome.failure);
      expect(runOutcome(50, 60), RunOutcome.failure);
    });
    test('first run or count unreadable: unknown', () {
      expect(runOutcome(null, 5), RunOutcome.unknown);
      expect(runOutcome(5, null), RunOutcome.unknown);
    });
  });

  group('recoveryAlerts', () {
    final now = DateTime(2026, 10, 10, 12);
    test('all well: nothing', () => expect(recoveryAlerts(now: now, clockedIn: true, locationPermission: true, gpsOn: true), isEmpty));
    test('unsent more than 24 h', () {
      expect(recoveryAlerts(now: now, unsentSince: now.subtract(const Duration(hours: 25))), [RecoveryAlert.unsentLong]);
      expect(recoveryAlerts(now: now, unsentSince: now.subtract(const Duration(hours: 23))), isEmpty);
    });
    test('permission blocks tracking only during a shift', () {
      expect(recoveryAlerts(now: now, clockedIn: true, locationPermission: false), [RecoveryAlert.locationPermission]);
      expect(recoveryAlerts(now: now, clockedIn: false, locationPermission: false), isEmpty);
      expect(recoveryAlerts(now: now, clockedIn: true, gpsOn: false), [RecoveryAlert.gpsOff]);
    });
    test('unreadable is never an alert', () => expect(recoveryAlerts(now: now, clockedIn: true), isEmpty));
  });

  group('WfRecovery gate', () {
    tearDown(WfRecovery.resetForTest);
    test('only the periodic timer waits for the backoff', () {
      WfRecovery.enabled = true;
      final now = DateTime(2026, 10, 10, 12);
      WfRecovery.nextAllowedAt = now.add(const Duration(minutes: 2));
      expect(WfRecovery.mayRun('periodic', now), false);
      expect(WfRecovery.mayRun('online', now), true);
      expect(WfRecovery.mayRun('validated', now), true);
      expect(WfRecovery.mayRun('periodic', now.add(const Duration(minutes: 3))), true);
    });
  });
}
