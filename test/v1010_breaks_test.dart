// v10.10 (audit P2): a break running at clock-out ends at the clock-out's own moment, not when
// the app next runs the code (after a native clock-out that can be hours later).
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';

void main() {
  final start = DateTime(2026, 10, 5, 13, 0);
  final planned = DateTime(2026, 10, 5, 14, 0);
  final cur = {'startedAt': start.toUtc().toIso8601String(), 'plannedEnd': planned.toUtc().toIso8601String()};

  group('BREAK_END time at clock-out', () {
    test('uses the clock-out instant, not the time the app woke up', () {
      final clockOut = DateTime(2026, 10, 5, 13, 40);
      expect(WfBreaks.breakEndFor(cur, clockOut, DateTime(2026, 10, 5, 19, 0)), clockOut);
    });
    test('never after the planned end', () {
      expect(WfBreaks.breakEndFor(cur, DateTime(2026, 10, 5, 18, 0), DateTime(2026, 10, 5, 19, 0)), planned);
    });
    test('a stale clock-out time from before the break is ignored', () {
      final now = DateTime(2026, 10, 5, 13, 30);
      expect(WfBreaks.breakEndFor(cur, DateTime(2026, 10, 4, 18, 0), now), now);
    });
    test('unknown clock-out time: now (capped at the planned end)', () {
      expect(WfBreaks.breakEndFor(cur, null, DateTime(2026, 10, 5, 13, 20)), DateTime(2026, 10, 5, 13, 20));
      expect(WfBreaks.breakEndFor(cur, null, DateTime(2026, 10, 5, 20, 0)), planned);
    });
  });
}
