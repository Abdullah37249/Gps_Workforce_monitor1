import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart';

Map f(String kind, Map extra, {String at = '2026-10-24T06:00:00Z'}) =>
    {'kind': kind, 'at': at, 'elapsedMs': 1000, 'source': 'os_callback', ...extra};

void main() {
  test('iOS: Always → While Using gives a permission change and BACKGROUND_LOCATION off', () {
    final e = DeviceFactClassifier().feed(f('permission', {'fine': true, 'coarse': true, 'background': false, 'prev': 'true|true|true'}));
    expect(e.map((x) => x.type), ['LOCATION_PERMISSION_CHANGED', 'BACKGROUND_LOCATION']);
    expect(e.last.data['granted'], false);
  });
  test('iOS: Precise Location off gives LOCATION_ACCURACY', () {
    final e = DeviceFactClassifier().feed(f('permission', {'fine': false, 'coarse': true, 'background': true, 'prev': 'true|true|true'}));
    expect(e.map((x) => x.type), contains('LOCATION_ACCURACY'));
  });
  test('iOS: Location Services off is sent at once, then closed when back on', () {
    final c = DeviceFactClassifier();
    final start = c.feed(f('location_mode', {'enabled': false})).single;
    expect(start.type, 'LOCATION_SERVICES_OFF');
    expect(start.data['phase'], 'start');
    final e = c.feed(f('location_mode', {'enabled': true}, at: '2026-10-24T06:05:00Z')).single;
    expect(e.type, 'LOCATION_SERVICES_OFF');
    expect(e.endedAt, '2026-10-24T06:05:00Z');
  });
  test('iOS: a new boot id gives PHONE_REBOOT', () {
    final e = DeviceFactClassifier().feed(f('process_start', {'bootId': '200', 'prevBootId': '100', 'bootAt': '2026-10-24T05:58:00Z'}));
    expect(e.map((x) => x.type), contains('PHONE_REBOOT'));
  });
  test('iOS: Background App Refresh off', () {
    final e = DeviceFactClassifier().feed(f('ios_bg_refresh', {'status': 'denied'})).single;
    expect(e.type, 'BATTERY_MODE');
    expect(e.data['backgroundRefresh'], 'denied');
  });
}
