// v10.10 (audit P10/G2): a record's clientRef must be fixed when the record is made and never
// change between tries. Today WfApi.ref() reads WfIds.employeeId at SEND time, so a try made
// before WfIds.load() (isolate, early start-up, after resetMemory) gives a different ref than a
// later try — the server then stores the same clock-in twice.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  group('clientRef is fixed per record', () {
    const seed = 'in|METAX1-ATD-EMP-0007-05-Oct-26-001|05-Oct-26|09:00:00 AM';

    test('no ref is made before the employee id is known (the try waits instead)', () {
      WfIds.employeeId = null;
      expect(() => WfApi.ref(seed), throwsA(isA<WfNoIdentity>()));
    });

    test('once known, every try of the same record gives the same ref', () {
      WfIds.employeeId = '22222222-bbbb-4bbb-8bbb-000000000007';
      expect(WfApi.ref(seed), WfApi.ref(seed));
    });

    test('records queued before 9.5 keep their old ref (a re-send still matches the server)', () {
      const old = 'in|METAX1-ATD-EMP-00-01-Oct-26-001';
      WfIds.employeeId = null;
      final a = WfApi.ref(old);
      WfIds.employeeId = '22222222-bbbb-4bbb-8bbb-000000000007';
      expect(WfApi.ref(old), a);
    });

    test('WfNoIdentity is a SocketException, so every sender keeps the record queued', () {
      expect(const WfNoIdentity(), isA<SocketException>());
    });
  });

  group('which answers keep a record queued (Mobile API §3.2)', () {
    test('no answer, 408, 429 and 5xx are "later"', () {
      for (final c in [0, 408, 429, 500, 502, 503]) {
        expect(WfApi.isLater(c), isTrue, reason: '$c');
      }
    });
    test('401 / 423 / 426 keep the data (sign in, frozen, update)', () {
      for (final c in [401, 423, 426]) {
        expect(WfApi.isLater(c), isTrue, reason: '$c');
      }
    });
    test('other 4xx are final', () {
      for (final c in [400, 403, 404, 409, 413, 422]) {
        expect(WfApi.isLater(c), isFalse, reason: '$c');
      }
    });
  });
}
