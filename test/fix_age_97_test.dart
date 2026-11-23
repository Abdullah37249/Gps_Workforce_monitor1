// Build 97 (23 Nov phone test, offline clock-in #13): the record's own fix (taken at the punch, not
// the device check's) kept its accuracy but no age; the server stored location_age_s NULL.
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Geo extends GeolocatorPlatform with MockPlatformInterfaceMixin {
  Position? last;
  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async => last;
}

Position _pos(double lat, double lng, DateTime at, {double acc = 11.6}) => Position(
      latitude: lat, longitude: lng, timestamp: at, accuracy: acc, altitude: 0, altitudeAccuracy: 0,
      heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0, isMocked: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Geo geo;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    geo = _Geo();
    GeolocatorPlatform.instance = geo;
  });

  test('the record\'s own fix (no device-check fix): accuracy AND age are kept', () async {
    geo.last = _pos(32.5014164, 74.4978719, DateTime.now().subtract(const Duration(seconds: 3)));
    await WfEvidence.rememberFixNow('in|X', 32.5014164, 74.4978719);
    expect((await WfEvidence.recallFix('in|X'))?['accuracy'], closeTo(11.6, 0.01));
    expect(await WfEvidence.recallFixAge('in|X'), inInclusiveRange(3, 4));
  });

  test('the phone\'s last fix is another place: no age (never another fix\'s age)', () async {
    geo.last = _pos(32.6, 74.4978719, DateTime.now().subtract(const Duration(seconds: 3)));
    await WfEvidence.rememberFixNow('in|Y', 32.5014164, 74.4978719);
    expect(await WfEvidence.recallFixAge('in|Y'), isNull);
  });
}
