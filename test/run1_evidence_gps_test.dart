import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';

// Test run 1, second pass: §28.1 phoneTime on every evidence object; S6 distance map typing.
void main() {
  group('§28.1 phoneTime', () {
    final iso = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$');

    test('kept from the clock reading (same moment as elapsedMs)', () {
      final e = WfEvidence.build({'bootId': '3', 'elapsedMs': 7000, 'phoneTime': '2026-10-10T08:15:00.123Z'}, null,
          phoneNow: DateTime.utc(2030));
      expect(e['phoneTime'], '2026-10-10T08:15:00.123Z');
      expect(e['elapsedMs'], 7000);
    });

    test('present with and without an anchor', () {
      final withAnchor = WfEvidence.build({'bootId': '3', 'elapsedMs': 7000},
          {'bootId': '3', 'elapsedMs': 1000, 'serverTime': '2026-10-10T08:00:00.000Z'});
      final without = WfEvidence.build({'bootId': '3', 'elapsedMs': 7000}, null);
      expect(withAnchor.containsKey('anchor'), isTrue);
      expect(withAnchor['phoneTime'], matches(iso));
      expect(without['phoneTime'], matches(iso));
    });

    test('a local phone time is written as UTC with Z', () {
      final local = DateTime(2026, 10, 10, 14, 30);
      final s = WfEvidence.phoneTimeIso(local);
      expect(s.endsWith('Z'), isTrue);
      expect(DateTime.parse(s), local.toUtc());
      final e = WfEvidence.build({'bootId': '1', 'elapsedMs': 1}, null, phoneNow: local);
      expect(e['phoneTime'], s);
    });

    test('an empty phoneTime from the clock is replaced', () {
      final e = WfEvidence.build({'bootId': '1', 'elapsedMs': 1, 'phoneTime': ''}, null,
          phoneNow: DateTime.utc(2026, 10, 10));
      expect(e['phoneTime'], '2026-10-10T00:00:00.000Z');
    });

    test('phoneTime does not change the signed punch text', () {
      final f = WfEvidence.punchFields(clientRef: 'r', atUtc: '2026-10-10T00:00:00.000Z',
          timeEvidence: WfEvidence.build({'bootId': '1', 'elapsedMs': 5}, null));
      expect(f.containsKey('phoneTime'), isFalse);
    });
  });

  group('S6 distance bookkeeping map typing', () {
    // The tracker's _addDistance (private) read its state with jsonDecode and then addAll'ed a
    // literal typed by the static type of `j`. These reproduce the old and the fixed pattern.
    const stored = '{"clockIn":"c","m":12.5,"lat":31.5,"lng":74.3,"atMs":1000}';

    test('old pattern (bare Map) throws on the decoded map', () {
      Map j = {};
      j = jsonDecode(stored) as Map;
      expect(() => j.addAll({'lat': 1.0, 'lng': 2.0, 'atMs': 2000}), throwsA(isA<TypeError>()));
    });

    test('fixed pattern (Map<String, dynamic>) updates both decoded and fresh maps', () {
      Map<String, dynamic> j = Map<String, dynamic>.from(jsonDecode(stored) as Map);
      j['m'] = ((j['m'] as num?) ?? 0) + 20;
      j.addAll(<String, dynamic>{'lat': 1.0, 'lng': 2.0, 'atMs': 2000});
      expect(j['m'], 32.5);
      expect(jsonDecode(jsonEncode(j))['atMs'], 2000);

      j = <String, dynamic>{'clockIn': 'new', 'm': 0.0};
      j.addAll(<String, dynamic>{'lat': 1.0, 'lng': 2.0, 'atMs': 3000});
      expect(j['atMs'], 3000);
    });
  });
}
