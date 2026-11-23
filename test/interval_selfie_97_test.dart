// Build 97 (A16 23 Nov, C3): presenceCheck {trigger interval, intervalMinutes 15, checksPerShift 12}.
// The native alarms spread the 12 checks evenly over the 35 min left of the shift — one every 2 min
// from 15:11:07 — while the app's own timers planned every 15 min. The app now writes its plan for
// the native alarms ("index:epochMs,…"; empty = none) and clears every prompt they posted (9300 + n).
import 'package:GPS_Workforce_Monitor/Services/interval_selfie_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the plan text: check n at its own time; none = empty', () {
    final clockIn = DateTime(2026, 11, 23, 15, 9, 7);
    final times = [for (var i = 1; i <= 3; i++) clockIn.add(Duration(minutes: 15 * i))];
    expect(presencePlanText(times),
        '1:${times[0].millisecondsSinceEpoch},2:${times[1].millisecondsSinceEpoch},3:${times[2].millisecondsSinceEpoch}');
    expect(presencePlanText(const []), '');
  });

  test('the native prompts cleared: 9301… at least 24, more when the policy asks more', () {
    final ids = nativeCheckIds(9300, 12);
    expect(ids.first, 9301);
    expect(ids.length, 24);
    expect(nativeCheckIds(9300, 0).length, 24);
    expect(nativeCheckIds(9300, 30).last, 9330);
  });
}
