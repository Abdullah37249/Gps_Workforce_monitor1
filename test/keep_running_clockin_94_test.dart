import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/keep_running_guide.dart';

void main() {
  test('vivo, not done, app held back, not asked → shown', () =>
      expect(keepRunningAtClockIn(aggressive: true, done: false, backgroundAllowed: false, asked: false), isTrue));
  test('already asked once at clock-in → not again', () =>
      expect(keepRunningAtClockIn(aggressive: true, done: false, backgroundAllowed: false, asked: true), isFalse));
  test('background allowed or unknown → not shown', () {
    expect(keepRunningAtClockIn(aggressive: true, done: false, backgroundAllowed: true, asked: false), isFalse);
    expect(keepRunningAtClockIn(aggressive: true, done: false, backgroundAllowed: null, asked: false), isFalse);
  });
  test('Pixel / marked done → not shown', () {
    expect(keepRunningAtClockIn(aggressive: false, done: false, backgroundAllowed: false, asked: false), isFalse);
    expect(keepRunningAtClockIn(aggressive: true, done: true, backgroundAllowed: false, asked: false), isFalse);
  });
}
