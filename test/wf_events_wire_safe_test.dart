import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reliability.dart';

void main() {
  group('21 Oct: /events items fit the server schema', () {
    test('endedAt "null" / not a time is left off; a time gets an offset', () {
      expect(WfApi.wireSafeEvent({'type': 'GPS_GAP', 'endedAt': 'null'}).containsKey('endedAt'), isFalse);
      expect(WfApi.wireSafeEvent({'type': 'GPS_GAP', 'endedAt': 'x'}).containsKey('endedAt'), isFalse);
      final e = WfApi.wireSafeEvent({'type': 'GPS_GAP', 'endedAt': '2026-10-21T09:43:00.000+05:00'}, chainIso: true);
      expect(e['endedAt'], '2026-10-21T04:43:00.000Z');
      expect(WfApi.wireSafeEvent({'type': 'X1', 'endedAt': '2026-10-21T04:43:00'})['endedAt'], endsWith('Z'));
    });

    test('unknown enums are mapped or left off; type upper-cased; null data / fields', () {
      final e = WfApi.wireSafeEvent({
        'type': 'net_weak', 'data': null, 'bootId': null, 'source': 'app_measured', 'confidence': 'maybe',
        'state': 'WIFI', 'strength': 'great', 'reason': 'unknown', 'evidenceHash': 'A' * 64,
      });
      expect(e['type'], 'NET_WEAK');
      expect(e['data'], <String, dynamic>{});
      expect(e.containsKey('bootId'), isFalse);
      expect(e['source'], 'poll');
      expect(e['state'], 'wifi');
      expect(e['evidenceHash'], 'a' * 64);
      for (final k in ['confidence', 'strength', 'reason']) {
        expect(e.containsKey(k), isFalse, reason: k);
      }
      expect(WfApi.wireSafeEvent({'type': 'X1', 'source': 'os_callback', 'reason': '5xx'}),
          {'type': 'X1', 'source': 'os_callback', 'reason': '5xx', 'data': <String, dynamic>{}});
    });

    test('400 fields paths → batch positions', () {
      final b = jsonEncode({'code': 'VALIDATION_FAILED', 'fields': [
        {'path': 'events.1.endedAt'}, {'path': 'events[3].source'}, {'path': '/events/1/data'}, {'path': 'other'}]});
      final r = WfApi.badEventPaths(b);
      expect(r.indexes, {1, 3});
      expect(r.paths.length, 4);
      expect(WfApi.badEventPaths(jsonEncode({'error': {'fields': [{'path': 'events.0.at'}]}})).indexes, {0});
      expect(WfApi.badEventPaths('not json').paths, isEmpty);
    });

    test('a refused batch keeps the good events', () {
      final batch = [for (var i = 0; i < 4; i++) <String, dynamic>{'clientRef': 'r$i'}];
      final s = splitRefused(batch, {1, 3})!;
      expect(s.good.map((e) => e['clientRef']), ['r0', 'r2']);
      expect(s.bad.map((e) => e['clientRef']), ['r1', 'r3']);
      expect(splitRefused(batch, {}), isNull);
      expect(splitRefused(batch, {0, 1, 2, 3}), isNull);
      expect(splitRefused(batch, {1, 9}), isNull);
    });
  });
}
