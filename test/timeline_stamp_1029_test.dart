// 29 Oct (prod, Infinix audit): an open item from an earlier day shows its day on My timeline.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/my_timeline_screen.dart';

void main() {
  test('same day: time only; earlier day: day and time', () {
    final shown = DateTime(2026, 10, 29);
    expect(stampFor(DateTime(2026, 10, 29, 16, 21), shown), '04:21 PM');
    expect(stampFor(DateTime(2026, 10, 19, 18, 33), shown), 'Mon 19 Oct, 06:33 PM');
  });
}
