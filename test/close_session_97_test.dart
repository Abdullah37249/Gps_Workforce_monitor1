// Build 97 (iPhone 23 Nov): the app was reinstalled during an overtime session; after sign-in the
// recovery dialog "Your shift is still open" → "Clock out now" sent the clock-out with the time only.
// Prod stored it (19:07:21, reason app_data_cleared) with no location, battery or checks, while the
// clock-in 15 min earlier had a 6.4 m fix. The close now carries what any clock-out made now carries.
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const stamp = {'at': '2026-11-23T14:07:21.000Z', 'tz': 'Asia/Karachi', 'tzOffsetMin': 300};
  const checks = {'devOptions': false, 'root': false, 'emulator': false};

  test('a close made now carries the place, battery and checks, like any clock-out', () {
    final b = WfApi.closeBodyOf(
      clientRef: 'ref-1', sessionId: 'c9eef12d', stamp: stamp,
      fix: (lat: 32.5015, lng: 74.4981, acc: 6.4, mock: false, ageS: 1),
      battery: 100, checks: checks,
    );
    expect(b['location'], {'lat': 32.5015, 'lng': 74.4981, 'accuracyM': 6.4, 'mock': false, 'provider': 'fused', 'ageS': 1});
    expect(b['batteryPct'], 100);
    expect(b['checks'], checks);
    expect(b['offline'], false);
  });

  test('the same session, reason and repeat-safe clientRef as before', () {
    final b = WfApi.closeBodyOf(clientRef: 'ref-1', sessionId: 'c9eef12d', stamp: stamp, fix: null, battery: null, checks: const {});
    expect(b['clientRef'], 'ref-1');
    expect(b['sessionId'], 'c9eef12d');
    expect(b['reason'], 'app_data_cleared');
    expect(b['at'], '2026-11-23T14:07:21.000Z');
    expect(b['tz'], 'Asia/Karachi');
  });

  test('no position: location null (never 0,0), the rest still sent', () {
    final b = WfApi.closeBodyOf(clientRef: 'r', sessionId: 's', stamp: stamp, fix: null, battery: 54, checks: checks);
    expect(b.containsKey('location'), isTrue);
    expect(b['location'], isNull);
    expect(b['batteryPct'], 54);
    expect(b['checks'], checks);
  });

  test('a fix of this second keeps age 0; an unknown age sends none', () {
    final fresh = WfApi.closeBodyOf(clientRef: 'r', sessionId: 's', stamp: stamp,
        fix: (lat: 32.5, lng: 74.4, acc: 5.0, mock: null, ageS: 0), battery: null, checks: const {});
    expect((fresh['location'] as Map)['ageS'], 0);
    expect((fresh['location'] as Map)['mock'], isNull);   // D-173: the phone could not tell
    final unknown = WfApi.closeBodyOf(clientRef: 'r', sessionId: 's', stamp: stamp,
        fix: (lat: 32.5, lng: 74.4, acc: null, mock: false, ageS: null), battery: null, checks: const {});
    expect((unknown['location'] as Map).containsKey('ageS'), isFalse);
    expect((unknown['location'] as Map)['accuracyM'], isNull);
  });
}
