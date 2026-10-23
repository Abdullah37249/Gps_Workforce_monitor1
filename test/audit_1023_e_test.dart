// Audit 23 Oct (F8-03, F1-03, F7-02, F4-05): pure helpers behind the screen fixes.
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:GPS_Workforce_Monitor/Screens/side_drawer_screens/attendance_report.dart';
import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_summary_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/navigation_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reviews.dart';

void main() {
  group('attendanceIsoDay (F8-03)', () {
    test('every stored shape gives the same day', () {
      expect(attendanceIsoDay('2026-10-17'), '2026-10-17');
      expect(attendanceIsoDay('2026-10-17T08:30:00'), '2026-10-17');
      expect(attendanceIsoDay('17-Oct-2026'), '2026-10-17');
      expect(attendanceIsoDay('10/17/2026'), '2026-10-17');
    });
    test('unknown is null', () {
      expect(attendanceIsoDay(null), isNull);
      expect(attendanceIsoDay(''), isNull);
      expect(attendanceIsoDay('—'), isNull);
      expect(attendanceIsoDay('yesterday'), isNull);
    });
  });

  group('foNum (F1-03)', () {
    test('num and numeric strings', () {
      expect(foNum(3), 3);
      expect(foNum(2.5), 2.5);
      expect(foNum('7'), 7);
      expect(foNum(' 4.5 '), 4.5);
    });
    test('anything else is null, never a crash', () {
      expect(foNum(null), isNull);
      expect(foNum('abc'), isNull);
      expect(foNum(const {'a': 1}), isNull);
      expect(foNum(true), isNull);
    });
  });

  group('navigation (F7-02)', () {
    test('0,0 and out-of-range are not coordinates', () {
      expect(navHasCoords(const LatLng(0, 0)), isFalse);
      expect(navHasCoords(const LatLng(31.5, 74.3)), isTrue);
    });
    test('a destination without coordinates does not block completion', () {
      expect(navRouteCompleted(hasDest: false, destReached: false, stopsVisited: 2, totalStops: 2), isTrue);
      expect(navRouteCompleted(hasDest: true, destReached: false, stopsVisited: 2, totalStops: 2), isFalse);
      expect(navRouteCompleted(hasDest: true, destReached: true, stopsVisited: 1, totalStops: 2), isFalse);
      expect(navRouteCompleted(hasDest: false, destReached: false, stopsVisited: 0, totalStops: 0), isFalse);
    });
  });

  test('goalKey: a goal without goal_no is stored and checked under one key (F4-05)', () {
    expect(WfReviews.goalKey(null), 0);
    expect(WfReviews.goalKey(3), 3);
    final missing = WfReviews.missingScores(
      goals: [{'title': 'G'}], competencies: const [],
      goalScores: {WfReviews.goalKey(null): 3}, competencyScores: const {}, scale: 5);
    expect(missing, isEmpty);
  });
}
