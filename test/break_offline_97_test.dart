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
}
