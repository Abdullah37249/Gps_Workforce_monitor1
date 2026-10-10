// v10.12 (Pixel shift-end): the shift-end reason contract with the native service, and when the
// "Shift Active" service stops itself after a native automatic clock-out.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/background_tracker.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';

Future<SharedPreferences> _p(Map<String, Object> v) async {
  SharedPreferences.setMockInitialValues(v);
  return SharedPreferences.getInstance();
}

void main() {
  group('shift-end reason (LocationMonitorService.isShiftEndReason)', () {
    test('the app reason contains "shift end" (native alarm channel test)', () {
      expect(WfShiftClock.shiftEndReason.toLowerCase().contains('shift end'), isTrue);
      expect(WfApi.mapReason(WfShiftClock.shiftEndReason), 'shift_end');
    });
    test('the old native text still maps to shift_end', () {
      expect(WfApi.mapReason('System Clockout - Shift End'), 'shift_end');
    });
    test('the most-open-hours reason is not a shift end', () {
      expect(WfShiftClock.maxOpenReason.toLowerCase().contains('shift end'), isFalse);
    });
  });

  group('shiftServiceShouldStop', () {
    test('clocked in: keeps running', () async {
      expect(shiftServiceShouldStop(await _p({'isClockedIn': true})), isFalse);
    });
    test('native clock-out wrote isClockedIn=false: stops', () async {
      expect(shiftServiceShouldStop(await _p({'isClockedIn': false})), isTrue);
    });
    test('one stale true flag among false ones: stops', () async {
      expect(shiftServiceShouldStop(await _p({'isClockedIn': false, 'clockedIn': true})), isTrue);
    });
    test('no clock flag at all (started on boot): stops', () async {
      expect(shiftServiceShouldStop(await _p({})), isTrue);
    });
    test('on a break: keeps running', () async {
      expect(shiftServiceShouldStop(await _p({'isClockedIn': false, 'break_is_on_break': true})), isFalse);
      expect(shiftServiceShouldStop(await _p({'isClockedIn': false, 'isOnBreak': true})), isFalse);
    });
  });
}
