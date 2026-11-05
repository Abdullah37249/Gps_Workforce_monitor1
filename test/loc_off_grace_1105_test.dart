// Prod 5 Nov (PLAYB1 EMP-0011): location_off clock-out 12 s after the clock-in — an off-time left
// from an earlier session. Every session gets its full 2-minute grace from the clock-in.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_loc_off_grace.dart';

void main() {
  final clockIn = DateTime(2026, 11, 5, 11, 2, 30);
  final old = DateTime(2026, 11, 4, 17, 40).millisecondsSinceEpoch;   // yesterday's off-time

  test('PLAYB1 case: an old off-time starts the grace at the clock-in, not before', () {
    final now = clockIn.add(const Duration(seconds: 12));
    final start = locOffGraceStart(old, clockIn, now);
    expect(start, clockIn.millisecondsSinceEpoch);
    expect(locOffGraceOver(start, now), isFalse);
    expect(locOffGraceOver(start, clockIn.add(const Duration(minutes: 2))), isTrue);
  });
  test('location off after the clock-in → the grace starts when it went off', () {
    final off = clockIn.add(const Duration(minutes: 30)).millisecondsSinceEpoch;
    expect(locOffGraceStart(off, clockIn, DateTime.fromMillisecondsSinceEpoch(off + 50000)), off);
  });
  test('nothing saved → now (never before the clock-in)', () {
    final now = clockIn.add(const Duration(seconds: 5));
    expect(locOffGraceStart(null, clockIn, now), now.millisecondsSinceEpoch);
    expect(locOffGraceStart(0, clockIn, now), now.millisecondsSinceEpoch);
  });
  test('clock-in time unknown → the old rule', () {
    expect(locOffGraceStart(old, null, DateTime.now()), old);
  });
}
