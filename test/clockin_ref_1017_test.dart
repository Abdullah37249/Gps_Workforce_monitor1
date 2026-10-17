// 17 Oct (Work-Force): one clock-in = one clientRef for ever. A sign-out wipe removed
// wf_ref_v2_since; made again after an open clock-in, the verify used another ref and the re-send
// was stored as a second (offline) clock-in.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_wipe.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = 'METAX1-ATD-EMP-0009-17-Oct-26-001', date = '10/17/2026', time = '12:32:04';

  test('the wipe keeps the ref-v2 date', () {
    expect(WfWipe.keepKeys, contains(WfApi.kRefV2Since));
  });

  test('the wipe keeps the punch chain (seq and last hash continue on this install)', () {
    expect(WfWipe.keepKeys, contains(WfEvidence.kChain));
  });

  test('a seed first sent is used again after the ref-v2 date moves past the clock-in', () async {
    SharedPreferences.setMockInitialValues({WfApi.kRefV2Since: '2026-10-17T09:00:00.000'});
    await WfApi.loadRefV2();
    final sent = WfApi.clockInSeed(id, date, time);
    expect(sent, 'in|$id|$date|$time');
    await WfApi.rememberClockInSeed(id, date, time, sent);

    // the 12:32 case: the date made again at 12:37 (after the clock-in)
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(WfApi.kRefV2Since, '2026-10-17T12:37:06.766');
    await WfApi.loadRefV2();
    expect(WfApi.clockInSeed(id, date, time), sent);
  });

  test('a kept seed is never replaced', () async {
    SharedPreferences.setMockInitialValues({});
    await WfApi.loadRefV2();
    await WfApi.rememberClockInSeed(id, date, time, 'in|$id');
    await WfApi.rememberClockInSeed(id, date, time, 'in|$id|$date|$time');
    await WfApi.loadRefV2();
    expect(WfApi.clockInSeed(id, date, time), 'in|$id');
  });

  test('a missing ref-v2 date is never made newer than the one already in use', () async {
    SharedPreferences.setMockInitialValues({WfApi.kRefV2Since: '2026-10-17T09:00:00.000'});
    await WfApi.loadRefV2();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(WfApi.kRefV2Since);
    await WfApi.loadRefV2();
    expect(prefs.getString(WfApi.kRefV2Since), '2026-10-17T09:00:00.000');
    expect(WfApi.clockInSeed('X-002', date, time), 'in|X-002|$date|$time');
  });
}
