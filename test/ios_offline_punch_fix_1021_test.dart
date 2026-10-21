// 21 Oct (iPhone 12, Airplane mode): the punch keeps the pre-clock-in check's fix — never 0,0
// just because the selfie took longer than 10 s.
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fresh_fix.dart';

Position fixAt(DateTime t, {double lat = 32.5015, double lng = 74.4981}) => Position(
      latitude: lat, longitude: lng, timestamp: t, accuracy: 12, altitude: 0, altitudeAccuracy: 0,
      heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0);

void main() {
  final now = DateTime(2026, 10, 21, 16, 51);
  tearDown(() => WfFreshFix.lastForTest = null);

  test('a check fix 40 s old is too old to be "fresh" but still good for the punch', () {
    final p = fixAt(now.subtract(const Duration(seconds: 40)));
    expect(WfFreshFix.isFresh(p, now), isFalse);
    expect(WfFreshFix.isUsableForPunch(p, now), isTrue);
  });
  test('up to 5 min counts, older does not', () {
    expect(WfFreshFix.isUsableForPunch(fixAt(now.subtract(const Duration(minutes: 5))), now), isTrue);
    expect(WfFreshFix.isUsableForPunch(fixAt(now.subtract(const Duration(minutes: 5, seconds: 1))), now), isFalse);
  });
  test('0,0 is never a punch position', () =>
      expect(WfFreshFix.isUsableForPunch(fixAt(now, lat: 0, lng: 0), now), isFalse));
  test('a fix stamped far in the future is refused', () =>
      expect(WfFreshFix.isUsableForPunch(fixAt(now.add(const Duration(minutes: 2))), now), isFalse));
  test('checkFix returns the check fix after the 10 s window, null when none', () {
    expect(WfFreshFix.checkFix(), isNull);
    final p = fixAt(DateTime.now().subtract(const Duration(seconds: 45)));
    WfFreshFix.lastForTest = p;
    expect(WfFreshFix.recent(), isNull);
    expect(WfFreshFix.checkFix()?.latitude, 32.5015);
  });
}
