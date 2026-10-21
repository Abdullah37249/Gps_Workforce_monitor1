// prod v1.9.0 (Work-Force 21 Oct): the server's real shapes for push, inbox, Help Desk, Field Ops,
// error reports and diagnostics.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_diagnostics.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_error_reporter.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_fo_stock.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_push.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_fields.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

void main() {
  final now = DateTime.utc(2026, 10, 21, 12);
  String iso(Duration d) => now.add(d).toIso8601String();

  group('push', () {
    test('REFRESH is a silent command, NOTIFY dedupes by inbox id', () {
      expect(WfPush.commands, contains('REFRESH'));
      final m = WfPush.parse({'v': '1', 'type': 'NOTIFY', 'id': 'p1', 'at': iso(Duration.zero), 'employeeId': 'e1',
        'payload': '{"kind":"leave","title":"Leave approved","body":"x","ref":"r","refType":"leave_request","inboxId":"n7","event":"leave_approved","lang":"en"}'}, 'e1')!;
      expect(WfPush.notifyKey(m.id, m.payload), 'notify:n7');
      expect(WfPush.notifyKey('p1', const {}), 'notify:p1');
      expect(WfPush.notifyKey('', const {}), '');
    });
  });

  group('inbox routes (rows have no payload)', () {
    test('refType fallbacks', () {
      expect(inboxRoute('early_exit_approved', 'early_exit'), 'attendance');
      expect(inboxRoute('something_new', 'early_exit'), 'attendance');
      expect(inboxRoute('something_new', 'employee'), 'message');
      expect(inboxRoute('fo_beat_ended', 'fo_beat'), 'fo_plan');
      expect(inboxRoute('phone_revoked', 'employee_device'), 'message');
    });
  });

  group('Help Desk', () {
    test('SLA warn after sla_warn_pct (null → 75)', () {
      final t = {'sla_policy_id': 's', 'response_target_min': 60, 'sla_warn_pct': null, 'response_due_at': iso(const Duration(minutes: 10)),
        'resolution_due_at': iso(const Duration(hours: 5)), 'sla_paused_minutes': 0, 'sla_paused_since': null, 'is_late': false, 'status': 'open'};
      expect(WfHelpDesk.slaPill(t, now)!.state, 'warn');
      expect(WfHelpDesk.slaPill({...t, 'response_due_at': iso(const Duration(minutes: 40))}, now)!.state, 'due');
      expect(WfHelpDesk.slaPill({...t, 'sla_paused_since': iso(-const Duration(minutes: 5)), 'resolution_due_at': null}, now)!.state, 'paused');
    });
    test('resolve needs every non-never field; create only create', () {
      final f = [
        {'id': 'a', 'requiredOn': 'create'}, {'id': 'b', 'required_on': 'resolve'}, {'id': 'c', 'requiredOn': 'never'}];
      expect(hdMissing(f, {}, 'resolve').keys, ['a', 'b']);
      expect(hdMissing(f, {}, 'create').keys, ['a']);
    });
    test('wire values', () {
      expect(WfHelpDesk.wireValue({'fieldType': 'money'}, '1500.50'), '1500.50');
      expect(WfHelpDesk.wireValue({'fieldType': 'number'}, '3'), 3);
      expect(WfHelpDesk.wireValue({'field_type': 'multi_select'}, ['x']), ['x']);
      expect(WfHelpDesk.wireValue({'fieldType': 'checkbox'}, false), false);
    });
    test('400 custom without fieldId; 403 FEATURE_NOT_ENTITLED with custom', () {
      expect(hdCustomFieldOf('custom', {'code': 'VALIDATION_FAILED', 'fields': [{'path': 'custom', 'message': 'Fill in A, B before resolving'}]}), '');
      expect(hdCustomFieldOf('custom', {'fields': [{'path': 'custom', 'message': 'm', 'fieldId': 'f1'}]}), 'f1');
      const e = WfApiError(403, 'FEATURE_NOT_ENTITLED', 'x');
      expect(WfHelpDesk.customRefused(e, {'custom': {'f1': 'v'}}), isTrue);
      expect(WfHelpDesk.customRefused(e, {'subject': 's'}), isFalse);
    });
    test('merged by flags[] + duplicate_code; possible_duplicate is not merged', () {
      expect(WfHelpDesk.mergedInto({'flags': ['merged'], 'duplicate_of': 't9', 'duplicate_code': 'HD-9'}), ('t9', 'HD-9'));
      expect(WfHelpDesk.mergedInto({'flags': ['possible_duplicate'], 'duplicate_of': 't9', 'duplicate_code': 'HD-9'}), isNull);
    });
  });

  group('Field Ops', () {
    test('409 OVER_BALANCE body and 400 line paths', () {
      const e = WfApiError(409, 'OVER_BALANCE', 'x', data: {'code': 'OVER_BALANCE', 'message': 'm', 'productId': 'p1', 'balance': '58.000'});
      expect(WfFoStock.overBalanceOf(e), ('p1', '58.000'));
      expect(WfFoStock.lineErrorOf('lines.2.qty'), (2, 'qty'));
      expect(WfFoStock.lineErrorOf('delivery.lines.0.unitId'), (0, 'unitId'));
    });
    test('replay and delivery rows', () {
      expect(WfFoStock.isReplay({'id': 'v', 'code': 'V-1', 'kind': 'stock_delivery', 'flags': [], 'replay': true}), isTrue);
      expect(WfFoStock.isReplay({'replay': false, 'allowed_m': 50}), isFalse);
      final r = WfFoStock.rowDelivery({'delivery': {'id': 'd', 'code': 'D-1', 'status': 'valid', 'overBalance': true, 'total': null, 'lines': 3}})!;
      expect([r['total'], r['overBalance'], r['lines']], [null, true, 3]);
      expect(WfFoStock.rowDelivery({'delivery': {'code': 'D-1', 'over_balance': true, 'total': '12.500', 'lines': [{}, {}]}})!['overBalance'], isTrue);
    });
  });

  test('diagnostics build is an int', () {
    final j = DiagReport(at: now, streams: const [], build: '81').toUploadJson();
    expect(j['build'], 81);
    expect(j['at'], endsWith('Z'));
  });

  test('error reports keep the server limits', () {
    final i = WfErrorReporter.buildItem('x', code: 'C' * 100, apiPath: '/a' * 200, screen: 's' * 300, serverReferenceId: 'abc');
    expect((i['code'] as String).length, 80);
    expect((i['apiPath'] as String).length, 300);
    expect((i['screen'] as String).length, lessThanOrEqualTo(200));
    expect(i.containsKey('serverReferenceId'), isFalse);
    expect(WfErrorReporter.referenceIds({'accepted': ['c1'], 'referenceIds': {'c1': 'ERR-00012'}}), {'c1': 'ERR-00012'});
  });
}
