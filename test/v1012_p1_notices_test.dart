// v10.12 (P1 notices): the per-company kill switch for the live tracking notices.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_policy.dart';

void main() {
  test('trackingNotices defaults to on', () {
    expect(WfPolicy.trackingNoticesOf(null), isTrue);
    expect(WfPolicy.trackingNoticesOf({}), isTrue);
    expect(WfPolicy.trackingNoticesOf({'flags': {'trackingNotices': 'no'}}), isTrue);
  });
  test('only a real false turns it off; read from flags only (server contract, 15 Oct)', () {
    expect(WfPolicy.trackingNoticesOf({'flags': {'trackingNotices': false}}), isFalse);
    expect(WfPolicy.trackingNoticesOf({'features': {'trackingNotices': false}}), isTrue);   // features.* is not sent by the server
    expect(WfPolicy.trackingNoticesOf({'flags': {'trackingNotices': true}}), isTrue);
  });
  test('independent of reliabilityV1', () {
    final cfg = {'flags': {'reliabilityV1': false}};
    expect(WfPolicy.trackingNoticesOf(cfg), isTrue);
  });
  test('reload writes the switch for the native side', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await WfPolicy.reload();
    final p = await SharedPreferences.getInstance();
    expect(p.getBool(WfPolicy.kTrackingNoticesPref), isNotNull);
  });
}
