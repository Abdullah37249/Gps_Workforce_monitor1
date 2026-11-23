// v10.12 (P1 send): the reliabilityV1 switch. Off (the default) = every request is byte-for-byte
// what it was; on = the agreed fields (Work-Force §5.5, §8.2, §9.2, §9.4, §9.5).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_policy.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reliability.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    WfPolicy.reliabilityV1Override = null;
    WfPolicy.snapshot = null;
    WfIds.employeeId = 'emp-1';
  });

  group('the switch', () {
    test('off by default (no /config, empty /config, local constant)', () {
      expect(WfPolicy.kReliabilityV1Default, isFalse);
      expect(WfPolicy.reliabilityV1, isFalse);
      expect(WfPolicy.reliabilityV1Of(null), isFalse);
      expect(WfPolicy.reliabilityV1Of({}), isFalse);
      expect(WfPolicy.reliabilityV1Of({'flags': {'reliabilityV1': 'true'}}), isFalse);
    });
    test('on only with a real true in /config flags (or features)', () {
      expect(WfPolicy.reliabilityV1Of({'flags': {'reliabilityV1': true}}), isTrue);
      expect(WfPolicy.reliabilityV1Of({'features': {'reliabilityV1': true}}), isTrue);
      WfPolicy.snapshot = {'flags': {'reliabilityV1': true}};
      expect(WfPolicy.reliabilityV1, isTrue);
    });
  });

  group('/locations', () {
    final row = {
      'seq': 7, 'at_utc': '2026-10-14T08:00:00.000Z', 'lat_in': 24.86, 'lng_in': 67.0, 'accuracy': 5.0,
      'speed': 1.5, 'bearing': 90.0, 'altitude': 10.0, 'battery': 80, 'is_mock': 0, 'kind': 'move',
      'session_id': 's1', 'speed_accuracy': 0.8,
    };
    const today = '{"sessionId":"s1","points":[{"seq":7,"at":"2026-10-14T08:00:00.000Z","lat":24.86,"lng":67.0,'
        '"accuracyM":5.0,"speedMps":1.5,"bearing":90.0,"altitudeM":10.0,"battery":80,"charging":null,"mock":false,'
        '"provider":"fused","screenOn":null,"kind":"move"}]}';

    Future<String> body([Map<String, dynamic>? r0]) async {
      String? out;
      WfOutbox.capturing = true;
      try {
        final r = await WfApi.postLocations([r0 ?? row]);
        expect(r.statusCode, 200);
        out = WfOutbox.capturedForTest.last['body'] is Map ? jsonEncode(WfOutbox.capturedForTest.last['body']) : null;
      } finally {
        WfOutbox.capturing = false;
        WfOutbox.capturedForTest.clear();
      }
      return out!;
    }

    test('off: byte-for-byte unchanged (no speedAccuracyMps even when saved)', () async {
      expect(await body(), today);
    });
    test('Work-Force (30 Oct): offline only when recorded with no connection', () async {
      final j = jsonDecode(await body({...row, 'offline': 1})) as Map;
      expect((j['points'] as List).first['offline'], isTrue);
      final k = jsonDecode(await body({...row, 'offline': 0})) as Map;
      expect((k['points'] as List).first.containsKey('offline'), isFalse);
    });
    test('Work-Force (30 Oct): lastKnown only for the cached position', () async {
      final j = jsonDecode(await body({...row, 'last_known': 1})) as Map;
      expect((j['points'] as List).first['lastKnown'], isTrue);
      expect((jsonDecode(await body()) as Map)['points'][0].containsKey('lastKnown'), isFalse);
    });
    test('on: speedAccuracyMps from the saved column', () async {
      WfPolicy.reliabilityV1Override = true;
      final j = jsonDecode(await body()) as Map;
      expect((j['points'] as List).first['speedAccuracyMps'], 0.8);
    });
  });

  group('/events', () {
    // Build 97 (Work-Force Dev contract note, 23 Nov, MOBILE_API §9.2): break events carry the fix's
    // accuracy as accuracyM and a fresh fix's locationAgeS 0; other events are unchanged
    test('break: accuracyM and locationAgeS 0 next to lat / lng', () async {
      WfOutbox.capturing = true;
      try {
        await WfApi.sendEvents([{'type': 'BREAK_START', 'at': DateTime.utc(2026, 11, 23, 9, 48, 57), 'seed': 'break|s|start',
          'lat': 32.501429, 'lng': 74.4978673, 'accuracy': 14.534, 'mock': false, 'locationAgeS': 0, 'data': {'name': 'Prayer Break'}}]);
        final item = (WfOutbox.capturedForTest.last['body'] as Map)['events'][0] as Map;
        expect(item['accuracyM'], 14.534);
        expect(item['locationAgeS'], 0);
        expect(item['lat'], 32.501429);
        await WfApi.sendEvents([{'type': 'GPS_FRAUD', 'at': DateTime.utc(2026, 11, 23, 9), 'seed': 'g',
          'lat': 32.5, 'lng': 74.4, 'accuracy': 9.0, 'data': {'a': 1}}]);
        expect(((WfOutbox.capturedForTest.last['body'] as Map)['events'][0] as Map).containsKey('accuracyM'), isFalse);
      } finally {
        WfOutbox.capturing = false;
        WfOutbox.capturedForTest.clear();
      }
    });

    test('off: an ordinary event is byte-for-byte unchanged', () async {
      WfOutbox.capturing = true;
      try {
        await WfApi.sendEvents([{'type': 'GPS_FRAUD', 'at': DateTime.utc(2026, 10, 14, 8), 'seed': 's', 'data': {'a': 1}}]);
        final b = jsonEncode(WfOutbox.capturedForTest.last['body']);
        final ref = WfApi.ref('GPS_FRAUD|s');
        expect(b, '{"events":[{"clientRef":"$ref","type":"GPS_FRAUD","at":"2026-10-14T08:00:00.000Z","tz":"UTC","data":{"a":1}}]}');
      } finally {
        WfOutbox.capturing = false;
        WfOutbox.capturedForTest.clear();
      }
    });

    test('NET_STATE envelope → /events item (§9.4/§9.5), clientRef from the local id', () async {
      final env = netStateEnvelope(clientRef: 'net-b-1', state: const NetState(NetKind.wifi, strength: NetStrength.weak),
          facts: NetFacts.fromMap({'transport': 'wifi', 'wifiLevel': 1, 'validated': true}),
          startedAt: '2026-10-14T08:00:00.000Z', seq: 1, bootId: 'b', elapsedMs: 5, snapshot: true);
      WfOutbox.capturing = true;
      try {
        await WfApi.sendEvents([eventFromEnvelope(jsonDecode(jsonEncode(env)) as Map<String, dynamic>)]);
        final e = (WfOutbox.capturedForTest.last['body'] as Map)['events'][0] as Map;
        expect(e['clientRef'], WfApi.ref('NET_STATE|net-b-1'));
        expect(e['type'], 'NET_STATE');
        expect(e['at'], '2026-10-14T08:00:00.000Z');
        expect(e['state'], 'wifi');
        expect(e['strength'], 'weak');
        expect(e['snapshot'], true);
        expect(e['seq'], 1);
        expect(e['bootId'], 'b');
        expect(e['elapsedMs'], 5);
        expect(e['source'], 'os_callback');
        expect(e['confidence'], 'verified');
        expect(e['data'], {'transport': 'wifi', 'validated': true, 'wifiLevel': 1});
        expect(e.containsKey('observed'), isFalse);
      } finally {
        WfOutbox.capturing = false;
        WfOutbox.capturedForTest.clear();
      }
    });

    test('STORAGE_LOW → data {freeMb, pendingRecords}', () {
      final e = eventFromEnvelope(storageLowEnvelope(clientRef: 'st-1', startedAt: '2026-10-14T08:00:00.000Z', seq: 2,
          freeMb: 150, pendingRecords: 9));
      expect(e['type'], 'STORAGE_LOW');
      expect(e['seed'], 'st-1');
      expect(e['data'], {'freeMb': 150, 'pendingRecords': 9});
      expect((e['envelope'] as Map)['seq'], 2);
    });

    test('older kept envelopes (startedAt / observed) still map', () {
      final e = eventFromEnvelope({'clientRef': 'x', 'type': 'NET_STATE', 'startedAt': '2026-10-14T08:00:00Z', 'observed': {'state': 'wifi'}});
      expect(e['at'], DateTime.utc(2026, 10, 14, 8));
      expect(e['data'], {'state': 'wifi'});
    });

    test('off: drain sends nothing and keeps every queue', () async {
      SharedPreferences.setMockInitialValues({WfNetMonitor.kQueue: ['{"clientRef":"a","type":"NET_STATE"}']});
      await WfReliability.drain();
      expect((await SharedPreferences.getInstance()).getStringList(WfNetMonitor.kQueue), hasLength(1));
    });
  });

  group('heartbeat network', () {
    test('the same fields as NET_STATE', () {
      WfNetMonitor.resetForTest();
      final n = WfNetMonitor.heartbeatNetwork();
      expect(n.keys.toSet(), {'state', 'data'});
      expect(n['state'], 'unknown');
    });
  });

  group('/device/health', () {
    final local = buildHealthChecks(const HealthInputs(gpsOn: false));
    test('server title / text / fix replace the local wording; local is the fallback', () {
      final server = ServerCheck.listFrom({'checks': [
        {'key': 'gps_on', 'ok': false, 'level': 'red', 'title': 'Location off', 'text': 'Turn on Location.', 'fix': 'location_settings'},
        {'key': 'notifications', 'level': 'unknown'},
      ]});
      final out = withServerText(local, server);
      final g = out.firstWhere((c) => c.key == 'gps_on');
      expect(g.title, 'Location off');
      expect(g.explain, 'Turn on Location.');
      expect(g.fix, HealthFix.locationSettings);
      expect(g.ok, false);
      final n = out.firstWhere((c) => c.key == 'notifications');
      final l = local.firstWhere((c) => c.key == 'notifications');
      expect(n.title, l.title);
      expect(n.explain, l.explain);
    });
    test('no server reply = local checks', () => expect(identical(withServerText(local, const []), local), isTrue));
    test('DS-BD3 (30 Oct): an old "ok" text never covers a check that is failing now', () {
      final server = ServerCheck.listFrom({'checks': [{'key': 'gps_on', 'level': 'ok', 'text': 'OK'}]});
      final g = withServerText(local, server).firstWhere((c) => c.key == 'gps_on');
      expect(g.ok, false);
      expect(g.explain, isNot('OK'));
    });
    test('off: nothing sent', () async {
      await WfHealth.sendIfDue(force: true);
      expect((await SharedPreferences.getInstance()).getString(WfHealth.kLastSent), isNull);
    });
  });
}
