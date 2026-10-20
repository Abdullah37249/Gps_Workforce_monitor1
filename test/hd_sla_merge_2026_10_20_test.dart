// §26.6 (20 Oct): SLA chip wording from the server's due / breached fields only, merges and
// major incidents (read-only), long_text fields, hd_sla_* inbox notices refresh Help Desk.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refresh.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_ticket_screen.dart' show kHdResolveNeedsDetails;

void main() {
  final now = DateTime.utc(2026, 10, 20, 12);
  String iso(Duration d) => now.add(d).toIso8601String();

  group('SLA chip', () {
    test('wording', () {
      expect(WfHelpDesk.slaDuration(const Duration(minutes: 25)), '25 min');
      expect(WfHelpDesk.slaDuration(const Duration(hours: 2)), '2 h');
      expect(WfHelpDesk.slaDuration(const Duration(days: 1, hours: 4)), '1 d 4 h');
      expect(WfHelpDesk.slaDuration(const Duration(seconds: 5)), '<1 min');
    });
    test('response in 25 min until first_response_at', () {
      final t = {'sla_policy_id': 'p', 'response_due_at': iso(const Duration(minutes: 25)), 'resolution_due_at': iso(const Duration(hours: 8))};
      expect(WfHelpDesk.slaPill(t, now).toString(), 'due:Response in 25 min');
    });
    test('resolution late by 2 h from resolution_breached_at', () {
      final t = {'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -5)), 'response_met': true,
          'resolution_due_at': iso(const Duration(hours: -2)), 'resolution_breached_at': iso(const Duration(hours: -2)), 'is_late': true};
      expect(WfHelpDesk.slaPill(t, now).toString(), 'late:Resolution late by 2 h');
    });
    test('due passed but no breach written yet → late from the due time', () {
      final t = {'sla_policy_id': 'p', 'response_due_at': iso(const Duration(minutes: -3))};
      expect(WfHelpDesk.slaPill(t, now).toString(), 'late:Response late by 3 min');
    });
    test('paused while sla_paused_since is set (due null)', () {
      final t = {'sla_policy_id': 'p', 'first_response_at': iso(const Duration(hours: -1)), 'sla_paused_since': iso(const Duration(minutes: -9)),
          'resolution_due_at': null, 'sla_paused_minutes': 9};
      expect(WfHelpDesk.slaPill(t, now).toString(), 'paused:Paused');
    });
    test('met; no policy → no chip', () {
      expect(WfHelpDesk.slaPill({'sla_policy_id': 'p', 'response_met': true, 'first_response_at': iso(const Duration(hours: -1)),
          'resolution_met': true}, now).toString(), 'met:Met');
      expect(WfHelpDesk.slaPill({'sla_policy_id': null, 'status': 'new'}, now), isNull);
    });
    test('the clock moves the countdown, the due time never changes on the phone', () {
      final t = {'sla_policy_id': 'p', 'response_due_at': iso(const Duration(minutes: 25))};
      expect(WfHelpDesk.slaPill(t, now.add(const Duration(minutes: 10)))!.text, 'Response in 15 min');
      expect(t['response_due_at'], iso(const Duration(minutes: 25)));
    });
  });

  group('merges', () {
    test('merged + duplicate_of id / map / none', () {
      expect(WfHelpDesk.mergedInto({'merged': false}), isNull);
      expect(WfHelpDesk.mergedInto({'merged': true, 'duplicate_of': 't9', 'duplicate_of_code': 'HD-9'}), ('t9', 'HD-9'));
      expect(WfHelpDesk.mergedInto({'merged': true, 'duplicate_of': {'id': 't9', 'code': 'HD-9'}}), ('t9', 'HD-9'));
      expect(WfHelpDesk.mergedInto({'merged': true}), (null, 'another ticket'));
    });
    test('merged messages are marked with their ticket', () {
      expect(WfHelpDesk.mergedSource({'_merged': true, 'ticket_code': 'HD-3'}), 'HD-3');
      expect(WfHelpDesk.mergedSource({'_merged': true}), '');
      expect(WfHelpDesk.mergedSource({'body': 'own'}), isNull);
    });
  });

  test('long_text is a known field type', () {
    expect(WfHelpDesk.fieldType({'fieldType': 'long_text'}), 'long_text');
  });

  test('resolve refused for a custom field: a plain message', () {
    expect(kHdResolveNeedsDetails, isNot(contains('custom')));
  });

  test('hd_sla_* notices refresh Help Desk', () {
    expect(WfRefresh.topicOfNotice('hd_sla_warning', null), 'helpdesk');
    expect(WfRefresh.topicOfNotice('hd_sla_breached', 'hd_ticket'), 'helpdesk');
  });
}
