import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';

// 26 Oct schema audit: what 8.6.0 sent that the server refused.
void main() {
  group('amountWire', () {
    test('a trailing or leading dot is fixed', () {
      expect(WfApi.amountWire('500.'), '500');
      expect(WfApi.amountWire('.5'), '0.5');
      expect(WfApi.amountWire(' 12.50 '), '12.50');
    });
    test('no digit is no amount', () {
      expect(WfApi.amountWire('.'), isNull);
      expect(WfApi.amountWire(''), isNull);
      expect(WfApi.amountWire(null), isNull);
    });
  });

  test('a refused upload leaves no null inside a file-id list', () {
    expect(dropNullsInLists({'photoFileIds': ['a', null], 'selfieFileId': null, 'lines': [{'x': [null]}]}),
        {'photoFileIds': ['a'], 'selfieFileId': null, 'lines': [{'x': []}]});
  });
}
