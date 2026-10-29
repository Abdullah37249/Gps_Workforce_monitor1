import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_integrity.dart';

// D-173 (MOBILE_API §7.1): unknown checks are left out (null), never false; signatureOk and
// installer pass through only when the phone really knows them.
void main() {
  test('unknown mock is left out, a real answer is sent', () {
    expect(WfIntegrity.checksBody(null, mock: null).containsKey('mock'), isFalse);
    expect(WfIntegrity.checksBody(null, mock: false)['mock'], isFalse);
    expect(WfIntegrity.checksBody(null, mock: true)['mock'], isTrue);
  });

  test('signatureOk and installer are sent only when known', () {
    final b = WfIntegrity.checksBody({'signatureOk': true, 'installer': 'com.android.vending'});
    expect(b['signatureOk'], isTrue);
    expect(b['installer'], 'com.android.vending');
    expect(WfIntegrity.checksBody({'signatureOk': false})['signatureOk'], isFalse);
    final none = WfIntegrity.checksBody({'signatureOk': null, 'installer': null});
    expect(none.containsKey('signatureOk'), isFalse);
    expect(none.containsKey('installer'), isFalse);
    expect(WfIntegrity.checksBody({'installer': ''}).containsKey('installer'), isFalse);
  });
}
