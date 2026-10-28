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
}
