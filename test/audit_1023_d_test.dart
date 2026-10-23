// Audit 23 Oct (F10-01..03, F10-05, F9-02, SA-05, SB-03): pure helpers.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:GPS_Workforce_Monitor/Services/developer_options_check_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_read_cache.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_today.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_visit_actions.dart';

void main() {
  test('SB-03: only JSON replies are kept', () {
    expect(WfReadCache.isJsonReply('application/json; charset=utf-8', '{}'), isTrue);
    expect(WfReadCache.isJsonReply('application/pdf', '%PDF-1.4'), isFalse);
    expect(WfReadCache.isJsonReply('image/jpeg', '{}'), isFalse);
    expect(WfReadCache.isJsonReply(null, '{"a":1}'), isTrue);
    expect(WfReadCache.isJsonReply(null, '%PDF-1.4'), isFalse);
  });

  test('F10-01: a kept copy is recognised', () {
    expect(WfReadCache.cachedAtOf(http.Response('{}', 200)), isNull);
    expect(WfReadCache.cachedAtOf(http.Response('{}', 200, headers: {'x-wf-cached-at': '2026-10-22T08:00:00Z'})),
        DateTime.utc(2026, 10, 22, 8));
    expect(WfReadCache.cachedAtOf(http.Response('{"_cached":true,"_cachedAt":"2026-10-22T08:00:00Z"}', 200)),
        DateTime.utc(2026, 10, 22, 8));
  });

  test('F10-02: fetchedAt of a kept /me/day copy', () {
    expect(WfToday.cachedAtOf({'a': 1}), isNull);
    expect(WfToday.cachedAtOf({'_cached': true, '_cachedAt': '2026-10-22T08:00:00Z'}),
        DateTime.utc(2026, 10, 22, 8).toLocal());
  });

  test('F10-03: a kept crew from another day', () {
    expect(WfTimekeeper.cachedFromAnotherDay({'day': '2026-10-22'}, '2026-10-23'), isTrue);
    expect(WfTimekeeper.cachedFromAnotherDay({'day': '2026-10-23'}, '2026-10-23'), isFalse);
    final now = DateTime.now();
    expect(WfTimekeeper.cachedFromAnotherDay({'_cachedAt': now.toUtc().toIso8601String()}, WfTimekeeper.day(now)), isFalse);
    expect(WfTimekeeper.cachedFromAnotherDay({}, '2026-10-23'), isTrue);
  });

  test('F10-05 / F9-02: network faults stop, others set the item aside', () {
    expect(WfVisitActions.isNetworkFault(const SocketException('x')), isTrue);
    expect(WfVisitActions.isNetworkFault(TimeoutException('x')), isTrue);
    expect(WfVisitActions.isNetworkFault(const FormatException('bad')), isFalse);
    expect(WfVisitActions.isNetworkFault(StateError('vault')), isFalse);
  });

  test('SA-05: only sent records leave; ones added meanwhile stay', () {
    final a = {'developer_opions': true, 'at_utc': '1'};
    final b = {'developer_opions': false, 'at_utc': '2'};
    final c = {'developer_opions': true, 'at_utc': '3'};
    expect(DeveloperOptionsCheckService.withoutSent([a, b, c], [a, b]), [c]);
    expect(DeveloperOptionsCheckService.withoutSent([a, a], [a]), [a]);
  });
}
