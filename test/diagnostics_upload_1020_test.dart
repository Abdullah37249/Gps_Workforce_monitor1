// owner (20 Oct): Send diagnostics "Send now" → POST /device/diagnostics (agreed shape, quiet 404).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_diagnostics.dart';

void main() {
  final now = DateTime.utc(2026, 10, 20, 12);
  DiagReport report() => DiagReport(at: now, version: '1.8.1', build: '81', lastSync: now, batteryLevel: 50,
      batterySaver: false, batteryOptimised: true, refused: 2, damaged: 1, streams: [
        DiagStream(WfDiagnostics.attendanceStream, 3, now.subtract(const Duration(hours: 2))),
        DiagStream('Location points', 40, now.subtract(const Duration(hours: 5))),
        const DiagStream('Events and breaks', 1),
        DiagStream('Phone checks (GPS, battery, power)', 2, now.subtract(const Duration(hours: 9))),
        const DiagStream('Photos (selfies)', 0),
        const DiagStream('Travel', 4),
      ]);

  test('upload body has the agreed shape, buckets summed', () {
    final j = report().toUploadJson();
    expect(j.keys.toSet(), {'at', 'appVersion', 'build', 'flavour', 'lastSyncAt', 'battery', 'unsent', 'refused', 'damaged'});
    expect(j['battery'], {'level': 50, 'saver': false, 'optimized': true});
    final u = j['unsent'] as Map;
    expect(u['clock'], {'count': 3, 'oldestAt': now.subtract(const Duration(hours: 2)).toIso8601String()});
    expect(u['points']['count'], 40);
    expect(u['events'], {'count': 3, 'oldestAt': now.subtract(const Duration(hours: 9)).toIso8601String()});
    expect(u['files'], {'count': 0, 'oldestAt': null});
    expect(u['requests']['count'], 4);
    expect(j['refused'], 2);
    expect(j['damaged'], 1);
  });

  test('client limit 6 per hour', () {
    final five = List.generate(5, (i) => now.subtract(Duration(minutes: i)));
    expect(WfDiagnostics.mayUpload(five, now), isTrue);
    expect(WfDiagnostics.mayUpload([...five, now], now), isFalse);
    expect(WfDiagnostics.mayUpload(List.generate(6, (i) => now.subtract(const Duration(hours: 2))), now), isTrue);
  });

  test('404 (route not live) is quiet; 200 sent; 7th try in an hour is held', () async {
    SharedPreferences.setMockInitialValues({});
    WfDiagnostics.debugPost = (_) async => 404;
    expect(await WfDiagnostics.upload(report()), DiagSendResult.notNow);
    expect(WfDiagnostics.sendText(DiagSendResult.notNow), "Couldn't send right now; your records are safe on this phone");
    WfDiagnostics.debugPost = (_) async => throw Exception('offline');
    expect(await WfDiagnostics.upload(report()), DiagSendResult.notNow);
    WfDiagnostics.debugPost = (_) async => 200;
    for (var i = 0; i < 4; i++) {
      expect(await WfDiagnostics.upload(report()), DiagSendResult.sent);
    }
    expect(await WfDiagnostics.upload(report()), DiagSendResult.tooSoon);
    WfDiagnostics.debugPost = null;
  });

  test('Last sync: the newest of punch upload, sync run, heartbeat / config', () async {
    SharedPreferences.setMockInitialValues({'wf_last_sync_any_at': '2026-10-20T10:00:00.000', 'wf_config_fetched_at': '2026-10-20T09:00:00.000'});
    final p = await SharedPreferences.getInstance();
    expect(WfDiagnostics.latestSync(p), DateTime.parse('2026-10-20T10:00:00.000'));
    SharedPreferences.setMockInitialValues({});
    expect(WfDiagnostics.latestSync(await SharedPreferences.getInstance()), isNull);
  });
}
