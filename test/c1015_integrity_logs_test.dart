import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_logs.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_integrity.dart';

void main() {
  group('Contract (15 Oct): checks body', () {
    test('native tests + punch fix', () {
      final c = WfIntegrity.checksBody(
          {'root': false, 'emulator': true, 'clone': false, 'androidSdk': 33, 'rootSignals': []},
          mock: false, accuracyM: 12.5);
      expect(c, {'root': false, 'emulator': true, 'clone': false, 'androidSdk': 33, 'mock': false, 'accuracyM': 12.5});
    });
    test('unknown tests are left out', () {
      expect(WfIntegrity.checksBody(null), isEmpty);
      expect(WfIntegrity.checksBody(null, satellites: -1, accuracyM: 0), isEmpty);
      expect(WfIntegrity.checksBody(null, satellites: 7), {'satellites': 7});
    });
  });

  group('Contract (15 Oct): ROOT / EMULATOR / CLONE states', () {
    test('bodies carry detected + signals', () {
      final b = WfIntegrity.stateBodies({'root': true, 'rootSignals': ['su_binary'], 'emulator': false, 'clone': true, 'cloneSignals': ['user_999']});
      expect(b['ROOT'], {'detected': true, 'signals': ['su_binary']});
      expect(b['EMULATOR'], {'detected': false, 'signals': <String>[]});
      expect(b['CLONE'], {'detected': true, 'signals': ['user_999']});
    });
    test('same state is not sent twice', () {
      final v = jsonEncode({'detected': true, 'signals': ['su_binary']});
      expect(WfApi.stateChanged(v, null, v), isFalse);
      expect(WfApi.stateChanged(v, null, jsonEncode({'detected': false, 'signals': []})), isTrue);
    });
  });

  group('Contract (15 Oct): log masking', () {
    test('emails, phones, CNIC, tokens, passwords, coordinates', () {
      final m = WfDeviceLogs.mask('user ali@x.com +923001234567 0300-1234567 35202-1234567-1 3520212345671 '
          'Authorization: Bearer abc.def-123 password=hunter2 "token":"zzz" lat=24.8612345 lng=67.0011223');
      expect(m, isNot(contains('ali@x.com')));
      expect(m, isNot(contains('923001234567')));
      expect(m, isNot(contains('1234567')));
      expect(m, isNot(contains('abc.def-123')));
      expect(m, isNot(contains('hunter2')));
      expect(m, isNot(contains('zzz')));
      expect(m, contains('24.86'));
      expect(m, isNot(contains('24.861')));
      expect(m, contains('67.00'));
    });
    test('plain text is kept', () {
      expect(WfDeviceLogs.mask('💓 [HEARTBEAT] configVersion=v7'), '💓 [HEARTBEAT] configVersion=v7');
    });
  });

  group('Contract (15 Oct): log file', () {
    test('gzip with summary and masked lines', () {
      final gz = WfDeviceLogs.buildGzip({'model': 'X'}, ['a@b.co said hi']);
      final text = utf8.decode(gzip.decode(gz));
      expect(text, contains('# summary'));
      expect(text, contains('***@*** said hi'));
    });
    test('over the limit → oldest lines dropped', () {
      final lines = List.generate(3000, (i) => 'line $i ${'x' * 50}$i${DateTime(2026).add(Duration(seconds: i))}');
      final gz = WfDeviceLogs.buildGzip({}, lines, limit: 4000);
      expect(gz.length, lessThanOrEqualTo(4000));
      expect(utf8.decode(gzip.decode(gz)), contains('line 2999'));
    });
    test('ring keeps the last 2000 lines', () {
      WfDeviceLogs.clear();
      for (var i = 0; i < 2100; i++) {
        WfDeviceLogs.add('l$i');
      }
      expect(WfDeviceLogs.lines.length, WfDeviceLogs.maxLines);
      expect(WfDeviceLogs.lines.first, endsWith(' l100'));
    });
    test('server answers: dropped vs retried', () {
      for (final s in [200, 400, 404, 409]) {
        expect(WfDeviceLogs.outcome(s), 'done');
      }
      for (final s in [401, 500, 503]) {
        expect(WfDeviceLogs.outcome(s), 'retry');
      }
    });
  });
}
