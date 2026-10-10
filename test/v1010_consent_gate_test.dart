import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

// Work-Force finding #2: while consent is outstanding only the consent calls go out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('consent-free paths', () {
    expect(WfApi.consentFreePath('/consent'), isTrue);
    expect(WfApi.consentFreePath('/consent/shown'), isTrue);
    expect(WfApi.consentFreePath('/auth/password'), isTrue);
    expect(WfApi.consentFreePath('/auth/sign-out'), isTrue);
    expect(WfApi.consentFreePath('/config'), isFalse);
    expect(WfApi.consentFreePath('/config?x=1'), isFalse);
    expect(WfApi.consentFreePath('/attendance/verify'), isFalse);
    expect(WfApi.consentFreePath('/events'), isFalse);
    expect(WfApi.consentFreePath('/consentx'), isFalse);
  });

  test('blocked calls get a local 409 hold, without the network', () async {
    SharedPreferences.setMockInitialValues({'wf_consent_required': true});
    final cfg = await WfApi.get('/config');
    expect(cfg.statusCode, 409);
    expect(cfg.body, contains('"local":true'));
    final v = await WfApi.post('/attendance/verify', {'refs': ['a']});
    expect(v.statusCode, 409);
    expect(WfApi.codeOf(v.body), 'CONSENT_REQUIRED');
    expect(WfApi.isHold(v.statusCode, WfApi.codeOf(v.body)), isTrue);   // queues keep their records
  });

  test('uploads wait while consent is outstanding', () async {
    SharedPreferences.setMockInitialValues({'wf_consent_required': true});
    expect(() => WfSelf.uploadDocument(Uint8List(4), kind: 'expense_receipt', fileName: 'r.jpg'),
        throwsA(isA<WfApiError>().having((e) => e.code, 'code', 'CONSENT_REQUIRED')));
  });
}
