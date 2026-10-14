// v10.12 (MOBILE_API §9.7): the event chain hash matches the server's worked example.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_event_chain.dart';

void main() {
  const h1 = 'e336c3a2a663c180d8053cdf33f64648d8cfa8bd71afd287b094d63de6f654fb';
  const h2 = '671401ae77b93fdaf743af8199bd1a0867b464bcd2967d05b1253fa3fd6c0a33';
  final d1 = {'byEmployee': true, 'ssid': null, 'z': 1, 'a': 'x'};

  test('canonical JSON matches the server', () {
    expect(
        WfEventChain.canonical({
          'clientRef': '7f1c2a9e-3b4d-4c5e-8f60-1a2b3c4d5e6f',
          'type': 'WIFI_TURNED_OFF',
          'at': '2026-10-14T07:51:02.120Z',
          'data': d1,
          'seq': 1,
          'prevHash': WfEventChain.zeroHash,
        }),
        '{"at":"2026-10-14T07:51:02.120Z","clientRef":"7f1c2a9e-3b4d-4c5e-8f60-1a2b3c4d5e6f",'
        '"data":{"a":"x","byEmployee":true,"ssid":null,"z":1},'
        '"prevHash":"0000000000000000000000000000000000000000000000000000000000000000","seq":1,"type":"WIFI_TURNED_OFF"}');
  });

  test('worked example hashes', () {
    expect(
        WfEventChain.hashOf(
            clientRef: '7f1c2a9e-3b4d-4c5e-8f60-1a2b3c4d5e6f', type: 'WIFI_TURNED_OFF',
            at: '2026-10-14T07:51:02.120Z', data: d1, seq: 1, prevHash: WfEventChain.zeroHash),
        h1);
    expect(
        WfEventChain.hashOf(
            clientRef: '8a2d3b0f-4c5e-4d6f-9a71-2b3c4d5e6f70', type: 'AIRPLANE_MODE',
            at: '2026-10-14T07:52:10.000Z', data: {'on': true}, seq: 2, prevHash: h1),
        h2);
  });

  test('at is written like toISOString; whole doubles like JSON.stringify', () {
    expect(WfEventChain.jsIso('2026-10-14T07:51:02.120456Z'), '2026-10-14T07:51:02.120Z');
    expect(WfEventChain.jsIso('2026-10-14T12:52:10+05:00'), '2026-10-14T07:52:10.000Z');
    expect(WfEventChain.canonical({'b': 5.0, 'a': [1.5, 2]}), '{"a":[1.5,2],"b":5}');
  });

  test('links: seq counts up, prevHash follows, a re-send gets the same link', () async {
    SharedPreferences.setMockInitialValues({});
    final a = await WfEventChain.linkFor(
        clientRef: '7f1c2a9e-3b4d-4c5e-8f60-1a2b3c4d5e6f', type: 'WIFI_TURNED_OFF',
        atIso: '2026-10-14T07:51:02.120Z', data: d1);
    final b = await WfEventChain.linkFor(
        clientRef: '8a2d3b0f-4c5e-4d6f-9a71-2b3c4d5e6f70', type: 'AIRPLANE_MODE',
        atIso: '2026-10-14T07:52:10.000Z', data: {'on': true});
    expect(a, {'seq': 1, 'prevHash': WfEventChain.zeroHash, 'hash': h1});
    expect(b, {'seq': 2, 'prevHash': h1, 'hash': h2});
    final again = await WfEventChain.linkFor(
        clientRef: '7f1c2a9e-3b4d-4c5e-8f60-1a2b3c4d5e6f', type: 'WIFI_TURNED_OFF',
        atIso: '2026-10-14T07:51:02.120Z', data: d1);
    expect(again, a);
  });
}
