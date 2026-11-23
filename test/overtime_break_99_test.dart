// Build 99 (iPhone test 23 Nov, owner approved; contract from Work-Force Dev 23 Nov): an overtime break
// set on the server (POL-013 "Overtime Break", after 15 overtime min, 30 min, unpaid) was never offered —
// Start stayed disabled in overtime. /config shifts[].overtimeBreak = {id, name, durationMinutes,
// afterMinutes, paid}; afterMinutes counts COUNTED overtime.
import 'package:GPS_Workforce_Monitor/Services/wf_day_breaks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Monday 23 Nov, 09:00–18:00 PKT (04:00–13:00Z)
  Map<String, dynamic> shift({Map<String, dynamic>? ob, int? waiting}) => {
        'date': '2026-11-23',
        'start': '2026-11-23T04:00:00Z',
        'end': '2026-11-23T13:00:00Z',
        'overtimeBreak': ob,
        if (waiting != null) 'overtime': {'waitingMinutes': waiting, 'maxMinutesPerDay': 240},
      };
  const ob = {'id': 'otb', 'name': 'Overtime Break', 'durationMinutes': 30, 'afterMinutes': 15, 'paid': false};

  group('overtimeBreakOf', () {
    test('after the shift: the break, flat, with the shift end and waiting time', () {
      final o = WfDayBreaks.overtimeBreakOf(DateTime.utc(2026, 11, 23, 15), [shift(ob: ob, waiting: 5)])!;
      expect(o['id'], 'otb');
      expect(o['name'], 'Overtime Break');
      expect(o['minutes'], 30);
      expect(o['afterMinutes'], 15);
      expect(o['paid'], false);
      expect(DateTime.parse(o['shiftEnd'] as String), DateTime.utc(2026, 11, 23, 13));
      expect(o['waitingMinutes'], 5);
    });

    test('inside the shift, more than 12 h after, or no break → null', () {
      expect(WfDayBreaks.overtimeBreakOf(DateTime.utc(2026, 11, 23, 10), [shift(ob: ob)]), isNull);
      expect(WfDayBreaks.overtimeBreakOf(DateTime.utc(2026, 11, 24, 2), [shift(ob: ob)]), isNull);
      expect(WfDayBreaks.overtimeBreakOf(DateTime.utc(2026, 11, 23, 15), [shift()]), isNull);
    });

    test('server defaults: afterMinutes 120 when missing; a name is always shown', () {
      final o = WfDayBreaks.overtimeBreakOf(
          DateTime.utc(2026, 11, 23, 15), [shift(ob: {'id': 'x', 'durationMinutes': 20})])!;
      expect(o['afterMinutes'], 120);
      expect(o['name'], 'Overtime break');
      expect(o['waitingMinutes'], 0);
    });

    test('a break without a length is not offered', () {
      expect(WfDayBreaks.overtimeBreakOf(DateTime.utc(2026, 11, 23, 15), [shift(ob: {'id': 'x'})]), isNull);
    });
  });

  group('overtimeBreakFrom', () {
    test('the contract example: shift end 18:00, waiting 5, after 15 → 18:20', () {
      expect(
          WfDayBreaks.overtimeBreakFrom(countsFrom: DateTime(2026, 11, 23, 18, 5), usedBeforeMin: 0, afterMinutes: 15),
          DateTime(2026, 11, 23, 18, 20));
    });

    test('overtime already counted today brings it forward; enough of it → at once', () {
      final from = DateTime(2026, 11, 23, 19, 55);
      expect(WfDayBreaks.overtimeBreakFrom(countsFrom: from, usedBeforeMin: 10, afterMinutes: 15),
          DateTime(2026, 11, 23, 20, 0));
      expect(WfDayBreaks.overtimeBreakFrom(countsFrom: from, usedBeforeMin: 45, afterMinutes: 15), from);
    });
  });

  test('the screen line says what the server does with it', () {
    expect(WfDayBreaks.overtimeBreakText({'name': 'Overtime Break', 'minutes': 30, 'afterMinutes': 15, 'paid': false}),
        'Overtime Break: 30 min after 15 min of overtime (unpaid). It is taken off your overtime whether or not you take it.');
    expect(WfDayBreaks.overtimeBreakText({'name': 'Tea', 'minutes': 10, 'afterMinutes': 60, 'paid': true}),
        'Tea: 10 min after 60 min of overtime (paid).');
  });
}
