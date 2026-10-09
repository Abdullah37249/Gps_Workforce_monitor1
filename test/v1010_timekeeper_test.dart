import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

// v10.10 (D-117, MOBILE_API §27): Timekeeper — rules, batches, photos per mark / group photo,
// per-mark results, marks waiting on the phone.
void main() {
  final ph = FoPhoto(Uint8List.fromList([1, 2, 3]), DateTime.utc(2026, 10, 9, 8));
  TkMark mk(String id, {bool pending = false, FoPhoto? photo, String kind = 'in'}) =>
      TkMark(TkPerson(id, 'P$id', 'C$id', pending: pending), kind, 'ref-$id', DateTime.utc(2026, 10, 9, 8), photo: photo);

  group('rules', () {
    test('defaults: photo at clock-in required', () {
      const r = TkRules();
      expect(r.photoFor('in'), isTrue);
      expect(r.photoFor('out'), isFalse);
      expect(TkRules.fromJson(null).photoAtIn, isTrue);
    });
    test('read from the server exactly', () {
      final r = TkRules.fromJson({'photoAtIn': false, 'photoAtOut': true, 'groupPhoto': true, 'siteCheck': 'off', 'maxBackdateHours': 4, 'markAllPresent': false});
      expect(r.photoFor('in'), isFalse);
      expect(r.photoFor('out'), isTrue);
      expect(r.groupPhoto, isTrue);
      expect(r.siteCheck, 'off');
      expect(r.maxBackdateHours, 4);
      expect(r.markAllPresent, isFalse);
    });
  });

  test('batches of at most 200', () {
    final l = List.generate(450, (i) => i);
    final b = WfTimekeeper.batches(l);
    expect(b.map((x) => x.length).toList(), [200, 200, 50]);
    expect(b.expand((x) => x).toList(), l);
    expect(WfTimekeeper.batches(<int>[]), isEmpty);
  });

  group('batch body', () {
    test('each mark its own photo slot; pending wager by requestId', () {
      final (body, photos) = WfTimekeeper.batchBody([mk('1', photo: ph), mk('2', pending: true, photo: ph)],
          lat: 31.5, lng: 74.3, accuracyM: 8, siteId: 's1');
      final marks = body['marks'] as List;
      expect(marks[0]['personId'], '1');
      expect(marks[1]['requestId'], '2');
      expect(marks[1].containsKey('personId'), isFalse);
      expect(marks[0]['lat'], 31.5);
      expect(marks[0]['siteId'], 's1');
      expect(marks[0]['recordedAt'], '2026-10-09T08:00:00.000Z');
      expect(photos.map((p) => p.$2).toList(), ['photoFileId@0', 'photoFileId@1']);
      expect(photos.every((p) => p.$1 == 'tk_photo'), isTrue);
    });
    test('group photo: one upload for every mark', () {
      final (body, photos) = WfTimekeeper.batchBody([mk('1'), mk('2'), mk('3')], groupPhoto: ph);
      expect(photos.length, 1);
      expect(photos.single.$2, 'photoFileId@*');
      WfFieldOps.putFileId(body, 'photoFileId@*', 'F1');
      expect([for (final m in body['marks'] as List) m['photoFileId']], ['F1', 'F1', 'F1']);
    });
    test('a per-mark photo id lands in its own mark only', () {
      final (body, _) = WfTimekeeper.batchBody([mk('1'), mk('2')]);
      WfFieldOps.putFileId(body, 'photoFileId@1', 'F2');
      final marks = body['marks'] as List;
      expect(marks[0]['photoFileId'], isNull);
      expect(marks[1]['photoFileId'], 'F2');
    });
    test('no position: no lat / lng sent', () {
      final (body, _) = WfTimekeeper.batchBody([mk('1')]);
      expect((body['marks'] as List).first.containsKey('lat'), isFalse);
    });
  });

  test('results mapped per clientRef, never all-or-nothing', () {
    final m = WfTimekeeper.mapResults({'results': [
      {'clientRef': 'a', 'ok': true, 'id': 'x', 'flags': ['outside_site']},
      {'clientRef': 'b', 'ok': false, 'error': {'code': 'ALREADY_IN', 'message': 'Already in'}},
      {'clientRef': 'c', 'ok': true, 'duplicate': true},
    ]});
    expect(m['a']!.ok, isTrue);
    expect(m['a']!.flags, ['outside_site']);
    expect(m['b']!.ok, isFalse);
    expect(m['b']!.code, 'ALREADY_IN');
    expect(m['c']!.duplicate, isTrue);
    expect(WfTimekeeper.errorWords('NOT_YOUR_CREW', null), 'Not in your crew on that day');
    expect(WfTimekeeper.errorWords('X', 'Server text'), 'Server text');
    expect(WfTimekeeper.flagWords('state_conflict'), 'HR to check');
  });

  group('crew', () {
    final rows = [
      {'id': '1', 'full_name': 'Ali', 'code': 'E1', 'state': 'not_marked'},
      {'id': '2', 'full_name': 'Bilal', 'code': 'E2', 'state': 'in'},
      {'id': 'r3', 'full_name': 'Chand', 'code': '', 'state': 'not_marked', 'pending': true},
      {'id': '4', 'full_name': 'Dawood', 'code': 'E4', 'state': 'on_leave'},
    ];
    test('marks waiting on the phone show as their new state', () {
      final w = WfTimekeeper.withWaiting(rows, {'1': 'in', '2': 'out'});
      expect(w[0]['state'], 'in');
      expect(w[0]['_waiting'], isTrue);
      expect(w[1]['state'], 'out');
      expect(w[2].containsKey('_waiting'), isFalse);
    });
    test('mark all present: not-marked people, pending wagers too, none waiting', () {
      final w = WfTimekeeper.withWaiting(rows, {'1': 'in'});
      expect(WfTimekeeper.notMarked(w).map((r) => r['id']).toList(), ['r3']);
      expect(WfTimekeeper.notMarked(rows).map((r) => r['id']).toList(), ['1', 'r3']);
    });
    test('allowed actions follow the state', () {
      expect(WfTimekeeper.canMarkIn('not_marked'), isTrue);
      expect(WfTimekeeper.canMarkIn('in'), isFalse);
      expect(WfTimekeeper.canMarkOut('in'), isTrue);
      expect(WfTimekeeper.canMarkOut('on_leave'), isFalse);
    });
    test('offline search', () {
      expect(WfTimekeeper.filter(rows, 'bil').single['id'], '2');
      expect(WfTimekeeper.filter(rows, 'E4').single['id'], '4');
      expect(WfTimekeeper.filter(rows, '').length, 4);
    });
  });

  test('queue items of the timekeeper are their own stream', () {
    expect(WfFieldOps.streamOf('tk_marks'), 'Timekeeper');
    expect(WfFieldOps.streamOf('tk_wager'), 'Timekeeper');
    expect(WfFieldOps.streamOf('visit'), 'Field operations');
  });

  group('contract answers', () {
    test('an unsent wager is marked by requestRef (plain clientRef, no {ref})', () {
      final m = TkMark(const TkPerson('cr-9', 'New', '', pending: true, requestRef: 'cr-9'), 'in', 'm1', DateTime.utc(2026, 10, 9));
      final (body, _) = WfTimekeeper.batchBody([m]);
      final row = (body['marks'] as List).single as Map;
      expect(row['requestRef'], 'cr-9');
      expect(row.containsKey('requestId'), isFalse);
      expect(row.containsKey('personId'), isFalse);
    });
    test('unsent wagers show in the crew, oldest first', () {
      final rows = WfTimekeeper.unsentWagers([
        {'kind': 'tk_wager', 'body': {'clientRef': 'b', 'fullName': 'Second'}},
        {'kind': 'tk_marks', 'body': {}},
        {'kind': 'tk_wager', 'body': {'clientRef': 'a', 'fullName': 'First'}},
      ]);
      expect(rows.map((r) => r['id']).toList(), ['a', 'b']);
      expect(rows.first['pending'], isTrue);
      expect(TkPerson.of(rows.first).requestRef, 'a');
      expect(WfTimekeeper.notMarked(rows).length, 2);
    });
    test('local requests already on the server are not shown twice', () {
      final left = WfTimekeeper.unsentRequests([{'clientRef': 'a'}, {'clientRef': 'b'}], [{'client_ref': 'a'}]);
      expect(left.map((e) => e['clientRef']).toList(), ['b']);
    });
    test('REQUEST_NOT_FOUND marks stay queued, photo slots renumbered', () {
      final keep = WfFieldOps.tkKeep('{"results":[{"clientRef":"m0","ok":true},{"clientRef":"m1","ok":false,"error":{"code":"REQUEST_NOT_FOUND"}},{"clientRef":"m2","ok":false,"error":{"code":"NOT_TIMEKEEPER"}}]}');
      expect(keep, {'m1'});
      final item = WfFieldOps.tkKeepItem({
        'kind': 'tk_marks',
        'body': {'clientRef': 'm0', 'marks': [{'clientRef': 'm0'}, {'clientRef': 'm1'}, {'clientRef': 'm2'}]},
        'photos': [{'field': 'photoFileId@0', 'fileId': 'F0'}, {'field': 'photoFileId@1', 'fileId': 'F1'}, {'field': 'photoFileId@*', 'fileId': 'G'}],
      }, keep);
      final b = item['body'] as Map;
      expect([for (final m in b['marks'] as List) m['clientRef']], ['m1']);
      expect(b['clientRef'], 'm1');
      expect([for (final p in item['photos'] as List) p['field']], ['photoFileId@0', 'photoFileId@*']);
      expect((item['photos'] as List).first['fileId'], 'F1');
    });
    test('role ended is recognised from a 403 NOT_TIMEKEEPER', () {
      expect(WfTimekeeper.isRoleEnded(const WfApiError(403, 'NOT_TIMEKEEPER', 'x')), isTrue);
      expect(WfTimekeeper.isRoleEnded(const WfApiError(403, 'MODULE_DISABLED', 'x')), isFalse);
    });
  });

  group('live-server corrections', () {
    test('photo url joined with the host, no doubled prefix', () {
      expect(WfTimekeeper.absoluteUrl('/api/v1/mobile/timekeeper/people/7/photo', 'https://h.example/api/v1/mobile'),
          'https://h.example/api/v1/mobile/timekeeper/people/7/photo');
      expect(WfTimekeeper.absoluteUrl('https://x/y.jpg', 'https://h/api/v1/mobile'), 'https://x/y.jpg');
      expect(WfTimekeeper.photoUrl({'id': '1', '_unsentWager': true}), isNull);
    });
    test('leave words', () {
      expect(WfTimekeeper.leaveWords({'type': 'Sick', 'half': 'first'}), 'Sick (first half)');
      expect(WfTimekeeper.leaveWords({'type': 'Annual'}), 'Annual');
      expect(WfTimekeeper.leaveWords(null), '');
    });
  });
}
