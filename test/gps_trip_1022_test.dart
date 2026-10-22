import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/gps_jump.dart';

void main() {
  group('22 Oct trip: coarse ghost jumps', () {
    test('parked ghost (780 m, ±73 m, no speed) after a ±20 m point is held', () {
      expect(suspectJump(lastAccM: 20, fixAccM: 72.9, speed: 0, movedM: 780), isTrue);
    });
    test('a real GPS move (speed) or a precise fix is never held', () {
      expect(suspectJump(lastAccM: 20, fixAccM: 72.9, speed: 4.1, movedM: 780), isFalse);
      expect(suspectJump(lastAccM: 20, fixAccM: 20, speed: 0, movedM: 780), isFalse);
    });
    test('nothing held when the last point was itself coarse or unknown', () {
      expect(suspectJump(lastAccM: 60, fixAccM: 90, speed: 0, movedM: 300), isFalse);
      expect(suspectJump(lastAccM: null, fixAccM: 90, speed: 0, movedM: 300), isFalse);
    });
    test('a jump inside its own accuracy is not a jump', () {
      expect(suspectJump(lastAccM: 20, fixAccM: 90, speed: 0, movedM: 60), isFalse);
    });
    test('back at the last point = ghost; far away = real movement', () {
      expect(backAtLast(movedM: 3, lastAccM: 20, fixAccM: 20, minDistM: 10), isTrue);
      expect(backAtLast(movedM: 300, lastAccM: 20, fixAccM: 60, minDistM: 10), isFalse);
    });
  });
}
