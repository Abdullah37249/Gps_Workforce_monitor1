import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_sessions.dart';

void main() {
  test('owner 10 Nov: the phone clock-out closes the open server session (4 sessions at once)', () {
    DateTime t(int h, int m) => DateTime(2026, 11, 10, h, m);
    final spans = [
      DaySpan(inAt: t(9, 11), outAt: t(9, 45), workedMinutes: 34),
      DaySpan(inAt: t(9, 46), outAt: t(11, 19), workedMinutes: 92),
      DaySpan(inAt: t(11, 43), outAt: t(12, 33), workedMinutes: 51),
      DaySpan(inAt: t(13, 6), workedMinutes: 0),
    ];
    final c = closeOpenWithLocalOut(spans, t(13, 7))!;
    final d = todayFromSpans(c, t(13, 8))!;
    expect(d.count, 4);
    expect(d.minutes, 178);
    expect(closeOpenWithLocalOut(spans, null), isNull);
    expect(closeOpenWithLocalOut(spans, t(13, 0)), isNull);   // the local out is older than the open session
  });
}
