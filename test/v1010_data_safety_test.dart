import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refused.dart';
import 'package:GPS_Workforce_Monitor/ui/sync_streams.dart';

// v10.10 audit week 1: queued records are held, never deleted, while a module is off or the
// consent is missing; every drop is listed; the sync headline counts every queue.
void main() {
  group('hold decision', () {
    test('later answers are held', () {
      for (final s in [0, 401, 408, 423, 426, 429, 500, 503]) {
        expect(WfApi.isHold(s), isTrue, reason: '$s');
      }
    });
    test('consent missing is held; a 403 (module off / not in plan) is final (contract 16 Oct)', () {
      expect(WfApi.isHold(403, 'FEATURE_NOT_ENTITLED'), isFalse);
      expect(WfApi.isHold(403, 'MODULE_DISABLED'), isFalse);
      expect(WfApi.isHold(409, 'CONSENT_REQUIRED'), isTrue);
    });
    test('real refusals are final', () {
      expect(WfApi.isHold(400, 'VALIDATION_FAILED'), isFalse);
      expect(WfApi.isHold(409, 'AFTER_SIGN_OUT'), isFalse);
      // Phase 1 (Work-Force A9, 17 Oct): an ACCOUNT stop keeps the records (the phone signs out)
      expect(WfApi.isHold(403, 'EMPLOYEE_INACTIVE'), isTrue);
      expect(WfApi.isHold(403, 'TENANT_DEACTIVATED'), isTrue);
      expect(WfApi.isHold(403, 'FORBIDDEN'), isFalse);
      expect(WfApi.isHold(404), isFalse);
    });
    test('code and message are read from the body', () {
      final b = jsonEncode({'code': 'MODULE_DISABLED', 'message': 'Help Desk is off'});
      expect(WfApi.codeOf(b), 'MODULE_DISABLED');
      expect(WfApi.messageOf(b), 'Help Desk is off');
      expect(WfApi.codeOf('not json'), '');
      expect(WfApi.messageOf(''), '');
    });
  });

  group('refused list', () {
    test('keeps the newest entries up to the cap', () {
      var l = <String>[];
      for (var i = 0; i < 205; i++) {
        l = WfRefused.append(l, {'what': 'r$i'});
      }
      expect(l.length, WfRefused.cap);
      expect((jsonDecode(l.first) as Map)['what'], 'r5');
      expect((jsonDecode(l.last) as Map)['what'], 'r204');
    });
    // owner (19 Oct, errors): plain server words, else the app's text for the code, never a raw code
    test('label prefers the server message, then the code, then the status', () {
      expect(WfRefused.label({'message': 'Too late', 'code': 'X', 'status': 400}), 'Not accepted: Too late');
      expect(WfRefused.label({'message': '', 'code': 'AFTER_SIGN_OUT', 'status': 409}), 'Not accepted: could not be sent');
      expect(WfRefused.label({'status': 422}), 'Not accepted: could not be sent');
      expect(WfRefused.label({'code': 'NO_SHIFT', 'status': 400}), 'Not accepted: You have no shift right now.');
      expect(WfRefused.label({}), 'Not accepted: could not be sent');
    });
  });

  group('sync headline', () {
    const done = SyncStream(title: 'A');
    test('everything on the server only when nothing waits and nothing was refused', () {
      expect(SyncStreams.headline([done, done], 0), 'Everything is on the server');
    });
    test('a waiting queue outside attendance is counted', () {
      expect(SyncStreams.headline([done, const SyncStream(title: 'Help Desk', waiting: 2)], 0), '2 records waiting to be sent');
    });
    test('refused records are said', () {
      expect(SyncStreams.headline([done], 1), 'Nothing is waiting. 1 record was not accepted by the server.');
      expect(SyncStreams.headline([const SyncStream(title: 'P', refused: 2)], 1),
          'Nothing is waiting. 3 records were not accepted by the server.');
    });
    test('field-ops queue items go to the right stream', () {
      expect(SyncStreams.streamOfKind('hd_job'), 'Help Desk');
      expect(SyncStreams.streamOfKind('crm_visit'), 'CRM');
      expect(SyncStreams.streamOfKind('visit'), 'Field operations');
      expect(SyncStreams.streamOfKind(''), 'Field operations');
    });
  });
}
