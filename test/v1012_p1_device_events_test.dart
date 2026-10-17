// v10.12 (P1 device events): the honest device-event rules (pure parts) + the reliabilityV1 gate.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_policy.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reliability.dart';

Map<String, dynamic> fact(String kind, Map<String, dynamic> m, {String at = '2026-10-14T08:00:00.000Z', bool? screenOn = true}) =>
    {'kind': kind, 'at': at, 'elapsedMs': 1000, 'bootId': 'b7', 'interactive': screenOn, 'source': 'os_callback', ...m};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    WfPolicy.reliabilityV1Override = null;
  });

  group('Wi-Fi off', () {
    final usable = {'transport': 'wifi', 'validated': true, 'wifiRssi': -60, 'ageMs': 900000};
    test('connected + validated + screen on → turned off by the employee (verified)', () {
      final e = DeviceFactClassifier().feed(fact('wifi_state', {'enabled': false, 'before': usable, 'wifiReplacedAgoMs': 300})).single;
      expect(e.type, 'WIFI_TURNED_OFF');
      expect(e.confidence, 'verified');
      expect(e.source, 'os_callback');
      expect(e.data['byEmployee'], isTrue);
      expect(e.data['rssiBefore'], -60);
      expect(e.data['summary'], 'Wi-Fi turned off by the employee');
      expect(e.data.containsKey('ssid'), isFalse);
    });
    test('screen off, or not validated, or Wi-Fi long gone → "switched off", no blame', () {
      for (final f in [
        fact('wifi_state', {'enabled': false, 'before': usable}, screenOn: false),
        fact('wifi_state', {'enabled': false, 'before': {...usable, 'validated': false}}),
        fact('wifi_state', {'enabled': false, 'before': usable, 'wifiReplacedAgoMs': 600000}),
        fact('wifi_state', {'enabled': false, 'before': null}),
      ]) {
        final e = DeviceFactClassifier().feed(f).single;
        expect(e.data.containsKey('byEmployee'), isFalse);   // §9.7: left out unless seen
        expect(e.data['summary'], 'Wi-Fi switched off');
      }
    });
    test('Wi-Fi on → nothing', () {
      expect(DeviceFactClassifier().feed(fact('wifi_state', {'enabled': true})), isEmpty);
    });
  });

  group('mobile data off', () {
    final usable = {'hasSim': true, 'cellLevel': 3, 'airplane': false, 'cellOutOfService': false};
    test('1 → 0 with SIM, signal, screen on → by the employee', () {
      final e = DeviceFactClassifier().feed(fact('mobile_data', {'setting': 0, 'prevSetting': 1, 'before': usable})).single;
      expect(e.type, 'MOBILE_DATA_TURNED_OFF');
      expect(e.data['byEmployee'], isTrue);
      expect(e.confidence, 'verified');
    });
    test('no signal before → "switched off"; unknown previous value → estimated', () {
      final e = DeviceFactClassifier().feed(fact('mobile_data', {'setting': 0, 'prevSetting': 1, 'before': {...usable, 'cellLevel': 0}})).single;
      expect(e.data.containsKey('byEmployee'), isFalse);   // §9.7: left out unless seen
      expect(e.data['summary'], 'Mobile data switched off');
      final u = DeviceFactClassifier().feed(fact('mobile_data', {'setting': 0, 'prevSetting': null, 'before': usable})).single;
      expect(u.confidence, 'estimated');
      expect(u.data.containsKey('byEmployee'), isFalse);
    });
    test('turned on / unreadable → nothing', () {
      expect(DeviceFactClassifier().feed(fact('mobile_data', {'setting': 1, 'prevSetting': 0})), isEmpty);
      expect(DeviceFactClassifier().feed(fact('mobile_data', {'setting': null, 'prevSetting': 1})), isEmpty);
    });
  });

  test('airplane / location / battery saver are intervals with start and endedAt', () {
    final c = DeviceFactClassifier();
    // Phase 1 (17 Oct audit): the start is sent at once, the end carries the same episode
    final start = c.feed(fact('airplane', {'on': true}, at: '2026-10-14T08:00:00.000Z')).single;
    expect(start.type, 'AIRPLANE_MODE');
    expect(start.endedAt, isNull);
    expect(start.data['phase'], 'start');
    final e = c.feed(fact('airplane', {'on': false}, at: '2026-10-14T08:05:00.000Z')).single;
    expect(e.data['phase'], 'end');
    expect(e.data['episodeId'], start.data['episodeId']);
    expect(e.type, 'AIRPLANE_MODE');
    expect(e.at, '2026-10-14T08:00:00.000Z');
    expect(e.endedAt, '2026-10-14T08:05:00.000Z');
    expect(e.data['durationMs'], 300000);
    // survives a restart of the app (state is JSON)
    c.feed(fact('location_mode', {'enabled': false, 'gps': false, 'network': false}));
    final c2 = DeviceFactClassifier.fromJson(jsonDecode(jsonEncode(c.toJson())) as Map);
    expect(c2.feed(fact('location_mode', {'enabled': true}, at: '2026-10-14T09:00:00.000Z')).single.type, 'LOCATION_SERVICES_OFF');
    c2.feed(fact('power_save', {'on': true}));
    final bm = c2.feed(fact('power_save', {'on': false})).single;
    expect(bm.type, 'BATTERY_MODE');
    expect(bm.data['mode'], 'power_save');
  });

  test('reboot closes open intervals at the boot (estimated) and records PHONE_REBOOT', () {
    final c = DeviceFactClassifier();
    c.feed(fact('device_idle', {'on': true}));
    final out = c.feed(fact('process_start', {'prevBootId': 'b6', 'bootAt': '2026-10-14T08:30:00.000Z', 'versionCode': 5, 'prevVersionCode': 4,
        'lastUpdateAt': '2026-10-14T08:29:00.000Z'}));
    expect(out.map((e) => e.type), containsAll(['APP_PROCESS_START', 'PHONE_REBOOT', 'DOZE', 'APP_UPDATED']));
    final doze = out.firstWhere((e) => e.type == 'DOZE');
    expect(doze.confidence, 'estimated');
    expect(doze.endedAt, '2026-10-14T08:30:00.000Z');
    expect(out.firstWhere((e) => e.type == 'APP_UPDATED').at, '2026-10-14T08:29:00.000Z');
    // same boot, same version → only the process start
    expect(DeviceFactClassifier().feed(fact('process_start', {'prevBootId': 'b7', 'versionCode': 5, 'prevVersionCode': 5})).map((e) => e.type),
        ['APP_PROCESS_START']);
  });

  test('app exit: force stop named, self exit / update ignored', () {
    final e = DeviceFactClassifier().feed(fact('app_exit', {'reason': 10, 'reasonText': 'FORCE_STOP', 'exitAt': '2026-10-14T07:00:00.000Z'})).single;
    expect(e.type, 'APP_KILLED');
    expect(e.data['forceStopped'], isTrue);
    expect(e.at, '2026-10-14T07:00:00.000Z');
    expect(DeviceFactClassifier().feed(fact('app_exit', {'reason': 1})), isEmpty);
    expect(DeviceFactClassifier().feed(fact('app_exit', {'reason': 16})), isEmpty);
  });

  test('time: manual only when automatic time is off; unknown → unverified; auto on → nothing', () {
    expect(DeviceFactClassifier().feed(fact('time_set', {'autoTime': false, 'shiftMs': 3600000})).single.type, 'TIME_CHANGED_MANUALLY');
    final u = DeviceFactClassifier().feed(fact('time_set', {'autoTime': null, 'shiftMs': 3600000})).single;
    expect(u.type, 'TIME_CHANGED');
    expect(u.confidence, 'unverified');
    expect(DeviceFactClassifier().feed(fact('time_set', {'autoTime': true, 'shiftMs': 3600000})), isEmpty);
    final tz = DeviceFactClassifier().feed(fact('timezone', {'tz': 'Asia/Karachi', 'autoZone': null})).single;
    expect(tz.data['manual'], isNull);
  });

  test('permission poll → estimated, change named', () {
    final all = DeviceFactClassifier()
        .feed({...fact('permission', {'fine': false, 'coarse': true, 'background': false, 'prev': 'true|true|true'}), 'source': 'poll'});
    // Phase 1 (Work-Force §9.2): the downgrade also gives the two alert events
    expect(all.map((x) => x.type), ['LOCATION_PERMISSION_CHANGED', 'LOCATION_ACCURACY', 'BACKGROUND_LOCATION']);
    expect(all[1].data['precise'], false);
    expect(all[2].data['granted'], false);
    final e = all.first;
    expect(e.type, 'LOCATION_PERMISSION_CHANGED');
    expect(e.data['change'], 'downgraded');
    expect(e.confidence, 'estimated');
    expect(e.source, 'poll');
  });

  group('signal', () {
    Map<String, dynamic> s(int ms, int? level, {bool? oos, bool sim = true}) => {
          'at': DateTime.utc(2026, 10, 14, 8).add(Duration(milliseconds: ms)).toIso8601String(), 'elapsedMs': ms, 'bootId': 'b7',
          'cellLevel': level, 'hasSim': sim, 'airplane': false, 'cellOutOfService': oos, 'mobileDataEnabled': true,
        };
    test('weak interval with samples', () {
      final t = SignalTracker();
      expect(t.feed(s(0, 3)), isEmpty);
      expect(t.feed(s(1000, 1)), isEmpty);
      final e = t.feed(s(90000, 3)).single;
      expect(e.type, 'SIGNAL_WEAK');
      expect(e.endedAt, isNotNull);
      expect((e.data['samples'] as List).length, greaterThanOrEqualTo(2));
    });
    test('level 0 without service state → NO_SIGNAL inferred; with out-of-service → verified', () {
      final t = SignalTracker();
      t.feed(s(0, 0));
      final e = t.feed(s(70000, 3)).single;
      expect(e.type, 'NO_SIGNAL');
      expect(e.confidence, 'estimated');
      expect(e.data['basis'], 'signal_level_0');
      expect(e.data['mobileDataEnabled'], isTrue);
      final t2 = SignalTracker();
      t2.feed(s(0, 0, oos: true));
      expect(t2.feed(s(70000, 3, oos: false)).single.confidence, 'verified');
    });
    test('no SIM / airplane → not a signal event', () {
      final t = SignalTracker();
      expect(t.feed(s(0, 0, sim: false)), isEmpty);
      expect(t.feed(s(70000, 3, sim: false)), isEmpty);
    });
    test('many changes in a minute → SIGNAL_UNSTABLE, closed when quiet', () {
      final t = SignalTracker();
      var ms = 0;
      for (final l in [3, 1, 3, 1, 3]) { t.feed(s(ms, l)); ms += 5000; }
      expect(t.openUnstable, isNotNull);
      final out = t.feed(s(200000, 3));
      expect(out.map((e) => e.type), contains('SIGNAL_UNSTABLE'));
    });
  });

  group('GPS gaps', () {
    final a = DateTime.utc(2026, 10, 14, 9), b = DateTime.utc(2026, 10, 14, 9, 40);
    test('no evidence → cause unknown, unverified', () {
      final c = classifyGpsGap(start: a, end: b, facts: const []);
      expect(c['cause'], 'unknown');
      expect(c['confidence'], 'unverified');
    });
    test('location services off before the gap → verified cause', () {
      final c = classifyGpsGap(start: a, end: b, facts: [
        {'kind': 'location_mode', 'at': '2026-10-14T08:59:00.000Z', 'enabled': false},
      ]);
      expect(c['cause'], 'location_services_off');
      expect(c['confidence'], 'verified');
    });
    test('break, reboot, kill, no fix, power save', () {
      expect(classifyGpsGap(start: a, end: b, facts: [{'kind': 'break', 'at': '2026-10-14T08:58:00.000Z', 'on': true}])['cause'],
          'tracker_paused_break');
      expect(classifyGpsGap(start: a, end: b, facts: [{'kind': 'process_start', 'at': '2026-10-14T09:20:00.000Z', 'bootId': 'b8', 'prevBootId': 'b7'}])['cause'],
          'phone_rebooted');
      expect(classifyGpsGap(start: a, end: b, facts: [{'kind': 'app_exit', 'at': '2026-10-14T09:30:00.000Z', 'exitAt': '2026-10-14T09:05:00.000Z', 'reason': 10}])['cause'],
          'app_force_stopped');
      final nf = classifyGpsGap(start: a, end: b, facts: [{'kind': 'gnss', 'at': '2026-10-14T09:10:00.000Z', 'inView': 9, 'used': 0}]);
      expect(nf['cause'], 'gps_no_fix');
      expect(nf['confidence'], 'estimated');
      expect(classifyGpsGap(start: a, end: b, facts: [{'kind': 'power_save', 'at': '2026-10-14T09:10:00.000Z', 'on': true}])['cause'],
          'battery_saver_on');
    });
    test('only consecutive seqs in one session make a gap; mock points named', () {
      final pts = [
        {'seq': 1, 'at': '2026-10-14T09:00:00.000Z', 'session': 's1', 'mock': 0},
        {'seq': 2, 'at': '2026-10-14T09:30:00.000Z', 'session': 's1', 'mock': 0},   // gap (30 min)
        {'seq': 4, 'at': '2026-10-14T10:30:00.000Z', 'session': 's1', 'mock': 0},   // seq 3 missing → no claim
        {'seq': 5, 'at': '2026-10-14T23:00:00.000Z', 'session': 's2', 'mock': 0},   // other session → no claim
        {'seq': 6, 'at': '2026-10-14T23:01:00.000Z', 'session': 's2', 'mock': 1},
        {'seq': 7, 'at': '2026-10-14T23:02:00.000Z', 'session': 's2', 'mock': 0},
      ];
      final ev = gpsGapEvents(pts, const []);
      expect(ev.where((e) => e.type == 'GPS_GAP').length, 1);
      final g = ev.firstWhere((e) => e.type == 'GPS_GAP');
      expect(g.data['seqBefore'], 1);
      expect(g.data['cause'], 'unknown');
      expect(ev.where((e) => e.type == 'MOCK_LOCATION').length, 1);
    });
  });

  test('envelope carries the §9.4/9.5 fields', () {
    final e = DeviceFactClassifier().feed(fact('auto_time', {'which': 'time', 'enabled': false})).single;
    final env = deviceEnvelope(clientRef: 'r1', e: e, seq: 9);
    for (final k in ['seq', 'bootId', 'elapsedMs', 'source', 'confidence', 'at', 'data', 'type']) {
      expect(env.containsKey(k), isTrue, reason: k);
    }
    final item = eventFromEnvelope(env);
    expect(item['type'], 'AUTO_TIME_TOGGLED');
    expect((item['envelope'] as Map)['confidence'], 'verified');
  });

  test('switch off → nothing recorded', () async {
    WfPolicy.reliabilityV1Override = false;
    await WfDeviceEvents.onNetFacts({'cellLevel': 0, 'hasSim': true, 'at': '2026-10-14T08:00:00.000Z', 'elapsedMs': 1});
    await WfDeviceEvents.noteFact('break', {'on': true});
    final p = await SharedPreferences.getInstance();
    expect(p.getString(WfDeviceEvents.kState), isNull);
    expect(p.getStringList(WfDeviceEvents.kHistory), isNull);
    expect(await WfDeviceEvents.queued(), isEmpty);
  });

  test('every type is listed for the contract', () {
    expect(kDeviceEventTypes.toSet().length, kDeviceEventTypes.length);
    expect(kDeviceEventTypes, containsAll(['WIFI_TURNED_OFF', 'MOBILE_DATA_TURNED_OFF', 'GPS_GAP', 'NO_SIGNAL']));
  });

  group('§9.7 data fields', () {
    test('airplane / doze carry on:true; manual time carries fromMs / toMs; update carries toBuild', () {
      final c = DeviceFactClassifier();
      c.feed(fact('airplane', {'on': true}));
      expect(c.feed(fact('airplane', {'on': false})).single.data['on'], isTrue);
      c.feed(fact('device_idle', {'on': true}));
      expect(c.feed(fact('device_idle', {'on': false})).single.data['on'], isTrue);
      final t = DeviceFactClassifier().feed(fact('time_set', {'autoTime': false, 'shiftMs': 60000}, at: '2026-10-14T09:00:00.000Z')).single;
      final to = DateTime.parse('2026-10-14T09:00:00.000Z').millisecondsSinceEpoch;
      expect(t.data['toMs'], to);
      expect(t.data['fromMs'], to - 60000);
      final u = DeviceFactClassifier().feed(fact('process_start', {'versionCode': 31, 'prevVersionCode': 30}));
      expect(u.firstWhere((e) => e.type == 'APP_UPDATED').data['toBuild'], 31);
    });
    test('NO_SIGNAL carries the position where it started', () {
      final s = SignalTracker();
      s.feed({'at': '2026-10-14T09:00:00.000Z', 'hasSim': true, 'cellLevel': 0, 'cellOutOfService': true, 'elapsedMs': 1000, 'lat': 31.5, 'lng': 74.3});
      final e = s.feed({'at': '2026-10-14T09:05:00.000Z', 'hasSim': true, 'cellLevel': 3, 'cellOutOfService': false, 'elapsedMs': 301000})
          .firstWhere((e) => e.type == 'NO_SIGNAL');
      expect(e.data['lat'], 31.5);
      expect(e.data['lng'], 74.3);
    });
  });
}
