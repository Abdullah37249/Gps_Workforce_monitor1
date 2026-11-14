// Build 94: heartbeat backgroundAllowed for the Command Center phone-health panel.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('battery optimisation on → not allowed', () => expect(WfApi.backgroundAllowedOf(true, false), isFalse));
  test('background restricted → not allowed', () => expect(WfApi.backgroundAllowedOf(false, true), isFalse));
  test('both clear → allowed', () => expect(WfApi.backgroundAllowedOf(false, false), isTrue));
  test('one unknown, other clear → allowed', () => expect(WfApi.backgroundAllowedOf(false, null), isTrue));
  test('nothing readable → unknown', () => expect(WfApi.backgroundAllowedOf(null, null), isNull));
}
