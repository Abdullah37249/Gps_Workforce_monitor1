// v10.12 (P1 time check): the verdict, source, offset, messages, event and evidence mapping.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_time_check.dart';

TimeCheck tc({bool? auto = true, int? off, int? rtt, String src = TimeSource.network, DateTime? at}) {
  return TimeCheck(
    autoTime: auto,
    autoZone: true,
    timeSource: WfTimeCheck.timeSource(autoTime: auto, netDeltaMs: src == TimeSource.network ? 0 : null,
        gnssDeltaMs: src == TimeSource.gnss ? 0 : null),
    lastSyncAgeMs: null,
    offsetMs: off,
    rttMs: rtt,
    verdict: WfTimeCheck.verdict(autoTime: auto, offsetMs: off, rttMs: rtt),
    at: at ?? DateTime.utc(2026, 10, 10, 9),
  );
}

void main() {
  group('verdict', () {
    test('setting read as off → auto_time_off', () {
      expect(WfTimeCheck.verdict(autoTime: false, offsetMs: 0, rttMs: 100), TimeVerdict.autoTimeOff);
      expect(WfTimeCheck.verdict(autoTime: false), TimeVerdict.autoTimeOff);
    });
    test('unreadable setting is never "off"', () {
      expect(WfTimeCheck.verdict(autoTime: null), TimeVerdict.unverified);
      expect(WfTimeCheck.verdict(autoTime: null, offsetMs: 500, rttMs: 200), TimeVerdict.ok);
      expect(WfTimeCheck.verdict(autoTime: null, offsetMs: 600000, rttMs: 200), TimeVerdict.clockMismatch);
    });
    test('automatic on but clock off → clock_mismatch, not auto_time_off', () {
      expect(WfTimeCheck.verdict(autoTime: true, offsetMs: 5 * 60000, rttMs: 300), TimeVerdict.clockMismatch);
      expect(WfTimeCheck.verdict(autoTime: true, offsetMs: -5 * 60000, rttMs: 300), TimeVerdict.clockMismatch);
    });
    test('offline (no offset) → unverified', () {
      expect(WfTimeCheck.verdict(autoTime: true), TimeVerdict.unverified);
    });
    test('within tolerance → ok; half the round trip is allowed as slack', () {
      expect(WfTimeCheck.verdict(autoTime: true, offsetMs: 119000, rttMs: 0), TimeVerdict.ok);
      expect(WfTimeCheck.verdict(autoTime: true, offsetMs: 121000, rttMs: 0), TimeVerdict.clockMismatch);
      expect(WfTimeCheck.verdict(autoTime: true, offsetMs: 121000, rttMs: 4000), TimeVerdict.ok);
    });
  });

  group('offset with rtt/2', () {
    test('server reading placed at the middle of the trip', () {
      // phone sent at 1000, trip 400 ms, server said 1200 → phone clock is in step
      expect(WfTimeCheck.offsetMs(sentAtMs: 1000, rttMs: 400, serverMs: 1200), 0);
      expect(WfTimeCheck.offsetMs(sentAtMs: 61000, rttMs: 400, serverMs: 1200), 60000);
    });
    test('a too long or negative trip gives no offset', () {
      expect(WfTimeCheck.offsetMs(sentAtMs: 0, rttMs: 31000, serverMs: 0), isNull);
      expect(WfTimeCheck.offsetMs(sentAtMs: 0, rttMs: -1, serverMs: 0), isNull);
    });
  });

  group('time source', () {
    test('off → manual', () {
      expect(WfTimeCheck.timeSource(autoTime: false, netDeltaMs: 0), TimeSource.manual);
    });
    test('network first, then gnss, else unknown', () {
      expect(WfTimeCheck.timeSource(autoTime: true, netDeltaMs: 10, gnssDeltaMs: 5), TimeSource.network);
      expect(WfTimeCheck.timeSource(autoTime: true, netDeltaMs: 90000, gnssDeltaMs: 5), TimeSource.gnss);
      expect(WfTimeCheck.timeSource(autoTime: true), TimeSource.unknown);
      expect(WfTimeCheck.timeSource(autoTime: null, netDeltaMs: 0), TimeSource.network);
    });
  });

  group('messages', () {
    test('mismatch names the minutes, the source, Retry and Settings', () {
      final m = WfTimeCheck.message(tc(off: 7 * 60000, rtt: 200, src: TimeSource.gnss));
      expect(m.fix, contains('7 min off although automatic time is on'));
      expect(m.fix, contains('set by GPS'));
      expect(m.offerRetry && m.offerSettings, isTrue);
      final n = WfTimeCheck.message(tc(off: 7 * 60000, rtt: 200, src: TimeSource.network));
      expect(n.fix, contains('set by the network'));
    });
    test('unknown setting with mismatch does not claim automatic time is on or off', () {
      final m = WfTimeCheck.message(tc(auto: null, off: 7 * 60000, rtt: 200, src: TimeSource.unknown));
      expect(m.fix, isNot(contains('automatic time is on')));
      expect(m.title.toLowerCase(), isNot(contains('manual')));
    });
    test('unverified never says the setting is off', () {
      final m = WfTimeCheck.message(tc(auto: null));
      expect(m.title.toLowerCase(), isNot(contains('manual')));
      expect(m.title.toLowerCase(), isNot(contains('is off')));
      expect(m.fix, isNull);
    });
    test('off offers settings only', () {
      final m = WfTimeCheck.message(tc(auto: false));
      expect(m.offerSettings, isTrue);
      expect(m.offerRetry, isFalse);
    });
  });

  group('events', () {
    test('own type per problem, none for ok / unverified', () {
      expect(WfTimeCheck.event(tc(auto: false), seq: 1)!['type'], 'AUTO_TIME_OFF');
      final e = WfTimeCheck.event(tc(off: 600000, rtt: 100), seq: 2, bootId: '7', elapsedMs: 42)!;
      expect(e['type'], 'CLOCK_MISMATCH');
      expect(e['seq'], 2);
      expect(e['bootId'], '7');
      expect(e['elapsedMs'], 42);
      expect(e['source'], 'poll');
      expect((e['data'] as Map)['offsetMs'], 600000);
      expect((e['data'] as Map).keys.toSet(), {'autoTime', 'autoZone', 'timeSource', 'lastSyncAgeMs', 'offsetMs', 'rttMs', 'verdict'});
      expect((e['timeEvidence'] as Map)['timeCheck'], e['data']);
      expect(e.keys, containsAll(['clientRef', 'at', 'confidence']));
      expect(WfTimeCheck.event(tc(off: 0, rtt: 100), seq: 3), isNull);
      expect(WfTimeCheck.event(tc(), seq: 4), isNull);
    });
  });

  group('wire mapping and timeEvidence', () {
    test('unknown setting goes as "unknown", never false', () {
      final w = WfTimeCheck.toWire(tc(auto: null));
      expect(w['autoTime'], 'unknown');
      expect(w['verdict'], TimeVerdict.unverified);
    });
    test('only a recent check is added', () {
      final c = tc(off: 0, rtt: 100);
      expect(WfTimeCheck.evidenceFields(c, c.at.add(const Duration(minutes: 5))), isNotNull);
      expect(WfTimeCheck.evidenceFields(c, c.at.add(const Duration(minutes: 30))), isNull);
      expect(WfTimeCheck.evidenceFields(null, c.at), isNull);
    });
    test('timeCheck in timeEvidence does not change the signed punch', () {
      final te = {'bootId': '3', 'elapsedMs': 1000, 'phoneTime': '2026-10-10T09:00:00.000Z'};
      final withTc = WfEvidence.withTimeCheck(te, WfTimeCheck.toWire(tc(off: 0, rtt: 50)));
      expect(withTc['timeCheck'], isA<Map>());
      Map<String, String> sign(Map<String, dynamic> t) => WfEvidence.signedText(WfEvidence.punchFields(
          clientRef: 'r', atUtc: '2026-10-10T09:00:00.000Z', lat: 1, lng: 2, accuracy: 3, mock: false,
          deviceId: 'd', timeEvidence: t));
      expect(sign(withTc), sign(te));
      expect(WfEvidence.withTimeCheck(te, null), same(te));
    });
  });
}
