import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/change_password_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('owner 21 Oct: a refused password shows the server field reason', () {
    final e = WfApiError(400, 'VALIDATION_FAILED', 'Some fields are invalid', fromServer: true, data: {
      'fields': [{'path': 'next', 'message': 'Use at least 10 characters'}],
    });
    expect(refusalReason(e)?.message, 'Use at least 10 characters');
    expect(refusalReason(const WfApiError(400, 'WRONG_PASSWORD', 'The current password is wrong', fromServer: true))?.message,
        'The current password is wrong');
    expect(refusalReason(const WfApiError(400, 'VALIDATION_FAILED', 'Some fields are invalid', fromServer: true)), isNull);
    expect(refusalReason(const WfApiError(500, 'X', 'boom')), isNull);
  });
}
