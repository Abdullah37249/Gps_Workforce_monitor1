// Server 1.15.1 (§20.2 shop visibility): the refusal for a shop outside my list in plain words.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';

void main() {
  test('SHOP_NOT_IN_YOUR_LIST says what to do, never the raw code', () {
    final t = WfErrors.text(const WfApiError(403, WfFieldOps.shopNotInList,
        'This shop is not in your shop list. Refresh your shops and try again.'));
    expect(t, contains('not in your shop list'));
    expect(t, isNot(contains('SHOP_NOT')));
  });
}
