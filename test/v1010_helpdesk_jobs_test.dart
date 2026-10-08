import 'dart:ui';

import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_signature_pad.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';
import 'package:flutter_test/flutter_test.dart';

// v10.10 (HD 3, MOBILE_API §26.7–26.8): Help Desk customer assets and field jobs — the pure parts.
void main() {
  group('request bodies', () {
    test('check-in with a fix sends position, accuracy and mock', () {
      final b = WfHelpDesk.checkInBody('r1', lat: 31.5, lng: 74.3, accuracyM: 12.345, mock: true);
      expect(b, {'clientRef': 'r1', 'lat': 31.5, 'lng': 74.3, 'accuracyM': 12.3, 'mock': true});
    });

    test('check-in without a fix (or 0,0) is still sent — the server flags no_location', () {
      expect(WfHelpDesk.checkInBody('r2'), {'clientRef': 'r2'});
      expect(WfHelpDesk.checkInBody('r3', lat: 0, lng: 0, accuracyM: 5), {'clientRef': 'r3'});
      expect(WfHelpDesk.checkInBody('r4', lat: 1, lng: 2, mock: false).containsKey('mock'), isFalse);
    });

    test('done check-out: signer name, no reason; the signature file id is added by the queue', () {
      final b = WfHelpDesk.checkOutBody('c1', outcome: 'done', note: '  fixed  ', reason: 'ignored', signerName: ' Ali ');
      expect(b, {'clientRef': 'c1', 'outcome': 'done', 'note': 'fixed', 'signerName': 'Ali'});
    });

    test('not done check-out carries the reason and no signer', () {
      final b = WfHelpDesk.checkOutBody('c2', outcome: 'not_done', reason: ' not home ', signerName: 'Ali', lat: 1.5, lng: 2.5);
      expect(b, {'clientRef': 'c2', 'outcome': 'not_done', 'reason': 'not home', 'lat': 1.5, 'lng': 2.5});
    });

    test('job photos go as a LIST of file ids, a signature as one id', () {
      expect(WfFieldOps.isListField('fileIds'), isTrue);
      expect(WfFieldOps.isListField('photoFileIds'), isTrue);
      expect(WfFieldOps.isListField('signatureFileId'), isFalse);
    });

    test('job steps are kept for the send-only sender at a sign-out', () {
      const id = '0f8fad5b-d9cb-469f-a165-70867728950e';
      for (final step in ['on-the-way', 'check-in', 'photos', 'parts', 'check-out']) {
        expect(WfOutbox.isCaptured('/helpdesk/jobs/$id/$step'), isTrue, reason: step);
      }
      expect(WfOutbox.isCaptured('/helpdesk/jobs/$id/parts/$id/remove'), isTrue);
      expect(WfOutbox.isCaptured('/helpdesk/jobs/$id/parts/{ref:abc-1}/remove'), isTrue);
      expect(WfOutbox.isCaptured('/helpdesk/jobs/$id/delete'), isFalse);
    });
  });

  group('check-out rules', () {
    test('not done needs a reason', () {
      expect(WfHelpDesk.checkOutError(outcome: 'not_done', reason: ' ', signatureNeeded: true), isNotNull);
      expect(WfHelpDesk.checkOutError(outcome: 'not_done', reason: 'closed', signatureNeeded: true), isNull);
    });

    test('done needs the signature and the signer when the company asks for it', () {
      expect(WfHelpDesk.checkOutError(outcome: 'done', signatureNeeded: true), 'Ask the customer to sign');
      expect(WfHelpDesk.checkOutError(outcome: 'done', signatureNeeded: true, hasSignature: true, signerName: ''), isNotNull);
      expect(WfHelpDesk.checkOutError(outcome: 'done', signatureNeeded: true, hasSignature: true, signerName: 'Ali'), isNull);
      expect(WfHelpDesk.checkOutError(outcome: 'done', signatureNeeded: false), isNull);
    });

    test('an unknown outcome is refused', () {
      expect(WfHelpDesk.checkOutError(outcome: 'maybe', signatureNeeded: false), isNotNull);
    });
  });

  group('words', () {
    test('distance', () {
      expect(WfHelpDesk.distanceLabel(null), '');
      expect(WfHelpDesk.distanceLabel(48.4), '48 m');
      expect(WfHelpDesk.distanceLabel(1234), '1.2 km');
      expect(WfHelpDesk.distanceLabel(15600), '16 km');
    });

    test('check-in answer: distance then flags', () {
      expect(WfHelpDesk.checkInSummary({'distanceM': 320, 'flags': ['outside_radius', 'mock']}),
          '320 m from the customer · Outside the customer\'s area · Fake GPS detected');
      expect(WfHelpDesk.checkInSummary({'flags': ['no_location']}), 'No location');
      expect(WfHelpDesk.checkInSummary({}), '');
    });

    test('flags: known words, warning ones, unknown passed through', () {
      expect(WfHelpDesk.flagLabel('no_place'), 'Customer has no saved location');
      expect(WfHelpDesk.flagLabel('late_arrival'), 'Arrived late');
      expect(WfHelpDesk.flagLabel('some_new_flag'), 'some new flag');
      expect(WfHelpDesk.flagIsWarning('outside_radius'), isTrue);
      expect(WfHelpDesk.flagIsWarning('offline'), isFalse);
    });

    test('warranty', () {
      expect(WfHelpDesk.warrantyLabel('active'), ('Under warranty', 'good'));
      expect(WfHelpDesk.warrantyLabel('soon').$2, 'warn');
      expect(WfHelpDesk.warrantyLabel('expired').$2, 'bad');
      expect(WfHelpDesk.warrantyLabel(null).$1, 'No warranty');
    });

    test('asset name from a list item and from the ticket\'s asset_* fields', () {
      expect(WfHelpDesk.assetName({'name': 'Router', 'model': 'AX3000', 'serial_no': 'SN1'}), 'Router · AX3000 · S/N SN1');
      expect(WfHelpDesk.assetName({'asset_name': 'ONU', 'asset_code': 'AS-1'}, prefix: 'asset_'), 'ONU');
      expect(WfHelpDesk.assetName({'asset_code': 'AS-2'}, prefix: 'asset_'), 'AS-2');
    });

    test('job window', () {
      final today = DateTime(2026, 10, 8);
      expect(WfHelpDesk.jobWindow({'planned_date': '2026-10-08', 'window_start': '10:00', 'window_end': '12:00'}, today), 'Today 10:00–12:00');
      expect(WfHelpDesk.jobWindow({'planned_date': '2026-10-09', 'window_start': '14:00'}, today), 'Fri 9 Oct 14:00');
      expect(WfHelpDesk.jobWindow({}, today), '');
    });

    test('status labels', () {
      expect(WfHelpDesk.jobStatusLabel('checked_in'), 'On site');
      expect(WfHelpDesk.jobStatusLabel('xyz'), 'xyz');
    });
  });

  group('offline: the saved job follows the steps saved on the phone', () {
    final planned = <String, dynamic>{
      'id': 'j1', 'status': 'planned', 'photo_count': 0, 'part_count': 0, 'parts': [],
      'can': {'onTheWay': true, 'checkIn': true, 'work': false, 'checkOut': false},
    };

    test('on the way → check in → work → check out', () {
      var j = WfHelpDesk.applyLocalStep(planned, 'on-the-way');
      expect(j['status'], 'on_the_way');
      expect(WfHelpDesk.can(j, 'checkIn'), isTrue);
      expect(WfHelpDesk.can(j, 'onTheWay'), isFalse);
      j = WfHelpDesk.applyLocalStep(j, 'check-in');
      expect(j['status'], 'checked_in');
      expect(WfHelpDesk.can(j, 'work'), isTrue);
      expect(WfHelpDesk.can(j, 'checkOut'), isTrue);
      j = WfHelpDesk.applyLocalStep(j, 'photos', {'_count': 2});
      expect(j['photo_count'], 2);
      j = WfHelpDesk.applyLocalStep(j, 'parts', {'clientRef': 'p1', 'name': 'Cable', 'qty': 3, 'unit': 'm'});
      expect(j['part_count'], 1);
      expect((j['parts'] as List).single['id'], '{ref:p1}');
      j = WfHelpDesk.applyLocalStep(j, 'part-removed', {'partId': '{ref:p1}'});
      expect(j['part_count'], 0);
      expect(j['parts'], isEmpty);
      j = WfHelpDesk.applyLocalStep(j, 'check-out', {'outcome': 'not_done'});
      expect(j['status'], 'not_done');
      expect(['onTheWay', 'checkIn', 'work', 'checkOut'].any((k) => WfHelpDesk.can(j, k)), isFalse);
    });

    test('removing an unknown part changes nothing; the original map is not changed', () {
      final j = WfHelpDesk.applyLocalStep({...planned, 'part_count': 1, 'parts': [{'id': 'x'}]}, 'part-removed', {'partId': 'y'});
      expect(j['part_count'], 1);
      expect(planned['status'], 'planned');
    });
  });

  group('signature', () {
    test('a tap is not a signature', () {
      final c = HdSignatureController()..start(const Offset(1, 1));
      expect(c.isEmpty, isFalse);
      expect(c.hasSignature(), isFalse);
      for (var i = 0; i < 10; i++) {
        c.add(Offset(2.0 + i * 5, 3.0 + i));
      }
      expect(c.hasSignature(), isTrue);
      c.clear();
      expect(c.isEmpty, isTrue);
    });

    testWidgets('exported as a PNG well under 2 MB, longest side ≤ 1000 px', (tester) async {
      final strokes = [
        [for (var i = 0; i < 200; i++) Offset(i * 3.0, 100 + 60 * ((i % 20) / 20))],
        [for (var i = 0; i < 100; i++) Offset(50 + i * 4.0, 40 + i * 1.2)],
      ];
      final png = await tester.runAsync(() => hdSignaturePng(strokes, const Size(720, 400)));
      expect(png, isNotNull);
      expect(png!.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      expect(png.length, lessThan(2 * 1024 * 1024));
      // IHDR width / height (big-endian at bytes 16–23)
      final w = (png[16] << 24) | (png[17] << 16) | (png[18] << 8) | png[19];
      final h = (png[20] << 24) | (png[21] << 16) | (png[22] << 8) | png[23];
      expect(w, 1000);
      expect(h, 556);
    });

    testWidgets('nothing drawn → nothing to send', (tester) async {
      expect(await tester.runAsync(() => hdSignaturePng(const [], const Size(300, 200))), isNull);
      expect(await tester.runAsync(() => hdSignaturePng([[]], const Size(300, 200))), isNull);
    });
  });
}
