// Audit 3 (16 Oct, server's final contract answers): hold / drop by status + code, the consent
// exempt list, device-logs outcome, /attendance/verify parsing.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_logs.dart';

void main() {
  group('hold vs drop', () {
    test('only 401, 409 CONSENT_REQUIRED, 426 and network / server trouble hold', () {
      for (final s in [0, 401, 408, 423, 426, 429, 500, 503]) {
        expect(WfApi.isHold(s), isTrue, reason: '$s');
      }
      expect(WfApi.isHold(409, 'CONSENT_REQUIRED'), isTrue);
      expect(WfApi.outcomeOf(409, '{"code":"CONSENT_REQUIRED"}'), 'keep');
    });
    test('any 403 is a final refusal of that record', () {
      for (final c in ['', 'MODULE_DISABLED', 'FEATURE_NOT_ENTITLED', 'NOT_YOURS', 'CONSENT_REQUIRED']) {
        expect(WfApi.isHold(403, c), isFalse, reason: c);
        expect(WfApi.outcomeOf(403, '{"code":"$c"}'), 'refused', reason: c);
      }
    });
    test('other 409s and AFTER_SIGN_OUT are final', () {
      expect(WfApi.isHold(409, 'MODULE_DISABLED'), isFalse);
      expect(WfApi.isHold(409, 'AFTER_SIGN_OUT'), isFalse);
      expect(WfApi.isHold(401, 'AFTER_SIGN_OUT'), isFalse);
      expect(WfApi.outcomeOf(400, '{"code":"VALIDATION_FAILED"}'), 'refused');
    });
  });

  group('consent exempt list', () {
    test('exactly auth/password, auth/sign-out, setup, consent, consent/shown', () {
      for (final p in ['/consent', '/consent/shown', '/auth/password', '/auth/sign-out', '/setup', '/consent?x=1']) {
        expect(WfApi.consentFreePath(p), isTrue, reason: p);
      }
      for (final p in ['/device/logs', '/device/logs?requestId=1', '/device', '/device/health', '/files', '/heartbeat',
          '/attendance/clock-in', '/events', '/locations', '/config', '/setupx', '/auth/other']) {
        expect(WfApi.consentFreePath(p), isFalse, reason: p);
      }
    });
    test('device logs: 409 CONSENT_REQUIRED holds, a 403 drops', () {
      expect(WfDeviceLogs.outcome(409, 'CONSENT_REQUIRED'), 'retry');
      expect(WfDeviceLogs.outcome(409, 'LOG_REQUEST_EXPIRED'), 'done');
      expect(WfDeviceLogs.outcome(403, 'MODULE_DISABLED'), 'done');
      expect(WfDeviceLogs.outcome(401), 'retry');
      expect(WfDeviceLogs.outcome(426), 'retry');
    });
  });

  group('/attendance/verify', () {
    test('the exact contract shape', () {
      const body = '{"found":[{"ref":"a","id":"1","event_type":"clock_in","at":"2026-10-16T08:00:00Z",'
          '"received_at":"2026-10-16T08:00:05Z"},{"ref":"b","id":"2","event_type":"clock_out","at":"2026-10-16T17:00:00Z","received_at":null}],'
          '"missing":["c"]}';
      final f = WfApi.verifyFound(body);
      expect(f.keys.toSet(), {'a', 'b'});
      expect(f['a'], '2026-10-16T08:00:05Z');
      expect(f['b'], '2026-10-16T17:00:00Z');
      expect(f.containsKey('c'), isFalse);
    });
    test('missing wins, bad bodies are empty', () {
      expect(WfApi.verifyFound('{"found":[{"ref":"a"}],"missing":["a"]}'), isEmpty);
      expect(WfApi.verifyFound('{"found":[],"missing":[]}'), isEmpty);
      expect(WfApi.verifyFound('not json'), isEmpty);
      expect(WfApi.verifyFound('[]'), isEmpty);
    });
  });
}
