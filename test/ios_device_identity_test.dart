import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/device_info_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_integrity.dart';

void main() {
  test('os name per platform', () {
    expect(DeviceInfoService.osName(ios: true), 'ios');
    expect(DeviceInfoService.osName(ios: false), 'android');
  });
  test('iOS fields: IDFV as deviceId, no android sdk', () {
    final f = DeviceInfoService.iosFields(model: 'iPhone17,1', osVersion: '26.5.2', isPhysicalDevice: true, identifierForVendor: ' ABCD-1234 ');
    expect(f['osVersion'], '26.5.2');
    expect(f['deviceId'], 'ABCD-1234');
    expect(f['androidSdk'], isNull);
    expect(DeviceInfoService.iosFields(model: 'x', osVersion: '1', isPhysicalDevice: true).containsKey('deviceId'), isFalse);
  });
  test('iOS integrity: simulator = emulator, jailbreak = root, no clone', () {
    final a = WfIntegrity.iosAnswer(isPhysicalDevice: false, jailbreakSignals: ['/var/jb']);
    final c = WfIntegrity.checksBody(a);
    expect(c['root'], true);
    expect(c['emulator'], true);
    expect(c.containsKey('clone'), isFalse);
    expect(c.containsKey('androidSdk'), isFalse);
    expect(WfIntegrity.checksBody(WfIntegrity.iosAnswer(isPhysicalDevice: true, jailbreakSignals: [])), {'root': false, 'emulator': false});
  });
}
