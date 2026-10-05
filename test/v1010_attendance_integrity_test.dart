// v10.10 (audit P10/G2): a record's clientRef must be fixed when the record is made and never
// change between tries. Today WfApi.ref() reads WfIds.employeeId at SEND time, so a try made
// before WfIds.load() (isolate, early start-up, after resetMemory) gives a different ref than a
// later try — the server then stores the same clock-in twice.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  group('clientRef is fixed per record', () {
    const seed = 'in|METAX1-ATD-EMP-0007-05-Oct-26-001|05-Oct-26|09:00:00 AM';

    test('the same record gives the same ref whether or not the employee id is loaded yet', () {
      WfIds.employeeId = null;
      final early = WfApi.ref(seed);
      WfIds.employeeId = '22222222-bbbb-4bbb-8bbb-000000000007';
      final later = WfApi.ref(seed);
      expect(later, early, reason: 'a retry must never change the clientRef');
    });
  });
}
