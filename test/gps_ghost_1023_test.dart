import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/gps_jump.dart';

void main() {
  test('a second coarse fix at the same far spot confirms real movement', () {
    expect(confirmsHeld(heldToFixM: 40, heldAccM: 72, fixAccM: 88, movedM: 780, secondsSinceLast: 60), isTrue);
  });
  test('a coarse fix far from the held one does not confirm it', () {
    expect(confirmsHeld(heldToFixM: 400, heldAccM: 72, fixAccM: 88, movedM: 780, secondsSinceLast: 60), isFalse);
  });
  test('an impossible speed never confirms', () {
    expect(confirmsHeld(heldToFixM: 10, heldAccM: 72, fixAccM: 88, movedM: 5000, secondsSinceLast: 30), isFalse);
  });
  test('ghost coordinates match at 6 decimals', () {
    expect(ghostKey(32.5024481, 74.5106229), ghostKey(32.502448, 74.510623));
  });
}
