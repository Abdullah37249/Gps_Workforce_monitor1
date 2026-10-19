import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('409 PASSWORD_CHANGE_REQUIRED is held, not refused', () {
    expect(WfApi.isHold(409, 'PASSWORD_CHANGE_REQUIRED'), isTrue);
    expect(WfApi.outcomeOf(409, '{"code":"PASSWORD_CHANGE_REQUIRED"}'), 'keep');
    expect(WfApi.outcomeOf(409, '{"code":"OTHER"}'), 'refused');
  });
}
