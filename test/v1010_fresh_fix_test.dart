// v10.10 (audit S1): a punch is judged on a fresh fix only — never a stale or 0,0 position.
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fresh_fix.dart';

Position fixAt(DateTime t, {double lat = 24.86, double lng = 67.0}) => Position(
      latitude: lat, longitude: lng, timestamp: t, accuracy: 8, altitude: 0, altitudeAccuracy: 0,
      heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0);

void main() {
  final now = DateTime(2026, 10, 5, 9, 0, 30);
  test('a fix up to 10 s old counts', () => expect(WfFreshFix.isFresh(fixAt(now.subtract(const Duration(seconds: 10))), now), isTrue));
  test('an older fix does not', () => expect(WfFreshFix.isFresh(fixAt(now.subtract(const Duration(seconds: 11))), now), isFalse));
  test('0,0 is never a position', () => expect(WfFreshFix.isFresh(fixAt(now, lat: 0, lng: 0), now), isFalse));
}
