import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_consent.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_point_rules.dart';
import 'package:shared_preferences/shared_preferences.dart';

// v10.10: /locations takes points from the last 35 days, ≤ 10 min ahead; D-86 consent gate.
void main() {
  final now = DateTime.utc(2026, 10, 8, 12);

  group('point age', () {
    test('a fresh point is accepted', () {
      expect(WfPointRules.rejectReason(now.subtract(const Duration(minutes: 5)), now), isNull);
    });
    test('older than ~35 days is set aside', () {
      expect(WfPointRules.rejectReason(now.subtract(const Duration(days: 35)), now), 'too old for the server');
      expect(WfPointRules.rejectReason(now.subtract(const Duration(days: 33)), now), isNull);
    });
    test('more than 10 min ahead is set aside', () {
      expect(WfPointRules.rejectReason(now.add(const Duration(minutes: 11)), now), 'time in the future');
      expect(WfPointRules.rejectReason(now.add(const Duration(minutes: 5)), now), isNull);
    });
    test('point time: at_utc wins, else local date + time', () {
      expect(WfPointRules.pointTime({'at_utc': '2026-10-08T07:00:00.000Z'}), DateTime.utc(2026, 10, 8, 7));
      final local = WfPointRules.pointTime({'locationtracking_date': '08-Oct-2026', 'locationtracking_time': '10:00:00'});
      expect(local.isUtc, isTrue);
    });
  });

  group('halving a refused batch', () {
    Future<int> Function(List<int>) server(Set<int> bad, List<List<int>> calls) => (part) async {
          calls.add(part);
          return part.any(bad.contains) ? 400 : 200;
        };

    test('finds the single bad point and sends the rest', () async {
      final calls = <List<int>>[];
      final sent = <int>[];
      final bad = await WfPointRules.findRefused<int>(List.generate(16, (i) => i), (p) async {
        final s = await server({11}, calls)(p);
        if (s == 200) sent.addAll(p);
        return s;
      });
      expect(bad, [11]);
      expect(sent.length, 15);
      expect(calls.length, lessThan(16));   // fewer requests than one by one
    });
    test('several bad points', () async {
      final bad = await WfPointRules.findRefused<int>(List.generate(10, (i) => i), server({0, 9}, []));
      expect(bad, [0, 9]);
    });
    test('a non-400 answer stops and keeps the rest', () async {
      final bad = await WfPointRules.findRefused<int>([1, 2, 3], (p) async => 503);
      expect(bad, isNull);
    });
  });

  group('consent', () {
    test('windows: from inclusive, to exclusive', () {
      final ws = [(from: DateTime.utc(2026, 10, 8, 10), to: DateTime.utc(2026, 10, 8, 11))];
      expect(WfConsent.inWindows(DateTime.utc(2026, 10, 8, 10), ws), isTrue);
      expect(WfConsent.inWindows(DateTime.utc(2026, 10, 8, 10, 59), ws), isTrue);
      expect(WfConsent.inWindows(DateTime.utc(2026, 10, 8, 11), ws), isFalse);
      expect(WfConsent.inWindows(DateTime.utc(2026, 10, 8, 9, 59), ws), isFalse);
    });
    test('window list is capped', () {
      var l = <String>[];
      for (var i = 0; i < 25; i++) {
        l = WfConsent.addWindow(l, DateTime.utc(2026, 1, 1, i), DateTime.utc(2026, 1, 1, i, 30));
      }
      expect(l.length, 20);
    });
    test('recording blocked only while consent is outstanding', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(WfConsent.allowed(prefs), isFalse);   // owner (19 Oct, MASVS privacy): unknown = not allowed (fail closed)
      await WfConsent.markRequired(prefs);
      expect(WfConsent.allowed(prefs), isFalse);
      expect(prefs.getString(WfConsent.kSince), isNotNull);
    });
  });

  group('consent: device-state queues', () {
    final ws = [(from: DateTime.utc(2026, 10, 8, 10), to: DateTime.utc(2026, 10, 8, 11))];
    test('items made in the window are dropped, others kept', () {
      final items = [
        {'type': 'a', 'at_utc': '2026-10-08T09:59:00.000Z'},
        {'type': 'b', 'at_utc': '2026-10-08T10:30:00.000Z'},
        {'type': 'c', 'at_utc': '2026-10-08T11:00:00.000Z'},
        {'type': 'd'},   // no time: kept
      ];
      final keep = WfConsent.dropInWindows(items, ws);
      expect([for (final e in keep) (e as Map)['type']], ['a', 'c', 'd']);
    });
    test('every device-state queue is covered', () {
      expect(WfConsent.stateQueues, containsAll([
        'dev_options_log_pending_queue', 'auto_time_log_pending_queue',
        'timezone_log_pending_queue', 'exit_reason_pending_queue',
      ]));
    });
    test('recordingAllowed follows the flag', () async {
      SharedPreferences.setMockInitialValues({'wf_consent_required': true});
      expect(await WfConsent.recordingAllowed(), isFalse);
      SharedPreferences.setMockInitialValues({'wf_consent_required': false});
      expect(await WfConsent.recordingAllowed(), isTrue);
    });
  });
}
