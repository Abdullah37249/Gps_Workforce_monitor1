// v10.8 (D-104): the CRM hub's pure rules (run: flutter test test/v108_crm_test.dart)
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_crm.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';

void main() {
  group('activity states and flags', () {
    test('every server state has its words; a checked-in visit is "In progress", never overdue', () {
      expect(WfCrm.stateLabel('in_progress'), 'In progress');
      expect(WfCrm.stateLabel('overdue'), 'Overdue');
      expect(WfCrm.stateLabel('done'), 'Done');
      expect(WfCrm.stateLabel('cancelled'), 'Cancelled');
      expect(WfCrm.stateLabel('planned'), 'Planned');
      expect(WfCrm.stateLabel(null), 'Planned');
    });
    test('visit flags are shown in words', () {
      expect(WfCrm.flagLabel('outside_radius'), 'Outside the customer radius');
      expect(WfCrm.flagLabel('no_location'), 'Customer has no map point');
      expect(WfCrm.flagLabel('photo_reused'), 'Photo used before');
      expect(WfCrm.flagLabel('something_new'), 'something_new');
    });
    test('lead statuses', () {
      expect(WfCrm.leadStatusLabel('disqualified'), 'Disqualified');
      expect(WfCrm.leadStatusLabel('converted'), 'Converted');
    });
  });

  group('call / WhatsApp / e-mail outcome → a done activity', () {
    test('maps the channel to the type and names the person', () {
      final a = WfCrm.outcomeActivity(CrmChannel.whatsapp, clientRef: 'r1', outcome: '  Sent the price list ', result: 'Interested', leadId: 'L', name: 'Ali Raza');
      expect(a, {'clientRef': 'r1', 'type': 'whatsapp', 'subject': 'WhatsApp to Ali Raza', 'done': true, 'outcome': 'Sent the price list',
        'result': 'Interested', 'leadId': 'L', 'dealId': null, 'contactId': null});
      expect(WfCrm.outcomeActivity(CrmChannel.call, clientRef: 'r2', outcome: '', name: 'X')['outcome'], isNull);
      expect(WfCrm.outcomeActivity(CrmChannel.email, clientRef: 'r3', outcome: 'ok', name: 'X')['type'], 'email');
    });
    test('the default next step is a follow-up call tomorrow at 10:00 with the phone offset', () {
      final n = WfCrm.defaultNext('Ali', DateTime(2026, 10, 4, 18, 30));
      expect(n['type'], 'call');
      expect(n['subject'], 'Follow-up call with Ali');
      expect('${n['plannedAt']}', startsWith('2026-10-05T10:00:00'));
      expect(RegExp(r'[+-]\d{2}:\d{2}$').hasMatch('${n['plannedAt']}'), isTrue);
    });
  });

  group('phones and reminders', () {
    test('wa.me digits: local numbers get the country code, international ones stay', () {
      expect(WfCrm.waDigits('0300-1234567', WfCrm.callingCodeOf('PK')), '923001234567');
      expect(WfCrm.waDigits('+971 50 123 4567', WfCrm.callingCodeOf('AE')), '971501234567');
      expect(WfCrm.waDigits('050 123 4567', WfCrm.callingCodeOf('AE')), '971501234567');
    });
    test('a reminder fires before the planned time, never in the past', () {
      final now = DateTime(2026, 10, 4, 9);
      expect(WfCrm.reminderAt(DateTime(2026, 10, 4, 10), 15, now), DateTime(2026, 10, 4, 9, 45));
      expect(WfCrm.reminderAt(DateTime(2026, 10, 4, 9, 10), 15, now), isNull);
      expect(WfCrm.reminderAt(DateTime(2026, 10, 5, 10), 1440, now), DateTime(2026, 10, 4, 10));
    });
    test('reminder ids stay in their own range and are stable', () {
      final id = WfCrm.reminderId('5f0c1d1e-0000-4000-8000-000000000001');
      expect(id, greaterThanOrEqualTo(700000000));
      expect(id, lessThan(800000000));
      expect(WfCrm.reminderId('5f0c1d1e-0000-4000-8000-000000000001'), id);
    });
  });

  group('offline visits', () {
    test('the phone keeps what it needs to check out later; the check-out names the check-in until its id is known', () {
      final v = WfCrm.openVisitOf({'clientRef': 'ref-1', 'subject': 'Visit', 'customer': 'Shop Owner', 'at': '2026-10-04T05:00:00Z', 'contactId': 'C1', 'lat': 1, 'lng': 2});
      expect(v['ref'], 'ref-1');
      expect(v['customer'], 'Shop Owner');
      expect(v.containsKey('lat'), isFalse);
      expect(WfFieldOps.refPath('ref-1'), '{ref:ref-1}');
      expect('/crm/visits/${WfFieldOps.refPath('ref-1')}/check-out', '/crm/visits/{ref:ref-1}/check-out');
    });
    test('ISO times carry the offset the server needs', () {
      final s = WfCrm.isoWithOffset(DateTime(2026, 1, 2, 3, 4, 5));
      expect(s, startsWith('2026-01-02T03:04:05'));
      expect(RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$').hasMatch(s), isTrue);
    });
  });

  group('sign-out (send-only pass)', () {
    test('every lead / contact / activity / completion carries recordedAt = when it was made (UTC); a re-send keeps it', () {
      final now = DateTime.utc(2026, 10, 4, 9, 30, 15);
      final b = WfCrm.withRecordedAt({'clientRef': 'r1', 'fullName': 'Ali'}, now);
      expect(b['recordedAt'], '2026-10-04T09:30:15.000Z');
      expect(b['clientRef'], 'r1');
      final again = WfCrm.withRecordedAt(b, DateTime.utc(2026, 10, 5));
      expect(again['recordedAt'], '2026-10-04T09:30:15.000Z');
      final local = WfCrm.withRecordedAt({}, DateTime(2026, 10, 4, 14, 30));
      expect(DateTime.parse('${local['recordedAt']}').isAtSameMomentAs(DateTime(2026, 10, 4, 14, 30)), isTrue);
    });
    test('CRM records are captured at a sign-out like Field Operations; reads and other changes are not', () {
      const id = '5f0c1d1e-0000-4000-8000-000000000001';
      for (final p in ['/crm/leads', '/crm/contacts', '/crm/activities', '/crm/visits/check-in', '/crm/activities/$id/complete',
          '/crm/visits/$id/check-out', '/crm/visits/{ref:abc-1}/check-out', '/field-ops/visits']) {
        expect(WfOutbox.isCaptured(p), isTrue, reason: p);
      }
      for (final p in ['/crm/leads/$id/status', '/crm/deals/$id/won', '/crm/home', '/crm/activities/$id/cancel']) {
        expect(WfOutbox.isCaptured(p), isFalse, reason: p);
      }
    });
  });
}
