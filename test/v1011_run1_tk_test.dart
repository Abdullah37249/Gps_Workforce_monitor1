// v10.11 (run 1 T1/T5): crew day chips from home.timekeeper.crewDays; requests waiting on the phone.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

void main() {
  final today = DateTime(2026, 10, 10);
  test('crewDays parsed newest first, missing field is null', () {
    expect(WfTimekeeper.crewDays({'timekeeper': {}}), isNull);
    expect(WfTimekeeper.crewDays({'timekeeper': {'crewDays': ['2026-10-07', '2026-10-10', 'x']}}),
        [DateTime(2026, 10, 10), DateTime(2026, 10, 7)]);
  });
  test('chips offer only crewDays, else the old chips', () {
    expect(WfTimekeeper.crewDayChips(today, null, [DateTime(2026, 10, 10), DateTime(2026, 10, 7)]),
        [DateTime(2026, 10, 10), DateTime(2026, 10, 7)]);
    expect(WfTimekeeper.crewDayChips(today, null, null).length, 8);
  });
  test('only queued requests not on the server are added', () {
    final sent = [
      {'kind': 'leave', 'clientRef': 'a', 'status': 'waiting'},
      {'kind': 'leave', 'clientRef': 'b', 'status': 'waiting'},
      {'kind': 'leave', 'clientRef': 'c', 'status': 'pending'},
      {'kind': 'termination', 'clientRef': 'd', 'status': 'waiting'},
    ];
    final l = WfTimekeeper.unlistedSent(sent, [{'client_ref': 'b'}], 'leave');
    expect(l.map((e) => e['clientRef']), ['a']);
  });
}
