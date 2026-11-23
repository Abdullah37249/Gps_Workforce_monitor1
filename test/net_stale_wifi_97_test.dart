// Build 97 (A16 23 Nov, offline round): Wi-Fi and mobile data switched off over USB. The app's
// NET_STATE at 13:50:13 carried transport "wifi", validated true, beside wifiEnabled false and
// mobileDataEnabled false (the lost Wi-Fi's details) — the pill said "Work-Force not reachable"
// for the whole offline time instead of "Mobile data off".
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // the facts from the A16's queued NET_STATE event
  NetFacts a16({String transport = 'wifi', bool? wifiEnabled = false, bool? data = false}) => NetFacts.fromMap({
        'transport': transport, 'validated': true, 'captive': false, 'airplane': false,
        'mobileDataEnabled': data, 'wifiEnabled': wifiEnabled, 'hasSim': true,
        'wifiRssi': -52, 'wifiLevel': 4, 'cellLevel': 4,
      });

  test('Wi-Fi switched off but the facts still name Wi-Fi: no network — "Mobile data off"', () {
    final s = classify(a16(), serverFailures: 3, serverReason: NetReason.dns);
    expect(s.kind, NetKind.internetOff);
    expect(s.label, 'Mobile data off');
  });

  test('Wi-Fi really on: unchanged (server failures still read as not reachable)', () {
    expect(classify(a16(wifiEnabled: true), serverFailures: 3, serverReason: NetReason.dns).kind, NetKind.serverUnreachable);
    expect(classify(a16(wifiEnabled: true)).kind, NetKind.wifi);
    // Wi-Fi state unknown (null): unchanged
    expect(classify(a16(wifiEnabled: null)).kind, NetKind.wifi);
  });

  test('mobile data the real network: unchanged', () {
    expect(classify(a16(transport: 'cellular', data: true)).kind, NetKind.mobile);
  });
}
