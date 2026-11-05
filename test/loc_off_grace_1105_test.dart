// Owner 5 Nov: location services OFF = immediate automatic clock-out at the moment it went off.
// No grace period. An off-time left from an earlier session never dates a new clock-in's clock-out.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_loc_off_grace.dart';

void main() {
  final clockIn = DateTime(2026, 11, 5, 11, 2, 30);

  test('the moment Android reported it is the clock-out time', () {
    final off = clockIn.add(const Duration(seconds: 10)).millisecondsSinceEpoch;
    expect(locOffAt(off, clockIn, clockIn.add(const Duration(seconds: 11))), off);
  });
  test('no stamp → now', () {
    final now = clockIn.add(const Duration(minutes: 5));
    expect(locOffAt(null, clockIn, now), now.millisecondsSinceEpoch);
    expect(locOffAt(0, clockIn, now), now.millisecondsSinceEpoch);
  });
  test('an old stamp from an earlier session → never before the clock-in', () {
    final old = DateTime(2026, 11, 4, 17, 40).millisecondsSinceEpoch;
    expect(locOffAt(old, clockIn, clockIn.add(const Duration(seconds: 3))), clockIn.millisecondsSinceEpoch);
  });
  test('clock-in time unknown → the stamp', () {
    final s = DateTime(2026, 11, 5, 12).millisecondsSinceEpoch;
    expect(locOffAt(s, null, DateTime(2026, 11, 5, 12, 0, 1)), s);
  });
}
