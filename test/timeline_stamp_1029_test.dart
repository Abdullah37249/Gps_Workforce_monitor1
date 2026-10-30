// 29 Oct (prod, Infinix audit): an open item from an earlier day shows its day on My timeline.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/my_timeline_screen.dart';

void main() {
  test('same day: time only; earlier day: day and time', () {
    final shown = DateTime(2026, 10, 29);
    expect(stampFor(DateTime(2026, 10, 29, 16, 21), shown), '04:21 PM');
    expect(stampFor(DateTime(2026, 10, 19, 18, 33), shown), 'Mon 19 Oct, 06:33 PM');
  });

  test('a period that started on another day names the end day too', () {
    final shown = DateTime(2026, 10, 30);
    expect(spanEndFor(DateTime(2026, 10, 28, 15, 23), DateTime(2026, 10, 30, 14, 36), shown), 'Fri 30 Oct, 02:36 PM');
    expect(spanEndFor(DateTime(2026, 10, 30, 14, 0), DateTime(2026, 10, 30, 14, 36), shown), '02:36 PM');
  });
}
