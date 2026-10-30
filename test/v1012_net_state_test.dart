// v10.12 (P1 network): the pure connectivity model and the transition recorder.
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

NetFacts f(Map<String, dynamic> m) => NetFacts.fromMap(m);

void main() {
  group('classify', () {
    test('Wi-Fi strengths', () {
      expect(classify(f({'transport': 'wifi', 'validated': true, 'wifiLevel': 4})), const NetState(NetKind.wifi, strength: NetStrength.strong));
      expect(classify(f({'transport': 'wifi', 'validated': true, 'wifiLevel': 2})).strength, NetStrength.moderate);
      expect(classify(f({'transport': 'wifi', 'validated': true, 'wifiLevel': 1})).strength, NetStrength.weak);
    });
    test('mobile weak + label', () {
      final facts = f({'transport': 'cellular', 'validated': true, 'cellLevel': 1});
      final s = classify(facts);
      expect(s.kind, NetKind.mobile);
      expect(labelFor(s, facts), 'Mobile data (weak)');
      expect(labelFor(classify(f({'transport': 'cellular', 'validated': true, 'cellLevel': 4})), f({'transport': 'cellular'})), 'Mobile data');
    });
    test('vpn uses the underlying network', () {
      expect(classify(f({'transport': 'vpn', 'underlying': 'cellular', 'validated': true, 'cellLevel': 3})).kind, NetKind.mobile);
    });
    test('captive and not validated', () {
      final cap = f({'transport': 'wifi', 'validated': false, 'captive': true});
      expect(classify(cap).reason, NetReason.captive);
      expect(labelFor(classify(cap), cap), 'Wi-Fi sign-in needed');
      final nv = f({'transport': 'wifi', 'validated': false});
      expect(classify(nv).kind, NetKind.connectedNoInternet);
      expect(labelFor(classify(nv), nv), 'Wi-Fi, no internet');
    });
    test('internet off: airplane, data off', () {
      expect(classify(f({'transport': 'none', 'airplane': true})), const NetState(NetKind.internetOff, reason: NetReason.airplane));
      final off = f({'transport': 'none', 'airplane': false, 'mobileDataEnabled': false, 'wifiEnabled': false});
      expect(classify(off).kind, NetKind.internetOff);
      expect(labelFor(classify(off), off), 'Mobile data off');
      final air = f({'transport': 'none', 'airplane': true});
      expect(labelFor(classify(air), air), 'Airplane mode on');   // owner, 30 Oct
    });
    test('no signal', () {
      expect(classify(f({'transport': 'none', 'cellOutOfService': true})).kind, NetKind.noSignal);
      expect(classify(f({'transport': 'none', 'mobileDataEnabled': true, 'cellLevel': 0})).kind, NetKind.noSignal);
      // unreadable facts are never treated as "off"
      expect(classify(f({'transport': 'none'})).kind, NetKind.noSignal);
    });
    test('unstable and server unreachable', () {
      final ok = f({'transport': 'wifi', 'validated': true, 'wifiLevel': 4});
      expect(classify(ok, flapsLastMinute: 5).kind, NetKind.unstable);
      final s = classify(ok, serverFailures: 2, serverReason: NetReason.dns);
      expect(s.kind, NetKind.serverUnreachable);
      expect(s.reasonWire, 'dns');
      expect(labelFor(s, ok), 'Work-Force not reachable');
      expect(classify(ok, serverFailures: 1).kind, NetKind.wifi);
    });
  });

  test('reasonForError', () {
    expect(reasonForError(const SocketException('Failed host lookup: x')), NetReason.dns);
    expect(reasonForError(const HandshakeException('bad')), NetReason.tls);
    expect(reasonForError(const SocketException('timeout')), NetReason.timeout);
    expect(reasonForError(const SocketException('Connection refused')), NetReason.refused);
    expect(reasonForError(null, status: 503), NetReason.http5xx);
    expect(reasonForError(null, status: 200), isNull);
    expect(const NetState(NetKind.serverUnreachable, reason: NetReason.http5xx).reasonWire, '5xx');
  });

  test('coalesce drops short handovers', () {
    const w = NetState(NetKind.wifi), m = NetState(NetKind.mobile);
    final out = coalesce([MapEntry(w, 0), MapEntry(m, 1000), MapEntry(w, 3000), MapEntry(m, 20000)]);
    expect(out.map((e) => e.key).toList(), [w, m]);
    expect(out.last.value, 20000);
  });

  test('envelope wire mapping', () {
    final e = netStateEnvelope(clientRef: 'c', state: const NetState(NetKind.mobile, strength: NetStrength.weak),
        facts: f({'transport': 'cellular', 'cellLevel': 1}), startedAt: 'T', seq: 3, bootId: 'b1', elapsedMs: 99);
    expect(e['type'], 'NET_STATE');
    expect(e['seq'], 3);
    expect(e['source'], 'os_callback');
    expect(e['at'], 'T');
    expect(e['state'], 'mobile');                      // §9.5: top-level
    expect(e['strength'], 'weak');
    expect(e['data']['transport'], 'cellular');        // observed facts in data
    expect(e['data'].containsKey('validated'), isFalse);   // null facts are not sent
    expect(e.containsKey('snapshot'), isFalse);
    expect(e.containsKey('observed'), isFalse);
  });

  group('WfNetMonitor', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      WfNetMonitor.resetForTest();
    });

    test('records transitions, coalesces a short blip, snapshot', () {
      fakeAsync((fa) {
        WfNetMonitor.feedForTest({'transport': 'wifi', 'validated': true, 'wifiLevel': 4, 'at': 'a', 'elapsedMs': 1});
        fa.flushMicrotasks();
        WfNetMonitor.feedForTest({'transport': 'cellular', 'validated': true, 'cellLevel': 3, 'at': 'b', 'elapsedMs': 2});
        fa.elapse(const Duration(seconds: 2));
        WfNetMonitor.feedForTest({'transport': 'wifi', 'validated': true, 'wifiLevel': 4, 'at': 'c', 'elapsedMs': 3});
        fa.elapse(const Duration(seconds: 10));
        WfNetMonitor.feedForTest({'transport': 'none', 'airplane': true, 'at': 'd', 'elapsedMs': 4});
        fa.elapse(const Duration(seconds: 10));
        List<Map<String, dynamic>>? q;
        WfNetMonitor.takeQueued().then((v) => q = v);
        fa.flushMicrotasks();
        expect(q!.map((e) => e['state']).toList(), ['wifi', 'internet_off']);
        expect(q!.map((e) => e['snapshot']).toList(), [true, null]);   // first state after start
        expect(q!.map((e) => e['seq']).toList(), [1, 2]);
        expect(WfNetMonitor.currentSnapshot()['state'], 'internet_off');
        expect(netOfflineLabel(), 'Airplane mode on');
      });
    });

    test('server failures → Work-Force not reachable, success clears', () {
      WfNetMonitor.feedForTest({'transport': 'wifi', 'validated': true, 'wifiLevel': 4, 'at': 'a'});
      WfNetMonitor.noteRequest(error: const SocketException('timeout'));
      WfNetMonitor.noteRequest(error: const SocketException('timeout'));
      expect(WfNetMonitor.view.value.label, 'Work-Force not reachable');
      expect(WfNetMonitor.currentSnapshot()['reason'], 'timeout');
      WfNetMonitor.noteRequest(status: 200);
      expect(WfNetMonitor.view.value.label, 'Wi-Fi');
      expect(netOnline(false), isTrue);
    });
  });
}
