// v9.1: the Schedule bug, simulated with the exact /config shape of GPSTEST (EMP-0007,
// METAX1) on 1 Oct 2026: SCH-0005 10:00–12:00 at a location, SCH-0003 14:30–17:00 on a route.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Screens/schedule_filter.dart';

Map<String, dynamic> cfg() => {
      'locations': [
        {'id': 'loc-1', 'code': 'LOC-0007', 'name': 'Afzaal Awais Farooq & Co.', 'shape': {'type': 'circle', 'center': {'lat': 31.52, 'lng': 74.35}, 'radiusM': 30}, 'events': []},
      ],
      'routes': <Map<String, dynamic>>[],
      'visits': [
        {'id': 'sch-5:2026-10-01', 'scheduleCode': 'SCH-0005', 'name': 'Afzaal Awais Farooq & Co.', 'date': '2026-10-01',
         'start': '2026-10-01T05:00:00.000Z', 'end': '2026-10-01T07:00:00.000Z', 'target': 'location', 'targetId': 'loc-1'},
        {'id': 'sch-3:2026-10-01', 'scheduleCode': 'SCH-0003', 'name': '5', 'date': '2026-10-01',
         'start': '2026-10-01T09:30:00.000Z', 'end': '2026-10-01T12:00:00.000Z', 'target': 'route', 'targetId': 'rte-1'},
      ],
    };

void main() {
  final today = DateTime(2026, 10, 1, 11, 2);   // the screenshot: Thursday 1 Oct, 11:02
  final visits = WfConfig.legacyItems('visits', cfg()).map((e) => Map<String, dynamic>.from(e)).toList();
  final locationVisits = visits.where((r) => r['target'] != 'route').toList();

  test('mapping keeps the day and the target of each visit', () {
    expect(visits.length, 2);
    expect(visits.map((v) => v['schedule_date']), everyElement('2026-10-01'));
    expect(visits.first['location_name'], 'Afzaal Awais Farooq & Co.');
    expect(visits.map((v) => v['target']), ['location', 'route']);
  });

  test('Weekly + 1 Oct picked (the screenshot) shows the location visit', () {
    final f = filterSchedule(locationVisits, period: 'Weekly', reference: today, pickedDay: DateTime(2026, 10, 1), today: today);
    expect(f.map((v) => v['schedule_code']), ['SCH-0005']);
  });

  test('Weekly without a picked day and Daily show today\'s visits', () {
    expect(filterSchedule(locationVisits, period: 'Weekly', reference: today, today: today).length, 1);
    expect(filterSchedule(locationVisits, period: 'Daily', reference: today, today: today).length, 1);
    expect(filterSchedule(locationVisits, period: 'Monthly', reference: today, today: today).length, 1);
  });

  test('another picked day is empty (and the screen says so)', () {
    expect(filterSchedule(locationVisits, period: 'Weekly', reference: today, pickedDay: DateTime(2026, 10, 2), today: today), isEmpty);
  });

  test('the route visit is listed under Routes on its day', () {
    final rows = WfConfig.legacyItems('routes', cfg()).map((e) => Map<String, dynamic>.from(e)).toList();
    final f = filterSchedule(rows, period: 'Weekly', reference: today, pickedDay: DateTime(2026, 10, 1), today: today);
    expect(f.map((r) => r['schedule_code']), ['SCH-0003']);
    expect(f.first['route_status'], 'Scheduled');   // route not allocated: no stops on the phone, no navigation
  });
}
