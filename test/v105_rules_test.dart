// v10.5: the pure rules of the audit fixes (run: flutter test test/v105_rules_test.dart)
//   • WfShiftClock — ONE automatic clock-out (shift end / most open hours, night shift, overtime)
//   • WfGeo.decodePolyline — the route line from /config
//   • WfDraft — a new clientRef only when the request changed after a failure
//   • money / currencyDecimals — KWD/BHD/OMR with 3 decimals
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_shift_clock.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';

Map<String, dynamic> shift(String start, String end) => {'start': start, 'end': end};

void main() {
  group('WfShiftClock.deadline', () {
    final day = [shift('2026-10-01T04:00:00Z', '2026-10-01T13:00:00Z')];   // 09:00–18:00 PKT
    const ac = {'atShiftEnd': true, 'maxOpenHours': 16};

    test('day shift: clock-in in the morning → shift end', () {
      final d = WfShiftClock.deadline(clockIn: DateTime.utc(2026, 10, 1, 3, 55), shifts: day, autoClockOut: ac)!;
      expect(d.at.toUtc(), DateTime.utc(2026, 10, 1, 13));
      expect(d.reason, WfShiftClock.shiftEndReason);
    });

    test('night shift 20:00 → 04:00 survives midnight', () {
      final night = [shift('2026-10-01T15:00:00Z', '2026-10-01T23:00:00Z')];   // 20:00–04:00 PKT
      final d = WfShiftClock.deadline(clockIn: DateTime.utc(2026, 10, 1, 14, 50), shifts: night, autoClockOut: ac)!;
      expect(d.at.toUtc(), DateTime.utc(2026, 10, 1, 23));   // 04:00 PKT next day, not 23:58
    });

    test('overtime clock-in after the shift ended → only the most open hours', () {
      final ci = DateTime.utc(2026, 10, 1, 14);   // 19:00 PKT, shift ended 18:00
      final d = WfShiftClock.deadline(clockIn: ci, shifts: day, autoClockOut: ac)!;
      expect(d.reason, WfShiftClock.maxOpenReason);
      expect(d.at.toUtc(), ci.add(const Duration(hours: 16)));
      expect(WfShiftClock.afterShiftEnd(ci, day), isTrue);
    });

    test('atShiftEnd false → most open hours only', () {
      final d = WfShiftClock.deadline(clockIn: DateTime.utc(2026, 10, 1, 4), shifts: day, autoClockOut: {'atShiftEnd': false, 'maxOpenHours': 12})!;
      expect(d.reason, WfShiftClock.maxOpenReason);
      expect(d.at.toUtc(), DateTime.utc(2026, 10, 1, 16));
    });

    test('max open hours earlier than the shift end wins', () {
      final d = WfShiftClock.deadline(clockIn: DateTime.utc(2026, 10, 1, 4), shifts: day, autoClockOut: {'atShiftEnd': true, 'maxOpenHours': 2})!;
      expect(d.at.toUtc(), DateTime.utc(2026, 10, 1, 6));
    });

    test('day off, no shift → no shift deadline', () {
      expect(WfShiftClock.deadline(clockIn: DateTime.utc(2026, 10, 2, 4), shifts: const [], autoClockOut: {'atShiftEnd': true}), isNull);
    });

    test('no /config yet → 16 h fallback', () {
      final ci = DateTime.utc(2026, 10, 1, 4);
      final d = WfShiftClock.deadline(clockIn: ci, shifts: const [], haveConfig: false)!;
      expect(d.at.toUtc(), ci.add(const Duration(hours: 16)));
    });

    test('inside a shift is not overtime', () {
      expect(WfShiftClock.afterShiftEnd(DateTime.utc(2026, 10, 1, 6), day), isFalse);
    });
  });

  test('decodePolyline (Google example)', () {
    final p = WfGeo.decodePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
    expect(p.length, 3);
    expect(p[0][0], closeTo(38.5, 1e-5));
    expect(p[0][1], closeTo(-120.2, 1e-5));
    expect(p[2][0], closeTo(43.252, 1e-5));
    expect(WfGeo.decodePolyline(''), isEmpty);
  });

  test('WfDraft: same request keeps its ref, a changed one gets a new ref', () {
    final d = WfDraft();
    final a = d.refFor(['annual', '2026-10-05', 'reason']);
    expect(d.refFor(['annual', '2026-10-05', 'reason']), a);
    final b = d.refFor(['annual', '2026-10-06', 'reason']);
    expect(b == a, isFalse);
  });

  test('sentText shows the original code on duplicate', () {
    expect(WfSelf.sentText({'duplicate': true, 'code': 'LV-00012'}, 'x'), contains('LV-00012'));
    expect(WfSelf.sentText({'code': 'LV-1'}, 'fresh'), 'fresh');
  });

  test('money uses the currency decimals', () {
    expect(money('1250.5', 'KWD'), 'KWD 1,250.500');
    expect(money('12500', 'PKR'), 'PKR 12,500.00');
    expect(currencyDecimals('OMR'), 3);
  });
}
