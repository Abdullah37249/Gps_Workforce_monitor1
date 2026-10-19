// 16 Oct: server answers are shown in plain words — never "Cannot GET /api/…".
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  test('missing route', () {
    expect(errorText(WfApiError(404, 'NOT_FOUND', 'Cannot GET /api/v1/mobile/timekeeper/pay')), 'Not available yet — try again later.');
  });
  test('a real 404 keeps the server message', () {
    expect(errorText(WfApiError(404, 'NOT_FOUND', 'Photo not found')), 'Photo not found');
  });
  test('5xx without a message', () {
    expect(errorText(WfApiError(502, '', '')), startsWith('Something went wrong. Please try again or contact support. Reference ID: ERR-'));   // owner 19 Oct, errors
  });
}
