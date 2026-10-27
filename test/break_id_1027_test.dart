// Server 1.14.2 (27 Oct): BREAK_START carries the chosen break's id; short breaks keep their own limit.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/short_break_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_day_breaks.dart';

void main() {
  test('BREAK_START data carries breakId only when there is one', () {
    expect(WfBreaks.startData('short', 'Prayer', 'brk_7'), {'breakType': 'short', 'name': 'Prayer', 'breakId': 'brk_7'});
    expect(WfBreaks.startData('lunch', 'Lunch break', null), {'breakType': 'lunch', 'name': 'Lunch break'});
    expect(WfBreaks.startData('short', 'Tea', ''), {'breakType': 'short', 'name': 'Tea'});
  });

  test('short breaks keep id and their own maxPerDay; the day limit otherwise', () {
    final day = WfDayBreaks.select({'breaks': [
      {'id': 'b1', 'name': 'Lunch', 'kind': 'normal', 'durationMinutes': 30, 'window': {'start': '13:00', 'end': '13:30'}},
      {'id': 'b2', 'name': 'Prayer', 'kind': 'short', 'durationMinutes': 10, 'maxPerDay': 5, 'deductExcess': true},
      {'id': 3, 'name': 'Smoking', 'kind': 'short', 'durationMinutes': 5, 'maxPerDay': 2},
      {'name': 'Tea', 'durationMinutes': 15},
    ], 'maxBreaksPerDay': 4});
    final m = ShortBreakRepository.modelsOf(day.breaks, day.maxBreaksPerDay);
    expect(m.map((x) => x.breakType), ['Prayer', 'Smoking', 'Tea']);
    expect(m.map((x) => x.breakId), ['b2', '3', null]);
    expect(m.map((x) => x.countLimit), [5, 2, 4]);
    expect(m.map((x) => x.shortBreakTime), ['10:00', '05:00', '15:00']);
    expect(ShortBreakRepository.modelsOf(day.breaks, null).last.countLimit, 99);
  });
}
