import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_today.dart';

String hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

Map<String, dynamic> day(List<(String, String)> outs) => {
      'clockSessions': [
        for (final o in outs) {'out': {'at': o.$1, 'reason': o.$2}}
      ]
    };

String local(DateTime at, String reason) => jsonEncode({'atMs': at.millisecondsSinceEpoch, 'reason': reason});

void main() {
  final now = DateTime(2026, 11, 10, 16, 28);
  // kept server copy (fetched before going offline) ends at the 16:13 location-off
  final kept = day([('${DateTime(2026, 11, 10, 16, 13).toUtc().toIso8601String()}', 'location_off')]);

  test('Samsung offline: the phone\'s newer 16:22 location-off wins over the kept 16:13', () {
    final l = WfToday.autoOutLatest(kept, local(DateTime(2026, 11, 10, 16, 22), 'System Clockout - Location Off'), now, hm);
    expect(l, contains('16:22'));
  });

  test('same clock-out on both sides: the server line is used', () {
    final l = WfToday.autoOutLatest(kept, local(DateTime(2026, 11, 10, 16, 13, 2), 'System Clockout - Location Off'), now, hm);
    expect(l, WfToday.autoOutFromDay(kept, hm));
  });

  test('a later user clock-out on the server hides an older phone auto-out', () {
    final d = day([('${DateTime(2026, 11, 10, 16, 13).toUtc().toIso8601String()}', 'location_off'),
      ('${DateTime(2026, 11, 10, 16, 20).toUtc().toIso8601String()}', 'user')]);
    expect(WfToday.autoOutLatest(d, local(DateTime(2026, 11, 10, 16, 13), 'x'), now, hm), isNull);
  });

  test('yesterday\'s phone auto-out is ignored', () {
    expect(WfToday.autoOutLatest(kept, local(DateTime(2026, 11, 9, 18), 'x'), now, hm), WfToday.autoOutFromDay(kept, hm));
  });

  test('no server day at all: the phone line', () {
    expect(WfToday.autoOutLatest(null, local(DateTime(2026, 11, 10, 16, 22), 'x'), now, hm), contains('16:22'));
  });
}
