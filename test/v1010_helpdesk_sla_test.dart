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
      expect(p.text, 'Response in 1 h 20 min');
      expect(p.state, 'due');
    });
    test('response late', () {
      final p = WfHelpDesk.slaPill({'sla_policy_id': 'p', 'response_due_at': iso(const Duration(minutes: -25)),
          'response_breached_at': iso(const Duration(minutes: -25))}, now)!;
      expect(p.text, 'Response late by 25 min');
      expect(p.state, 'late');
    });
    test('after first response → resolution target', () {
      final t = {'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)), 'response_met': true,
          'resolution_due_at': iso(const Duration(hours: 3))};
      expect(WfHelpDesk.slaPill(t, now).toString(), 'due:Resolution in 3 h');
      t['resolution_due_at'] = iso(const Duration(hours: -2, minutes: -10));
      expect(WfHelpDesk.slaPill(t, now).toString(), 'late:Resolution late by 2 h 10 min');
    });
    test('paused', () {
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)),
          'sla_paused_since': iso(const Duration(minutes: -5)), 'resolution_due_at': null}, now).toString(), 'paused:Paused');
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'response_due_at': null}, now)!.state, 'paused');
    });
    test('met → On time', () {
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)), 'resolution_met': true}, now)
          .toString(), 'met:Met');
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

  group('field values', () {
    test('money: at most 3 decimals', () {
      expect(WfHelpDesk.moneyError('12'), isNull);
      expect(WfHelpDesk.moneyError('12.345'), isNull);
      expect(WfHelpDesk.moneyError('-0.5'), isNull);
      expect(WfHelpDesk.moneyError('12.3456'), isNotNull);
      expect(WfHelpDesk.moneyError('1,000'), isNotNull);
      expect(WfHelpDesk.moneyError('abc'), isNotNull);
    });
    test('wire values: number → num, money → string, empty → null, unknown type → text', () {
      expect(WfHelpDesk.wireValue({'field_type': 'number'}, '12.5'), 12.5);
      expect(WfHelpDesk.wireValue({'fieldType': 'money'}, ' 7.250 '), '7.250');
      expect(WfHelpDesk.wireValue({'field_type': 'text'}, ''), isNull);
      expect(WfHelpDesk.wireValue({'field_type': 'multi_select'}, ['a', 'b']), ['a', 'b']);
      expect(WfHelpDesk.fieldType({'field_type': 'datetime'}), 'text');
    });
    test('"<X> from" ≤ "<X> to"', () {
      final f = [
        {'id': '1', 'name': 'Amount from', 'field_type': 'money'},
        {'id': '2', 'name': 'Amount to', 'field_type': 'money'},
        {'id': '3', 'name': 'Visit from', 'field_type': 'date'},
        {'id': '4', 'name': 'Visit to', 'field_type': 'date'},
      ];
      expect(WfHelpDesk.rangeErrors(f, {'1': '5', '2': '10', '3': '2026-01-01', '4': '2026-01-01'}), isEmpty);
      expect(WfHelpDesk.rangeErrors(f, {'1': '50', '2': '10'}).keys, ['2']);
      expect(WfHelpDesk.rangeErrors(f, {'3': '2026-02-01', '4': '2026-01-31'}).keys, ['4']);
      expect(WfHelpDesk.rangeErrors(f, {'1': '50'}), isEmpty);   // one side empty → fine
      expect(WfHelpDesk.fieldErrors(f, {'1': '1.2345'}).keys, ['1']);
    });
    test('ticket custom_fields: inactive skipped, sorted', () {
      final t = {'custom_fields': [
        {'id': 'x', 'sort_order': 2}, {'id': 'y', 'sort_order': 1, 'is_active': false}, {'id': 'z', 'sort_order': 0},
      ]};
      expect([for (final f in WfHelpDesk.ticketFieldDefs(t)) f['id']], ['z', 'x']);
    });
  });

  group('written offline', () {
    test('recorded_at more than 60 s before created_at', () {
      expect(WfHelpDesk.writtenOfflineAt({'recorded_at': '2026-10-07T10:00:00Z', 'created_at': '2026-10-07T10:05:00Z'}),
          DateTime.utc(2026, 10, 7, 10));
      expect(WfHelpDesk.writtenOfflineAt({'recorded_at': '2026-10-07T10:00:00Z', 'created_at': '2026-10-07T10:01:00Z'}), isNull);
      expect(WfHelpDesk.writtenOfflineAt({'created_at': '2026-10-07T10:01:00Z'}), isNull);
    });
  });

  test('a resolved ticket shows its outcome, not a running countdown', () {
    final now = DateTime.utc(2026, 10, 7, 12);
    final late = {'status': 'resolved', 'sla_policy_id': 'p', 'resolution_breached_at': '2026-10-07T10:06:00Z', 'resolution_met': false};
    expect(WfHelpDesk.slaPill(late, now)!.text, 'Resolved late');
    final ok = {'status': 'resolved', 'sla_policy_id': 'p', 'resolution_met': true};
    expect(WfHelpDesk.slaPill(ok, now)!.text, 'Met');
  });
}
