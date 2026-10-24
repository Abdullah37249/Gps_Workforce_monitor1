import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_trail.dart';
import 'package:GPS_Workforce_Monitor/Screens/live_location_screen.dart';

void main() {
  test('a new clock-in starts a fresh trail', () {
    var r = WfShiftTrail.add(null, 'A', 31.5, 74.3, 1000);
    r = WfShiftTrail.add(r, 'A', 31.501, 74.3, 2000);
    expect(WfShiftTrail.parse(r, 'A').length, 2);
    r = WfShiftTrail.add(r, 'B', 31.6, 74.4, 3000);
    expect(WfShiftTrail.parse(r, 'B').length, 1);
    expect(WfShiftTrail.parse(r, 'A'), isEmpty);
  });
  test('older fixes ignored and the size is capped', () {
    var r = WfShiftTrail.add(null, 'A', 31.5, 74.3, 5000);
    r = WfShiftTrail.add(r, 'A', 31.6, 74.3, 4000);
    expect(WfShiftTrail.parse(r, 'A').length, 1);
    for (var i = 0; i < WfShiftTrail.maxPoints + 10; i++) { r = WfShiftTrail.add(r, 'A', 31.5, 74.3, 6000 + i); }
    expect(WfShiftTrail.parse(r, 'A').length, WfShiftTrail.maxPoints);
  });
  test('bad data gives an empty trail', () {
    expect(WfShiftTrail.parse({'clockIn': 'A', 'p': 'x'}, 'A'), isEmpty);
    expect(WfShiftTrail.parse({'clockIn': 'A', 'p': [[1, 'a', 3]]}, 'A'), isEmpty);
  });
  test('distance text', () {
    final t = [const TrailPoint(31.5, 74.3, 0), const TrailPoint(31.51, 74.3, 1)];
    expect(trailMetres(t), closeTo(1112, 5));
    expect(trailDistanceText(850), '850 m');
    expect(trailDistanceText(12400), '12.4 km');
  });
}
