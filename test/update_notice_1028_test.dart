// Work-Force (28 Oct, §11): /config.update banner until requiredBy; 426 / update store link.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  final now = DateTime.utc(2026, 10, 28, 12);

  test('no update block (or null) → no banner', () {
    expect(WfAppVersion.notice(null, now), isNull);
    expect(WfAppVersion.notice({'update': null}, now), isNull);
  });

  test('before requiredBy: the server\'s message and the deadline', () {
    final n = WfAppVersion.notice({'update': {'version': '8.7.0', 'requiredBy': '2026-10-31T00:00:00Z', 'message': 'Please update the app.'}}, now)!;
    expect(n.message, 'Please update the app.');
    expect(n.requiredBy, DateTime.utc(2026, 10, 31));
  });

  test('no message: plain words with the version; no deadline: shown without one', () {
    final n = WfAppVersion.notice({'update': {'version': '8.7.0'}}, now)!;
    expect(n.message, contains('8.7.0'));
    expect(n.requiredBy, isNull);
  });

  test('after requiredBy: no banner (the 426 blocking screen takes over)', () {
    expect(WfAppVersion.notice({'update': {'requiredBy': '2026-10-28T11:00:00Z', 'message': 'x'}}, now), isNull);
  });

  test('§11: below the minimum before forceFrom → "update before"; at / after it, or not below, nothing', () {
    final cfg = {'app': {'minimumBuild': 82, 'forceFrom': '2026-10-31T00:00:00Z'}};
    final n = WfAppVersion.notice(cfg, now, currentBuild: 81)!;
    expect(n.requiredBy, DateTime.utc(2026, 10, 31));
    expect(WfAppVersion.notice(cfg, now, currentBuild: 82), isNull);
    expect(WfAppVersion.notice(cfg, DateTime.utc(2026, 11, 1), currentBuild: 81), isNull);
    // /config.update wins when present
    expect(WfAppVersion.notice({...cfg, 'update': {'message': 'Update please'}}, now, currentBuild: 81)!.message, 'Update please');
  });

  test('§11: the closable reminder at most once a day', () {
    final d = DateTime(2026, 10, 28, 15);
    expect(WfAppVersion.reminderDue(null, d), isTrue);
    expect(WfAppVersion.reminderDue('2026-10-28', d), isFalse);
    expect(WfAppVersion.reminderDue('2026-10-27', d), isTrue);
  });
}
