import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_native_clockout.dart';

void main() {
  final at = DateTime(2026, 11, 11, 18, 0);
  test('online and saved at once → online (prod: every shift-end out arrived offline)', () {
    expect(WfNativeClockOut.modeFor(online: true, at: at, now: at.add(const Duration(seconds: 5))), 'online');
  });
  test('no connection → offline', () {
    expect(WfNativeClockOut.modeFor(online: false, at: at, now: at), 'offline');
  });
  test('processed more than 2 min later → offline', () {
    expect(WfNativeClockOut.modeFor(online: true, at: at, now: at.add(const Duration(minutes: 3))), 'offline');
  });
}
