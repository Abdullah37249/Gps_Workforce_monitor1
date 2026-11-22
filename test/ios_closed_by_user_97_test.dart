// Build 97 (D-186 full, MOBILE_API §38): iPhone force-quit → APP_CLOSED_BY_USER at the next open.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart';

void main() {
  test('swiped away → APP_CLOSED_BY_USER {platform ios, stoppedFromMs, stoppedToMs} at the open', () {
    final e = DeviceFactClassifier().feed({
      'kind': 'ios_closed_by_user', 'at': '2026-11-23T09:00:00Z', 'source': 'os_callback',
      'stoppedFromMs': 1763884800000, 'stoppedToMs': 1763888400000,
    }).single;
    expect(e.type, 'APP_CLOSED_BY_USER');
    expect(e.at, '2026-11-23T09:00:00Z');
    expect(e.data['platform'], 'ios');
    expect(e.data['stoppedFromMs'], 1763884800000);
    expect(e.data['stoppedToMs'], 1763888400000);
    expect(kDeviceEventTypes, contains('APP_CLOSED_BY_USER'));
  });
}
