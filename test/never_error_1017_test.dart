// Owner (17 Oct): never an error when data can't load — the saved copy is served instead.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_read_cache.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';
import 'package:GPS_Workforce_Monitor/ui/app_ui.dart';
import 'package:GPS_Workforce_Monitor/Screens/side_drawer_screens/attendance_report.dart';

void main() {
  test('passing failures fall back to the saved copy; refusals do not', () {
    expect(WfReadCache.fallsBack(error: const SocketException('down')), isTrue);
    expect(WfReadCache.fallsBack(status: 502), isTrue);
    expect(WfReadCache.fallsBack(status: 503), isTrue);
    expect(WfReadCache.fallsBack(status: 429), isTrue);
    expect(WfReadCache.fallsBack(status: 408), isTrue);
    for (final s in [401, 403, 404, 423, 426]) {
      expect(WfReadCache.fallsBack(status: s), isFalse, reason: '$s is a refusal');
    }
  });

  test('every read is kept except /config (it has its own copy)', () {
    expect(WfReadCache.keeps('/attendance/history?from=2026-08-17'), isTrue);
    expect(WfReadCache.keeps('/me'), isTrue);
    expect(WfReadCache.keeps('/config'), isFalse);
  });

  test('a served copy says it is a copy and when it was saved', () {
    final at = DateTime.utc(2026, 10, 17, 10, 2);
    final j = jsonDecode(WfReadCache.servedBody('{"items":[1]}', at)) as Map;
    expect(j['items'], [1]);
    expect(j['_cached'], true);
    expect(j['_cachedAt'], '2026-10-17T10:02:00.000Z');
    expect(WfReadCache.servedBody('[1,2]', at), '[1,2]');   // a list stays as it was
  });

  test('passing problems vs refusals', () {
    expect(isPassingProblem(const SocketException('x')), isTrue);
    expect(isPassingProblem(WfApiError(502, 'HTTP_502', '')), isTrue);
    expect(isPassingProblem(WfApiError(403, 'FEATURE_NOT_ENTITLED', 'no')), isFalse);
  });

  test('"Last updated" wording', () {
    final now = DateTime(2026, 10, 17, 15, 30);
    expect(LastUpdatedNote.text(DateTime(2026, 10, 17, 15, 2), now), 'Last updated 03:02 PM');
    expect(LastUpdatedNote.text(DateTime(2026, 10, 16, 9, 5), now), 'Last updated 16 Oct 2026, 09:05 AM');
  });

  test('stored clock-in dates read as days (phone records when nothing else is there)', () {
    expect(AttendanceReportScreen.isoDayForTest('17-Oct-2026'), '2026-10-17');
    expect(AttendanceReportScreen.isoDayForTest('10/17/2026'), '2026-10-17');
    expect(AttendanceReportScreen.isoDayForTest('2026-10-17T09:00:00'), '2026-10-17');
    expect(AttendanceReportScreen.isoDayForTest(''), isNull);
  });
}
