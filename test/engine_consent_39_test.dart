import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_engine.dart';

void main() {
  test('nothing asked → no engineConsent field', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await WfEngine.consentFields(), isEmpty);
  });
  test('asked and refused → sent with granted false, cleared at clock-out', () async {
    SharedPreferences.setMockInitialValues({});
    await WfEngine.rememberConsent(false, DateTime.utc(2026, 11, 14, 10));
    final f = await WfEngine.consentFields();
    expect(f['engineConsent'], {'asked': true, 'granted': false, 'at': '2026-11-14T10:00:00.000Z'});
    await WfEngine.clearAtClockOut();
    expect(await WfEngine.consentFields(), isEmpty);
  });
}
