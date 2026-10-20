import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_location_settings.dart';

void main() {
  test('no Wi-Fi on Android skips the fused client (no Google settings prompt)', () {
    expect(WfLocationSettings.useLocationManager(android: true, net: [ConnectivityResult.mobile]), isTrue);
    expect(WfLocationSettings.useLocationManager(android: true, net: [ConnectivityResult.none]), isTrue);
    expect(WfLocationSettings.useLocationManager(android: true, net: [ConnectivityResult.wifi]), isFalse);
    expect(WfLocationSettings.useLocationManager(android: false, net: [ConnectivityResult.none]), isFalse);
  });
}
