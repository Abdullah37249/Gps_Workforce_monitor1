// 17 Oct (owner): SIM_CHANGED and NET_WEAK device events — pure rules.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart';

Map<String, dynamic> sim(String state, String? op, {String? prev, bool initial = false}) => {
      'kind': 'sim', 'at': '2026-10-17T08:00:00Z', 'source': 'poll', 'state': state, 'operator': op,
      'operatorName': op == null ? null : 'Net $op', 'country': 'pk', 'initial': initial, 'prev': prev,
    };

void main() {
  group('SIM_CHANGED', () {
    test('the first reading is the baseline, not a change', () {
      expect(DeviceFactClassifier().feed(sim('ready', '41001', initial: true)), isEmpty);
    });
    test('removed, inserted, replaced', () {
      final removed = DeviceFactClassifier().feed(sim('absent', null, prev: 'ready|41001')).single;
      expect(removed.type, 'SIM_CHANGED');
      expect(removed.data['change'], 'removed');
      expect(removed.data['previousOperator'], '41001');
      expect(DeviceFactClassifier().feed(sim('ready', '41006', prev: 'absent|')).single.data['change'], 'inserted');
      final replaced = DeviceFactClassifier().feed(sim('ready', '41006', prev: 'ready|41001')).single;
      expect(replaced.data['change'], 'replaced');
      expect(replaced.data['operator'], '41006');
      expect(replaced.data['limits'], contains('same network is not seen'));
    });
    test('locked SIM is a state change', () {
      expect(DeviceFactClassifier().feed(sim('locked', null, prev: 'ready|41001')).single.data['change'], 'state_changed');
    });
  });

  group('NET_WEAK', () {
    const t0 = 1792224000000;   // 17 Oct 2026 ~08:00Z
    String at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();
    List<Map<String, dynamic>> feed(NetWeakTracker w, int ms, int? rtt, {bool timedOut = false}) =>
        w.feed(atMs: ms, at: at(ms), rttMs: rtt, timedOut: timedOut, transport: 'cellular', cellLevel: 1);

    test('fast requests never start it; 3 slow ones within 5 min do', () {
      final w = NetWeakTracker();
      expect(feed(w, t0, 300), isEmpty);
      expect(feed(w, t0 + 60000, 400), isEmpty);
      expect(feed(w, t0 + 120000, 350), isEmpty);
      final w2 = NetWeakTracker();
      expect(feed(w2, t0, 2500), isEmpty);
      expect(feed(w2, t0 + 60000, 3100), isEmpty);
      final on = feed(w2, t0 + 120000, 2200).single;
      expect(on['on'], true);
      expect(on['at'], at(t0));   // starts at the first slow request
      expect((on['data'] as Map)['medianRttMs'], 2500);
      expect((on['data'] as Map)['sampleCount'], 3);
    });

    test('two timeouts while connected start it', () {
      final w = NetWeakTracker();
      feed(w, t0, 500);
      feed(w, t0 + 30000, null, timedOut: true);
      expect(feed(w, t0 + 90000, null, timedOut: true).single['on'], true);
    });

    test('ends after 3 fast requests in a row, with the episode figures', () {
      final w = NetWeakTracker();
      for (var i = 0; i < 3; i++) {
        feed(w, t0 + i * 60000, 4000);
      }
      expect(w.weak, true);
      expect(feed(w, t0 + 240000, 500), isEmpty);
      expect(feed(w, t0 + 300000, 2600), isEmpty);   // a slow one resets the run
      expect(feed(w, t0 + 360000, 400), isEmpty);
      expect(feed(w, t0 + 420000, 300), isEmpty);
      final off = feed(w, t0 + 480000, 200).single;
      expect(off['on'], false);
      expect((off['data'] as Map)['endReason'], 'recovered');
      expect((off['data'] as Map)['maxRttMs'], 4000);
      expect(w.weak, false);
    });

    test('network lost ends it as offline; a long silence ends it at the last request', () {
      final w = NetWeakTracker();
      for (var i = 0; i < 3; i++) {
        feed(w, t0 + i * 60000, 4000);
      }
      final off = w.networkLost(at(t0 + 200000)).single;
      expect((off['data'] as Map)['endReason'], 'offline');
      final w2 = NetWeakTracker();
      for (var i = 0; i < 3; i++) {
        feed(w2, t0 + i * 60000, 4000);
      }
      final out = feed(w2, t0 + 120000 + 11 * 60000, 300);
      expect(out.first['at'], at(t0 + 120000));
      expect((out.first['data'] as Map)['endReason'], 'no_requests');
    });

    test('the classifier makes a start and an end NET_WEAK with one episode', () {
      final w = NetWeakTracker();
      final c = DeviceFactClassifier();
      final ev = <DevEvent>[];
      for (var i = 0; i < 3; i++) {
        for (final f in feed(w, t0 + i * 60000, 3000)) {
          ev.addAll(c.feed(f));
        }
      }
      for (var i = 3; i < 6; i++) {
        for (final f in feed(w, t0 + i * 60000, 200)) {
          ev.addAll(c.feed(f));
        }
      }
      expect(ev.map((e) => e.type), ['NET_WEAK', 'NET_WEAK']);
      expect(ev[0].data['phase'], 'start');
      expect(ev[1].data['phase'], 'end');
      expect(ev[1].data['episodeId'], ev[0].data['episodeId']);
      expect(ev[1].endedAt, at(t0 + 5 * 60000));
      expect(ev[1].data['endReason'], 'recovered');
      expect(ev[0].confidence, 'estimated');
    });

    test('uploads are not timed (their time follows their size)', () {
      expect(WfDeviceEvents.timedPath('/heartbeat'), true);
      expect(WfDeviceEvents.timedPath('/events'), true);
      expect(WfDeviceEvents.timedPath('/locations'), false);
      expect(WfDeviceEvents.timedPath('/files'), false);
      expect(WfDeviceEvents.timedPath('/device/logs'), false);
    });

    test('both types are in the list sent to Work-Force', () {
      expect(kDeviceEventTypes, containsAll(['SIM_CHANGED', 'NET_WEAK']));
      final re = RegExp(r'^[A-Z][A-Z0-9_]{1,40}$');
      expect(re.hasMatch('SIM_CHANGED') && re.hasMatch('NET_WEAK'), true);
    });
  });
}
