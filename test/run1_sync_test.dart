import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/sync_status_card_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/developer_options_check_service.dart';
import 'package:GPS_Workforce_Monitor/Services/sync_report_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';
import 'package:GPS_Workforce_Monitor/ui/sync_streams.dart';

// Test run 1, area "Sync & server" + Work-Force #4, #5, #6, #7, #10.
void main() {
  group('Work-Force #5: signed punch', () {
    test('canonical JSON sorts keys at every level and has no spaces', () {
      expect(WfEvidence.canonicalJson({'b': 1, 'a': {'d': null, 'c': true}, 'e': [2, 'x']}),
          '{"a":{"c":true,"d":null},"b":1,"e":[2,"x"]}');
    });

    test('punch text holds exactly the punch fields; hash is SHA-256 hex of the text', () {
      final f = WfEvidence.punchFields(
        clientRef: 'r1', atUtc: '2026-10-10T06:00:00.000Z', lat: 31.5, lng: 74.3, accuracy: 12.0, mock: false,
        deviceId: 'abcd', timeEvidence: {'bootId': 7, 'elapsedMs': 5000.0, 'anchor': {'x': 1}},
      );
      expect(f.keys.toSet(), {'clientRef', 'at', 'lat', 'lng', 'accuracy', 'mock', 'deviceId', 'bootId', 'elapsedMs'});
      expect(f['bootId'], '7');
      expect(f['elapsedMs'], 5000);
      final s = WfEvidence.signedText(f);
      expect(s['evidence'],
          '{"accuracy":12.0,"at":"2026-10-10T06:00:00.000Z","bootId":"7","clientRef":"r1","deviceId":"abcd",'
          '"elapsedMs":5000,"lat":31.5,"lng":74.3,"mock":false}');
      expect(s['evidenceHash'], sha256.convert(utf8.encode(s['evidence']!)).toString());
      expect(s['evidenceHash'], hasLength(64));
    });

    test('same record → same text and hash (a re-send is identical)', () {
      Map<String, String> one() => WfEvidence.signedText(WfEvidence.punchFields(clientRef: 'r', atUtc: 't'));
      expect(one(), one());
      expect(jsonDecode(one()['evidence']!)['bootId'], isNull);
    });

    test('only break events are punches; others keep evidence on the item', () {
      final brk = WfEvidence.liftToItem({'type': 'BREAK_END', 'data': {'evidence': {'bootId': '1', 'elapsedMs': 2}}});
      expect(brk['timeEvidence'], {'bootId': '1', 'elapsedMs': 2});
      final visit = WfEvidence.liftToItem({'type': 'VISIT_START', 'data': {'evidence': {'bootId': '1', 'elapsedMs': 2}}});
      expect(visit['evidence'], {'bootId': '1', 'elapsedMs': 2});
      expect(visit.containsKey('timeEvidence'), isFalse);
    });
  });

  group('Work-Force #10: recordedAt with evidence', () {
    test('added when missing, kept when set', () {
      final at = DateTime.utc(2026, 10, 10, 6, 20);
      expect(WfEvidence.withRecordedAt({'evidence': {}}, at)['recordedAt'], '2026-10-10T06:20:00.000Z');
      expect(WfEvidence.withRecordedAt({'recordedAt': 'x'}, at)['recordedAt'], 'x');
    });
  });

  group('Work-Force #6: accuracy of the record\'s own fix', () {
    final now = DateTime(2026, 10, 10, 11);
    test('same place, fresh → kept', () {
      expect(WfEvidence.fixFor(31.5, 74.3, {'lat': 31.5001, 'lng': 74.3001, 'accuracy': 9.5, 'mock': false, 'at': now}, now),
          {'accuracy': 9.5, 'mock': false});
    });
    test('another place, old fix or no accuracy → nothing', () {
      expect(WfEvidence.fixFor(31.5, 74.3, {'lat': 31.6, 'lng': 74.3, 'accuracy': 9.5, 'at': now}, now), isNull);
      expect(WfEvidence.fixFor(31.5, 74.3, {'lat': 31.5, 'lng': 74.3, 'accuracy': 9.5,
          'at': now.subtract(const Duration(minutes: 11))}, now), isNull);
      expect(WfEvidence.fixFor(31.5, 74.3, {'lat': 31.5, 'lng': 74.3, 'accuracy': 0, 'at': now}, now), isNull);
      expect(WfEvidence.fixFor(null, 74.3, {'lat': 31.5, 'lng': 74.3, 'accuracy': 5, 'at': now}, now), isNull);
    });
  });

  group('Work-Force #4: states only on change', () {
    test('unchanged state is not sent; a state being sent counts as sent', () {
      expect(WfApi.stateChanged(null, null, '{"on":true}'), isTrue);
      expect(WfApi.stateChanged('{"on":true}', null, '{"on":true}'), isFalse);
      expect(WfApi.stateChanged(null, '{"on":true}', '{"on":true}'), isFalse);
      expect(WfApi.stateChanged('{"on":true}', null, '{"on":false}'), isTrue);
      expect(WfApi.stateChanged('{"on":false}', '{"on":true}', '{"on":false}'), isTrue);
    });
    test('the offline queue does not repeat an unchanged state', () {
      expect(DeveloperOptionsCheckService.sameAsLastQueued([], {'developer_opions': 'on'}), isFalse);
      expect(DeveloperOptionsCheckService.sameAsLastQueued([{'developer_opions': 'on'}], {'developer_opions': 'on'}), isTrue);
      expect(DeveloperOptionsCheckService.sameAsLastQueued([{'developer_opions': 'off'}], {'developer_opions': 'on'}), isFalse);
    });
  });

  group('Work-Force #7: one SYNC_REPORT per sync', () {
    test('a sync_time already sent or in flight is not reported again', () {
      expect(SyncReportService.shouldReport('t1', null, {}), isTrue);
      expect(SyncReportService.shouldReport('t1', 't1', {}), isFalse);
      expect(SyncReportService.shouldReport('t1', 't0', {'t1'}), isFalse);
      expect(SyncReportService.shouldReport('t2', 't1', {}), isTrue);
    });
  });

  group('Sync details (S2, S3, S5, S7)', () {
    test('raw event names become plain words', () {
      expect(SyncStreams.plainWhat('APP_SESSION'), 'Time spent in the app');
      expect(SyncStreams.plainWhat('AUTO_TIME'), 'Automatic time setting');
      expect(SyncStreams.plainWhat('3 phone event(s)'), '3 phone status records');
      expect(SyncStreams.plainWhat('1 event(s)'), '1 phone status record');
      expect(SyncStreams.plainWhat('SOME_NEW_TYPE'), 'Some new type');
      expect(SyncStreams.plainWhat('Break start'), 'Break start');
    });

    test('generic validation message is said in plain words', () {
      expect(SyncStreams.plainReason({'message': 'Some fields are invalid', 'status': 400}),
          'Not accepted: the server found a mistake in this record');
      expect(SyncStreams.plainReason({'message': 'Too late', 'status': 409}), 'Not accepted: Too late');
    });

    test('only phone events of the fixed empty-event bug are cleared', () {
      Map<String, dynamic> e(String stream, int status, String when, [String msg = 'Some fields are invalid']) =>
          {'stream': stream, 'what': 'APP_SESSION', 'status': status, 'message': msg, 'when': when};
      expect(SyncStreams.isEmptyEventBugEntry(e('Phone events', 400, '2026-10-10T05:45:00.000Z')), isTrue);
      expect(SyncStreams.isEmptyEventBugEntry(e('Phone events', 400, '2026-10-10T07:00:00.000Z')), isFalse);
      expect(SyncStreams.isEmptyEventBugEntry(e('Breaks', 400, '2026-10-10T05:45:00.000Z')), isFalse);
      expect(SyncStreams.isEmptyEventBugEntry(e('Phone events', 409, '2026-10-10T05:45:00.000Z')), isFalse);
      expect(SyncStreams.isEmptyEventBugEntry(e('Phone events', 400, '2026-10-10T05:45:00.000Z', 'made before consent')), isFalse);
    });

    test('the usual queues are always listed, others when they wait', () {
      final l = SyncStreams.otherStreams({'Help Desk': 2, 'Signed-out phone': 1});
      expect(l.map((s) => s.title).take(SyncStreams.alwaysListed.length), SyncStreams.alwaysListed);
      expect(l.firstWhere((s) => s.title == 'Help Desk').waiting, 2);
      expect(l.firstWhere((s) => s.title == 'CRM').allSent, isTrue);
      expect(l.last.title, 'Signed-out phone');
    });

    test('home card names refused records and the waiting queues', () {
      expect(footerRefused(1), '1 record was not accepted by the server — see details');
      expect(footerRefused(3), '3 records were not accepted by the server — see details');
      expect(otherLine({'Battery': 1}), '1 other item waiting: Battery 1');
      expect(otherLine({'Help Desk': 2, 'Phone status': 1}), '3 other items waiting: Help Desk 2, Phone status 1');
    });
  });
}
