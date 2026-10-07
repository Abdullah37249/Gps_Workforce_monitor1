// v10.10 (HD 2, MOBILE_API.md §26.6): SLA pill text/state (server due times only) and which custom
// fields apply to a ticket's category.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';

void main() {
  final now = DateTime.utc(2026, 10, 7, 12, 0);
  String iso(Duration d) => now.add(d).toIso8601String();

  group('slaPill', () {
    test('no SLA → null', () {
      expect(WfHelpDesk.slaPill({'id': 1}, now), isNull);
    });
    test('response countdown', () {
      final p = WfHelpDesk.slaPill({'sla_policy_id': 'p', 'response_due_at': iso(const Duration(hours: 1, minutes: 20))}, now)!;
      expect(p.text, 'Respond in 1h 20m');
      expect(p.state, 'due');
    });
    test('response late', () {
      final p = WfHelpDesk.slaPill({'sla_policy_id': 'p', 'response_due_at': iso(const Duration(minutes: -25)),
          'response_breached_at': iso(const Duration(minutes: -25))}, now)!;
      expect(p.text, 'Response late by 25m');
      expect(p.state, 'late');
    });
    test('after first response → resolution target', () {
      final t = {'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)), 'response_met': true,
          'resolution_due_at': iso(const Duration(hours: 3))};
      expect(WfHelpDesk.slaPill(t, now).toString(), 'due:Resolve in 3h');
      t['resolution_due_at'] = iso(const Duration(hours: -2, minutes: -10));
      expect(WfHelpDesk.slaPill(t, now).toString(), 'late:Late by 2h 10m');
    });
    test('paused', () {
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)),
          'sla_paused_since': iso(const Duration(minutes: -5)), 'resolution_due_at': null}, now).toString(), 'paused:Paused');
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'response_due_at': null}, now)!.state, 'paused');
    });
    test('met → On time', () {
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)), 'resolution_met': true}, now)
          .toString(), 'met:On time');
    });
    test('durations', () {
      expect(WfHelpDesk.shortDuration(const Duration(days: 2, hours: 3)), '2d 3h');
      expect(WfHelpDesk.shortDuration(const Duration(seconds: 20)), '<1m');
    });
  });

  group('applicableFields', () {
    final fields = [
      {'id': 'a', 'categoryId': null, 'sortOrder': 2},
      {'id': 'b', 'categoryId': 'cat1', 'sortOrder': 1},
      {'id': 'c', 'categoryId': 'main', 'sortOrder': 0},
    ];
    List<String> ids(List<Map> l) => [for (final f in l) '${f['id']}'];
    test('null category applies to all', () {
      expect(ids(WfHelpDesk.applicableFields(fields, null)), ['a']);
    });
    test('category or its parent matches', () {
      expect(ids(WfHelpDesk.applicableFields(fields, 'cat1', parentId: 'main')), ['a', 'b', 'c']);
      expect(ids(WfHelpDesk.applicableFields(fields, 'other', parentId: 'x')), ['a']);
    });
    test('fieldDefs sorts by sortOrder; features read', () {
      final home = {'features': {'sla': true, 'customFields': false}, 'fields': fields};
      expect(ids(WfHelpDesk.fieldDefs(home)), ['c', 'b', 'a']);
      expect(WfHelpDesk.feature(home, 'sla'), isTrue);
      expect(WfHelpDesk.feature(home, 'customFields'), isFalse);
      expect(WfHelpDesk.feature({}, 'sla'), isFalse);
    });
  });
}
