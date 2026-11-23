// Build 97 (A16 23 Nov, C1 with the Production Server): a Prayer break started and ended with no
// network. The BREAK_START reached the server as offline (a live attempt had failed), but the
// BREAK_END — queued behind it, so never tried offline — went as online 22 s after reconnecting.
// A break event made with no network now carries madeOffline and is always sent as offline.
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 11, 23, 9, 50, 49);
  final at = DateTime.utc(2026, 11, 23, 9, 50, 27);   // the BREAK_END, 22 s before it was sent

  test('made with no network: offline, even when sent soon after', () {
    expect(WfBreaks.sendsOffline({'type': 'BREAK_END', 'madeOffline': true}, at, now), isTrue);
  });

  test('made online and sent at once: online', () {
    expect(WfBreaks.sendsOffline({'type': 'BREAK_END'}, at, now), isFalse);
  });

  test('a failed live attempt, or sent more than 2 minutes late: offline (as before)', () {
    expect(WfBreaks.sendsOffline({'type': 'BREAK_START', 'tried': true}, at, now), isTrue);
    expect(WfBreaks.sendsOffline({'type': 'BREAK_END'}, at, at.add(const Duration(minutes: 3))), isTrue);
  });

  // Owner 23 Nov: a break is stamped at the employee's tap. The A16's Smoking break ended by tap at
  // 14:47:23 but was stored 14:47:59 (after the selfie); a start came 9 s after the tap (location check).
  group('the break stamp is the tap', () {
    final saved = DateTime(2026, 11, 23, 14, 47, 59);
    final tap = DateTime(2026, 11, 23, 14, 47, 23);

    test('the End tap, not the time after the selfie', () {
      expect(WfBreaks.stampFor(tap, saved), tap);
    });

    test('no tap, a tap in the future, or one more than 10 minutes back: now', () {
      expect(WfBreaks.stampFor(null, saved), saved);
      expect(WfBreaks.stampFor(saved.add(const Duration(seconds: 5)), saved), saved);
      expect(WfBreaks.stampFor(saved.subtract(const Duration(minutes: 11)), saved), saved);
      expect(WfBreaks.stampFor(saved.subtract(const Duration(minutes: 9)), saved), saved.subtract(const Duration(minutes: 9)));
    });
  });
}
