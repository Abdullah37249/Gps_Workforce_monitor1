// Build 94: the clock-in crash (GetX closing a snackbar still animating) must never reach the caller.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/app_toast.dart';

void main() {
  test('a throwing close is swallowed and reported as failed', () {
    expect(AppToast.guard(() => throw TypeError()), isFalse);
  });
  test('a normal call runs', () {
    var ran = false;
    expect(AppToast.guard(() => ran = true), isTrue);
    expect(ran, isTrue);
  });
}
