// v10.12 (P2 distance): live distance estimate rules.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/live_distance.dart';

// ~111.2 m per 0.001 degree of latitude
DistanceFix f(double dLat, int sec, {double acc = 5, double spd = -1, bool mock = false}) =>
    DistanceFix(lat: 31.0 + dLat, lng: 74.0, accuracyM: acc, atMs: sec * 1000, speedMps: spd, mock: mock);

void main() {
  test('normal steps are counted', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0)); addFix(s, f(0.001, 30)); addFix(s, f(0.002, 60));
    expect(s.countedM, closeTo(222.4, 1));
  });
  test('poor accuracy and mock fixes are not counted', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0)); addFix(s, f(0.001, 30, acc: 60)); addFix(s, f(0.001, 30, mock: true));
    expect(s.countedM, 0);
    expect(s.anchor!.atMs, 0);
  });
  test('drift under max(accuracy, 10 m) is skipped and anchor stays', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0, acc: 30)); addFix(s, f(0.0002, 30, acc: 10)); // 22 m < 30 m
    expect(s.countedM, 0); expect(s.driftSkipped, 1); expect(s.anchor!.atMs, 0);
  });
  test('a single spike is excluded and the anchor stays on the last good point', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0)); addFix(s, f(0.05, 30)); // 5.5 km in 30 s
    addFix(s, f(0.001, 60));
    expect(s.jumpsExcluded, 1);
    expect(s.countedM, closeTo(111.2, 1));
    expect(s.uncertainM, 0);
  });
  test('a confirmed jump re-anchors as uncertain distance', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0)); addFix(s, f(0.05, 30)); addFix(s, f(0.0505, 60));
    expect(s.jumpsExcluded, 1);
    expect(s.countedM, 0);
    expect(s.uncertainM, closeTo(5615, 10));
    expect(s.anchor!.atMs, 60000);
  });
  test('faster than 3x reported speed + 15 m/s is a jump', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0)); addFix(s, f(0.006, 30, spd: 1)); // 22 m/s > 18
    expect(s.jumpsExcluded, 1); expect(s.countedM, 0);
  });
  test('gap over 5 minutes is uncertain, kept apart', () {
    final s = LiveDistanceState();
    addFix(s, f(0, 0)); addFix(s, f(0.01, 400));
    expect(s.countedM, 0); expect(s.uncertainM, closeTo(1112, 2));
  });
  test('state round-trips and legacy shape loads', () {
    final s = LiveDistanceState(countedM: 5, uncertainM: 3, jumpsExcluded: 2, driftSkipped: 1, anchor: f(0, 0));
    final r = LiveDistanceState.fromJson(s.toJson());
    expect([r.countedM, r.uncertainM, r.jumpsExcluded, r.driftSkipped], [5, 3, 2, 1]);
    final l = LiveDistanceState.fromJson({'m': 7, 'lat': 31.0, 'lng': 74.0, 'atMs': 1});
    expect(l.countedM, 7); expect(l.anchor!.atMs, 1);
  });
  test('reliability line', () {
    expect(distanceReliabilityLine(jumpsExcluded: 2, uncertainM: 400), 'Estimated from GPS · 2 jumps excluded · 0.4 km uncertain');
    expect(distanceReliabilityLine(jumpsExcluded: 0, uncertainM: 0), 'Estimated from GPS');
  });
}
