import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  final when = DateTime.utc(2026, 11, 10, 4, 45, 45);   // 09:45:45 PKT location off
  final clockIn = DateTime.utc(2026, 11, 10, 4, 11, 48);
  String fix(DateTime at, {double lat = 32.5014, double lng = 74.4978}) =>
      jsonEncode({'lat': lat, 'lng': lng, 'acc': 13.8, 'mock': false, 'atMs': at.millisecondsSinceEpoch});

  test('owner 10 Nov: last good fix of the session, with its age', () {
    final r = WfApi.lastKnownForOut(fix(when.subtract(const Duration(seconds: 70))), when, clockIn)!;
    expect(r.lat, 32.5014);
    expect(r.acc, 13.8);
    expect(r.mock, false);
    expect(r.ageS, 70);
  });
  test('never a fix from before the clock-in, too old, after the clock-out or 0,0', () {
    expect(WfApi.lastKnownForOut(fix(clockIn.subtract(const Duration(minutes: 1))), when, clockIn), isNull);
    expect(WfApi.lastKnownForOut(fix(when.subtract(const Duration(minutes: 31))), when, null), isNull);
    expect(WfApi.lastKnownForOut(fix(when.add(const Duration(minutes: 1))), when, clockIn), isNull);
    expect(WfApi.lastKnownForOut(fix(when, lat: 0, lng: 0), when, clockIn), isNull);
    expect(WfApi.lastKnownForOut(null, when, clockIn), isNull);
  });
  test('a later clock-in (another session) does not hide the fix; age is at least 1 s', () {
    final later = when.add(const Duration(minutes: 1));
    expect(WfApi.lastKnownForOut(fix(when.subtract(const Duration(minutes: 2))), when, later)?.ageS, 120);
    expect(WfApi.lastKnownForOut(fix(when), when, clockIn)?.ageS, 1);
  });
}
