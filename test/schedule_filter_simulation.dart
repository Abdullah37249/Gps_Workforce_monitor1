// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v9.1: run with  dart run test/schedule_filter_simulation.dart  (pure Dart; output in PDF §16)
import 'package:GPS_Workforce_Monitor/Screens/schedule_filter.dart';

void main() {
  final today = DateTime(2026, 10, 1, 11, 2);
  // the rows legacyItems('visits') builds from the live /config (keys used by the screen)
  final visits = <Map<String, dynamic>>[
    {'schedule_code': 'SCH-0005', 'schedule_date': '2026-10-01', 'start_time': '10:00', 'end_time': '12:00', 'target': 'location', 'location_name': 'Afzaal Awais Farooq & Co.'},
    {'schedule_code': 'SCH-0003', 'schedule_date': '2026-10-01', 'start_time': '14:30', 'end_time': '17:00', 'target': 'route', 'location_name': '5'},
  ];
  final loc = visits.where((r) => r['target'] != 'route').toList();
  void show(String name, List<Map<String, dynamic>> r) => print('$name -> ${r.map((x) => x['schedule_code']).toList()}');
  show('Locations, Weekly, 1 Oct picked  ', filterSchedule(loc, period: 'Weekly', reference: today, pickedDay: DateTime(2026, 10, 1), today: today));
  show('Locations, Weekly, no picked day ', filterSchedule(loc, period: 'Weekly', reference: today, today: today));
  show('Locations, Daily                 ', filterSchedule(loc, period: 'Daily', reference: today, today: today));
  show('Locations, Monthly               ', filterSchedule(loc, period: 'Monthly', reference: today, today: today));
  show('Locations, Weekly, 2 Oct picked  ', filterSchedule(loc, period: 'Weekly', reference: today, pickedDay: DateTime(2026, 10, 2), today: today));
  final routes = visits.where((r) => r['target'] == 'route').map((v) => {...v, 'route_date': v['schedule_date']}).toList();
  show('Routes,    Weekly, 1 Oct picked  ', filterSchedule(routes, period: 'Weekly', reference: today, pickedDay: DateTime(2026, 10, 1), today: today));
}
