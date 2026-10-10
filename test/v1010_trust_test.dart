import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_ui_stuck.dart';

void main() {
  group('trusted time evidence', () {
    final now = {'bootId': 'b42', 'elapsedMs': 100000};
    test('anchor of the same boot is kept', () {
      final e = WfEvidence.build(now, {'bootId': 'b42', 'elapsedMs': 90000, 'serverTime': '2026-10-09T10:00:00.000Z'});
      expect(e['anchor'], {'serverTime': '2026-10-09T10:00:00.000Z', 'elapsedMs': 90000, 'bootId': 'b42'});   // §28
      expect(e['bootId'], 'b42');
      expect(e['elapsedMs'], 100000);
    });
    test('anchor from another boot is dropped', () {
      expect(WfEvidence.build(now, {'bootId': 'b41', 'elapsedMs': 90000, 'serverTime': 'x'}).containsKey('anchor'), isFalse);
    });
    test('anchor later than now is dropped', () {
      expect(WfEvidence.build(now, {'bootId': 'b42', 'elapsedMs': 120000, 'serverTime': 'x'}).containsKey('anchor'), isFalse);
    });
    test('no anchor yet', () {
      expect(WfEvidence.build(now, null, phoneNow: DateTime.utc(2026, 10, 10, 9, 0)),
          {'bootId': 'b42', 'elapsedMs': 100000, 'phoneTime': '2026-10-10T09:00:00.000Z'});   // §28.1
    });
    test('HTTP date parsed as UTC', () {
      expect(WfEvidence.parseHttpDate('Thu, 08 Oct 2026 11:05:00 GMT'), DateTime.utc(2026, 10, 8, 11, 5));
      expect(WfEvidence.parseHttpDate('nonsense'), isNull);
    });
  });

  test('Timekeeper marks carry the evidence on every mark', () {
    final p = TkPerson('E1', 'A', 'EMP-1');
    final m = TkMark(p, 'in', 'r1', DateTime.utc(2026, 10, 9, 10));
    final (body, _) = WfTimekeeper.batchBody([m, TkMark(p, 'out', 'r2', DateTime.utc(2026, 10, 9, 11))],
        evidence: {'bootId': 'b1', 'elapsedMs': 5});
    for (final row in body['marks'] as List) {
      expect((row as Map)['evidence'], {'bootId': 'b1', 'elapsedMs': 5});
    }
  });

  group('UI stuck', () {
    test('rules default off and are clamped', () {
      expect(UiStuckRules.of(null).enabled, isFalse);
      final r = UiStuckRules.of({'uiStuck': {'enabled': true, 'taps': 1, 'withinSec': 99}});
      expect(r.enabled, isTrue);
      expect(r.taps, 3);
      expect(r.withinSec, 10);
    });
    test('four taps on one spot within 2 s = stuck', () {
      final d = UiStuckDetector(const UiStuckRules(enabled: true));
      final t0 = DateTime(2026, 10, 9, 10);
      expect(d.tap(t0, const Offset(100, 100), '/a'), isFalse);
      expect(d.tap(t0.add(const Duration(milliseconds: 300)), const Offset(104, 98), '/a'), isFalse);
      expect(d.tap(t0.add(const Duration(milliseconds: 700)), const Offset(102, 101), '/a'), isFalse);
      expect(d.tap(t0.add(const Duration(milliseconds: 1200)), const Offset(99, 100), '/a'), isTrue);
    });
    test('taps spread out, far apart or on another screen are not stuck', () {
      final d = UiStuckDetector(const UiStuckRules(enabled: true));
      final t0 = DateTime(2026, 10, 9, 10);
      d.tap(t0, const Offset(100, 100), '/a');
      d.tap(t0.add(const Duration(milliseconds: 300)), const Offset(300, 100), '/a');   // other spot
      d.tap(t0.add(const Duration(milliseconds: 600)), const Offset(300, 100), '/b');   // other screen
      expect(d.tap(t0.add(const Duration(seconds: 5)), const Offset(300, 100), '/b'), isFalse);   // too late
    });
    test('private screens get no screenshot', () {
      expect(WfUiStuck.screenshotAllowed('/LoginScreen'), isFalse);
      expect(WfUiStuck.screenshotAllowed('/FaceCaptureScreen'), isFalse);
      expect(WfUiStuck.screenshotAllowed('/HdJobScreen'), isTrue);
    });
    test('one report per screen every 5 minutes', () {
      final now = DateTime(2026, 10, 9, 10, 10);
      expect(WfUiStuck.dueFor('/a', {}, now), isTrue);
      expect(WfUiStuck.dueFor('/a', {'/a': DateTime(2026, 10, 9, 10, 7).toIso8601String()}, now), isFalse);
      expect(WfUiStuck.dueFor('/a', {'/a': DateTime(2026, 10, 9, 10, 4).toIso8601String()}, now), isTrue);
    });
  });
}
