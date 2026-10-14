// Run 2 (2026-10-14) fixes: health body, event envelope defaults, chain kept only on success.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_event_chain.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_health.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_consent.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('F4: /device/health body carries clientRef and at', () {
    final b = healthReportBody('ref-1', DateTime.utc(2026, 10, 14, 12), [{'key': 'gps', 'ok': true}]);
    expect(b['clientRef'], 'ref-1');
    expect(b['at'], '2026-10-14T12:00:00.000Z');
    expect((b['checks'] as List).length, 1);
  });

  test('F54/F65: defaults fill source, confidence, bootId and never replace', () {
    expect(WfApi.eventDefaults({'type': 'BREAK_START'}, 'b56'), {'source': 'user', 'confidence': 'verified', 'bootId': 'b56'});
    expect(WfApi.eventDefaults({'type': 'GPS_FRAUD'}, null), {'source': 'poll', 'confidence': 'estimated'});
    expect(WfApi.eventDefaults({'type': 'NET_STATE', 'source': 'inferred', 'confidence': 'estimated', 'bootId': 'x'}, 'b56'), isEmpty);
  });

  test('F50: a failed send gives its seq back; a later send continues the chain without a hole', () async {
    SharedPreferences.setMockInitialValues({});
    final a = <String, dynamic>{'clientRef': 'a', 'type': 'X', 'at': '2026-10-14T07:51:02.120Z', 'data': {}};
    await WfEventChain.linkAndSend<bool>([a], () async => false, (v) => v);   // not taken
    expect((a['chain'] as Map)['seq'], 1);
    final b = <String, dynamic>{'clientRef': 'b', 'type': 'X', 'at': '2026-10-14T07:51:03.120Z', 'data': {}};
    await WfEventChain.linkAndSend<bool>([b], () async => true, (v) => v);    // taken
    expect((b['chain'] as Map)['seq'], 1, reason: 'seq 1 was given back');
    expect((b['chain'] as Map)['prevHash'], WfEventChain.zeroHash);
    final again = <String, dynamic>{'clientRef': 'b', 'type': 'X', 'at': '2026-10-14T07:51:03.120Z', 'data': {}};
    await WfEventChain.linkAndSend<bool>([again], () async => true, (v) => v);
    expect(again['chain'], b['chain'], reason: 're-send keeps its first link');
  });

  test('F50: a send that throws keeps nothing', () async {
    SharedPreferences.setMockInitialValues({});
    final a = <String, dynamic>{'clientRef': 'a', 'type': 'X', 'at': '2026-10-14T07:51:02.120Z', 'data': {}};
    await expectLater(WfEventChain.linkAndSend<bool>([a], () async => throw Exception('offline'), (v) => v), throwsException);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(WfEventChain.kHead), isNull);
  });

  test('F7: a new notice version after an earlier acceptance keeps recording; decline stops it', () async {
    SharedPreferences.setMockInitialValues({WfConsent.kAcceptedAt: '2026-10-09T05:44:57Z'});
    final prefs = await SharedPreferences.getInstance();
    await WfConsent.markRequired(prefs);
    expect(WfConsent.allowed(prefs), isTrue);
    expect(prefs.getString(WfConsent.kSince), isNull, reason: 'no purge window');
    await WfConsent.markRequired(prefs, true);
    expect(WfConsent.allowed(prefs), isFalse);
  });

  test('F7: first consent still stops recording', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await WfConsent.markRequired(prefs);
    expect(WfConsent.allowed(prefs), isFalse);
  });
}
