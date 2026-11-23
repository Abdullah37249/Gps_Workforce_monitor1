// Build 97 (A16 23 Nov, server 1.36): a clock-in in the overtime waiting time (shift end 1:22,
// overtime counts from 1:27, ends 1:37) showed "Overtime left 14 min" — the time to the automatic
// clock-out — while only 10 min would count. Until it starts counting the tile says when.
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/timer_card.dart';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final end = DateTime(2026, 11, 23, 13, 37);
  final from = DateTime(2026, 11, 23, 13, 27);

  test('in the waiting time: when the overtime starts counting', () {
    final t = overtimeTileFor(DateTime(2026, 11, 23, 13, 22, 56), end, from);
    expect(t.label, 'Overtime from');
    expect(t.value, AppDateFmt.time(from));
    expect(t.value, contains('1:27'));
  });

  test('counting: the minutes left to the overtime end (= the minutes that still count)', () {
    final t = overtimeTileFor(DateTime(2026, 11, 23, 13, 30), end, from);
    expect((t.label, t.value), ('Overtime left', '7 min'));
  });

  test('a clock-in after the wait, or no start known: the minutes left at once', () {
    final at = DateTime(2026, 11, 23, 13, 28);
    expect(overtimeTileFor(at, end, at).label, 'Overtime left');
    expect(overtimeTileFor(at, end, null).value, '9 min');
  });
}
