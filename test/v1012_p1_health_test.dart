// v10.12 (P1 health): checks[] and STORAGE_LOW threshold logic.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_time_check.dart';

HealthCheck _k(List<HealthCheck> l, String k) => l.firstWhere((c) => c.key == k);

void main() {
  final day = DateTime(2026, 10, 10, 9);

  group('storageDecision', () {
    test('plenty of space, few pending: nothing', () {
      final d = storageDecision(freeMb: 4000, pending: 10, now: day);
      expect([d.low, d.record, d.warnUser], [false, false, false]);
    });
    test('under 500 MB: record, no banner', () {
      final d = storageDecision(freeMb: 499, pending: 0, now: day);
      expect([d.low, d.record, d.warnUser], [true, true, false]);
    });
    test('500 MB exactly is not low', () => expect(storageDecision(freeMb: 500, now: day).low, false));
    test('more than 2000 pending: low even with space', () {
      expect(storageDecision(freeMb: 9000, pending: 2001, now: day).record, true);
      expect(storageDecision(freeMb: 9000, pending: 2000, now: day).low, false);
    });
    test('under 200 MB: banner', () => expect(storageDecision(freeMb: 199, now: day).warnUser, true));
    test('at most once per day', () {
      expect(storageDecision(freeMb: 100, lastRecordedDay: '2026-10-10', now: day).record, false);
      expect(storageDecision(freeMb: 100, lastRecordedDay: '2026-10-10', now: day).warnUser, true);
      expect(storageDecision(freeMb: 100, lastRecordedDay: '2026-10-09', now: day).record, true);
    });
    test('unknown free space is not low', () => expect(storageDecision(freeMb: null, now: day).low, false));
    test('envelope shape', () {
      final e = storageLowEnvelope(clientRef: 'r', startedAt: 't', seq: 1, freeMb: 150, pendingRecords: 7);
      expect(e['type'], 'STORAGE_LOW');
      expect(e['observed'], {'freeMb': 150, 'pendingRecords': 7});
    });
  });

  group('health checks', () {
    test('all keys present, wire is {key, ok, observed, fixHint}', () {
      final l = buildHealthChecks(const HealthInputs());
      expect(l.map((c) => c.key), containsAll(['network', 'internet_validated', 'api_reachable', 'mqtt_connected',
          'location_permission', 'background_location', 'battery_optimisation', 'gps_on', 'auto_time', 'notifications', 'storage']));
      final w = healthChecksWire(l);
      expect(w.first.keys.toSet(), {'key', 'ok', 'observed', 'fixHint'});
      // nothing known → nothing reported as bad
      expect(l.where((c) => c.ok == false), isEmpty);
      expect(_k(l, 'mqtt_connected').observed['status'], 'not used');
    });

    test('server unreachable carries the last error', () {
      final l = buildHealthChecks(const HealthInputs(
        net: NetState(NetKind.serverUnreachable, reason: NetReason.timeout),
        facts: NetFacts(transport: 'wifi', validated: true),
        lastApiError: 'timeout',
      ));
      final a = _k(l, 'api_reachable');
      expect(a.ok, false);
      expect(a.observed['lastError'], 'timeout');
      expect(a.fixHint, 'retry_later');
      expect(_k(l, 'network').ok, true);
      expect(_k(l, 'internet_validated').ok, true);
    });

    test('captive portal → internet not validated with sign-in hint', () {
      final l = buildHealthChecks(const HealthInputs(
        net: NetState(NetKind.connectedNoInternet, reason: NetReason.captive),
        facts: NetFacts(transport: 'wifi', validated: false, captive: true),
      ));
      expect(_k(l, 'internet_validated').ok, false);
      expect(_k(l, 'internet_validated').fixHint, 'sign_in_to_wifi');
    });

    test('no network', () {
      final l = buildHealthChecks(const HealthInputs(
          net: NetState(NetKind.internetOff, reason: NetReason.airplane), facts: NetFacts(transport: 'none', airplane: true)));
      expect(_k(l, 'network').ok, false);
      expect(_k(l, 'internet_validated').ok, isNull);
    });

    test('auto time: unverified is unknown, off is bad', () {
      TimeCheck t(String v, bool? auto) => TimeCheck(autoTime: auto, autoZone: null, timeSource: 'unknown',
          lastSyncAgeMs: null, offsetMs: null, rttMs: null, verdict: v, at: day);
      expect(_k(buildHealthChecks(HealthInputs(time: t(TimeVerdict.unverified, null))), 'auto_time').ok, isNull);
      final off = _k(buildHealthChecks(HealthInputs(time: t(TimeVerdict.autoTimeOff, false))), 'auto_time');
      expect(off.ok, false);
      expect(off.fixHint, 'turn_on_auto_time');
      expect(_k(buildHealthChecks(HealthInputs(time: t(TimeVerdict.ok, true))), 'auto_time').ok, true);
    });

    test('background location not needed is fine', () {
      final l = buildHealthChecks(const HealthInputs(backgroundLocation: false, backgroundNeeded: false));
      expect(_k(l, 'background_location').ok, true);
    });

    test('storage check follows the thresholds', () {
      expect(_k(buildHealthChecks(const HealthInputs(freeMb: 300, pendingRecords: 1)), 'storage').ok, false);
      expect(_k(buildHealthChecks(const HealthInputs(freeMb: 3000, pendingRecords: 1)), 'storage').ok, true);
      expect(_k(buildHealthChecks(const HealthInputs(freeMb: 3000, pendingRecords: 2500)), 'storage').fixHint, 'free_space');
    });
  });
}
