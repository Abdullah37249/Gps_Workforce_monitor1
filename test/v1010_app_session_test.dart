import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_app_session.dart';

void main() {
  final st = DateTime.utc(2026, 10, 9, 10, 0, 0);

  test('a stretch becomes seconds, startedAt, endedAt (UTC) with at = endedAt', () {
    final b = WfAppSession.body(st, 95)!;
    expect(b['seconds'], 95);
    expect(b['startedAt'], '2026-10-09T10:00:00.000Z');
    expect(b['endedAt'], '2026-10-09T10:01:35.000Z');
    expect(b['at_utc'], b['endedAt']);
  });

  test('under 2 seconds is not sent', () {
    expect(WfAppSession.body(st, 1), isNull);
    expect(WfAppSession.body(st, 2), isNotNull);
  });

  test('a local start time is sent as UTC', () {
    final local = DateTime(2026, 10, 9, 15, 0);
    expect(WfAppSession.body(local, 10)!['startedAt'], local.toUtc().toIso8601String());
  });

  test('a stretch left by a killed app closes at its last save', () {
    final raw = jsonEncode({'startedAt': st.toIso8601String(), 'seconds': 60});
    final b = WfAppSession.fromSaved(raw)!;
    expect(b['seconds'], 60);
    expect(b['endedAt'], '2026-10-09T10:01:00.000Z');
  });

  test('nothing or damaged saved data is ignored', () {
    expect(WfAppSession.fromSaved(null), isNull);
    expect(WfAppSession.fromSaved('not json'), isNull);
    expect(WfAppSession.fromSaved(jsonEncode({'startedAt': 'x', 'seconds': 5})), isNull);
    expect(WfAppSession.fromSaved(jsonEncode({'startedAt': st.toIso8601String(), 'seconds': 1})), isNull);
  });
}
