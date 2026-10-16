// Owner 16 Oct: records-waiting notice; a past-day session is never continued or clocked out.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/session_recovery_dialog.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_unsent_warning.dart';

void main() {
  final now = DateTime(2026, 10, 16, 11, 0);
  test('notice only when records wait and the server was not reached for 15 min', () {
    expect(WfUnsentWarning.text(pending: 0, lastServerContact: null, now: now), isNull);
    expect(WfUnsentWarning.text(pending: 3, lastServerContact: now.subtract(const Duration(minutes: 5)), now: now), isNull);
    expect(WfUnsentWarning.text(pending: 3, lastServerContact: now.subtract(const Duration(minutes: 20)), now: now),
        startsWith('3 records not sent yet. Do not uninstall'));
    expect(WfUnsentWarning.text(pending: 1, lastServerContact: null, now: now), startsWith('1 record not sent'));
  });

  group('isPastSession', () {
    final shifts = [
      {'start': '2026-10-16T04:00:00Z', 'end': '2026-10-16T13:00:00Z'},
    ];
    test('earlier company day', () {
      expect(SessionRecoveryDialog.isPastSession(DateTime(2026, 10, 15, 16, 50), now, shifts, DateTime(2026, 10, 16)), isTrue);
    });
    test('today, shift still running → can continue', () {
      expect(SessionRecoveryDialog.isPastSession(DateTime.utc(2026, 10, 16, 5), DateTime.utc(2026, 10, 16, 6), shifts,
          DateTime(2026, 10, 16)), isFalse);
    });
    test('today, shift ended', () {
      expect(SessionRecoveryDialog.isPastSession(DateTime.utc(2026, 10, 16, 5), DateTime.utc(2026, 10, 16, 14), shifts,
          DateTime(2026, 10, 16)), isTrue);
    });
  });
}
