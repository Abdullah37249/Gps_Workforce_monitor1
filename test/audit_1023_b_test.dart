import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/shift_start_window.dart';

void main() {
  group('Audit 23 Oct (F3-01) shift start window', () {
    test('22:00 shift at 01:00 → shift already started, allowed', () {
      final now = DateTime(2026, 10, 23, 1, 0);
      expect(minutesUntilNearestShiftStart(now, 22, 0), -180);
      expect(isTooEarlyForShift(now, 22, 0, 30), isFalse);
    });
    test('22:00 shift at 21:20 with 30 min → too early', () {
      expect(isTooEarlyForShift(DateTime(2026, 10, 23, 21, 20), 22, 0, 30), isTrue);
    });
    test('22:00 shift at 21:40 with 30 min → allowed', () {
      expect(isTooEarlyForShift(DateTime(2026, 10, 23, 21, 40), 22, 0, 30), isFalse);
    });
    test('06:00 shift at 23:00 previous day → too early', () {
      final now = DateTime(2026, 10, 22, 23, 0);
      expect(minutesUntilNearestShiftStart(now, 6, 0), 420);
      expect(isTooEarlyForShift(now, 6, 0, 30), isTrue);
    });
    test('06:00 shift at 05:40 → allowed', () {
      expect(isTooEarlyForShift(DateTime(2026, 10, 23, 5, 40), 6, 0, 30), isFalse);
    });
    test('09:00 shift: 08:00 too early, 08:45 allowed, 10:00 allowed', () {
      expect(isTooEarlyForShift(DateTime(2026, 10, 23, 8, 0), 9, 0, 30), isTrue);
      expect(isTooEarlyForShift(DateTime(2026, 10, 23, 8, 45), 9, 0, 30), isFalse);
      expect(isTooEarlyForShift(DateTime(2026, 10, 23, 10, 0), 9, 0, 30), isFalse);
    });
    test('month boundary wrap', () {
      expect(minutesUntilNearestShiftStart(DateTime(2026, 10, 31, 23, 30), 0, 15), 45);
    });
  });
}
