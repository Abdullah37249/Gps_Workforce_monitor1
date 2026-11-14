// Build 94: indoor GPS jitter (accuracy ~30 m) must not add up to kilometres; a real walk still counts in full.
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/live_distance.dart';

void main() {
  const lat0 = 31.5, lng0 = 74.3;
  double dLat(double m) => m / 111320.0;

  test('8 h indoors, fixes straying up to 50 m around one desk → almost nothing counted', () {
    final s = LiveDistanceState();
    final r = math.Random(7);
    for (var i = 0; i < 8 * 60; i++) {
      final ang = r.nextDouble() * 2 * math.pi, dist = r.nextDouble() * 50;
      addFix(s, DistanceFix(lat: lat0 + dLat(dist * math.sin(ang)), lng: lng0 + dLat(dist * math.cos(ang)),
          accuracyM: 30, speedMps: -1, atMs: i * 60000));
    }
    expect(s.countedM, lessThan(300));
  });

  test('a 2 km straight walk with 10 m accuracy is counted in full', () {
    final s = LiveDistanceState();
    for (var i = 0; i <= 100; i++) {
      addFix(s, DistanceFix(lat: lat0 + dLat(i * 20.0), lng: lng0, accuracyM: 10, speedMps: 1.4, atMs: i * 15000));
    }
    expect(s.countedM, closeTo(2000, 60));
  });
}
