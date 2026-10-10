// v10.10 (test run 1, second pass): request screens, Tasks tab and the route map.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:GPS_Workforce_Monitor/Screens/requests_common.dart';
import 'package:GPS_Workforce_Monitor/Screens/route_map_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/task_screen.dart';

void main() {
  group('RequestCounts (R3, R5, R6)', () {
    test('counts by state and adds up to the total', () {
      final c = RequestCounts.of([
        {'state': 'pending'},
        {'state': 'approved'},
        {'state': 'rejected'},
        {'state': 'withdrawn'},
        {'state': 'cancelled'},
      ]);
      expect([c.pending, c.approved, c.rejected, c.closed, c.total], [1, 1, 1, 2, 5]);
      expect(c.total, c.pending + c.approved + c.rejected + c.closed);
    });

    test('paid, repaid and running count as approved (loans, expenses)', () {
      final c = RequestCounts.of([
        {'state': 'paid'},
        {'state': 'repaid'},
        {'state': 'running'},
        {'state': 'APPROVED'},
      ]);
      expect(c.approved, 4);
      expect(c.closed, 0);
    });

    test('hub sums leave + loans + expenses', () {
      final leave = RequestCounts.of([{'state': 'pending'}, {'state': 'withdrawn'}, {'state': 'rejected'}]);
      final loans = RequestCounts.of([{'state': 'approved'}]);
      final sum = [leave, loans, RequestCounts.empty].fold<RequestCounts>(RequestCounts.empty, (a, b) => a + b);
      expect([sum.total, sum.pending, sum.approved, sum.rejected, sum.closed], [4, 1, 1, 1, 1]);
    });

    test('requestItems reads the list answer', () {
      expect(requestItems({'items': [{'state': 'pending'}, 'junk']}).length, 1);
      expect(requestItems(null), isEmpty);
    });

    test('note explains withdrawn requests and approved days', () {
      expect(requestTotalsNote(const RequestCounts(pending: 1)), isNull);
      expect(requestTotalsNote(const RequestCounts(closed: 2)), 'Total includes 2 withdrawn or cancelled');
      expect(requestTotalsNote(const RequestCounts(closed: 1), extra: '3 days of leave approved'),
          'Total includes 1 withdrawn or cancelled · 3 days of leave approved');
      expect(requestTotalsNote(RequestCounts.empty, extra: 'Half day of leave approved'), 'Half day of leave approved');
    });
  });

  group('leave (R4, R11)', () {
    test('half-day rows', () {
      expect(isHalfDayLeave({'dayPart': 'first_half'}), isTrue);
      expect(isHalfDayLeave({'dayPart': 'second_half'}), isTrue);
      expect(isHalfDayLeave({'dayPart': 'full', 'days': 2}), isFalse);
      expect(isHalfDayLeave({'days': '0.5'}), isTrue);
    });

    test('approved days', () {
      expect(approvedLeaveDays([
        {'state': 'approved', 'days': 2},
        {'state': 'approved', 'days': '0.5'},
        {'state': 'pending', 'days': 3},
      ]), 2.5);
    });

    test('sentence start', () {
      expect(sentenceStart('half a day will be counted.'), 'Half a day will be counted.');
      expect(sentenceStart('2 days paid leave'), '2 days paid leave');
      expect(sentenceStart(''), '');
    });
  });

  group('keyboard room (R10)', () {
    test('keeps the tallest keyboard seen', () {
      var room = 0.0;
      room = keyboardRoom(room, 0);
      expect(room, 0);
      room = keyboardRoom(room, 310);
      expect(room, 310);
      room = keyboardRoom(room, 0);   // keyboard closed: the room stays, nothing jumps
      expect(room, 310);
      expect(keyboardRoom(310, 400), 400);
      expect(keyboardRoom(310, 400, keep: false), 0);
    });

    testWidgets('form list lays out', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: RequestFormList(children: [for (var i = 0; i < 3; i++) Text('row $i')])),
      ));
      expect(find.text('row 2'), findsOneWidget);
    });

    testWidgets('fitted dropdown menu is the width of the field (R9)', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(40),
            child: FittedDropdown(
              child: DropdownButtonFormField<String>(
                isExpanded: true,
                items: const [DropdownMenuItem(value: 'a', child: Text('Annual leave'))],
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ));
      final ctx = tester.element(find.byType(DropdownButtonFormField<String>));
      expect(ButtonTheme.of(ctx).alignedDropdown, isTrue);
    });
  });

  group('tasks (TK9, TK19)', () {
    final now = DateTime(2026, 10, 10, 12);
    test('tiles count the Current rows', () {
      final t = taskTiles([
        {'status': 'in_progress', 'overdue': true, 'due_local': '2026-10-01T17:00'},
        {'status': 'todo', 'due_local': '2026-10-10T16:00'},
        {'status': 'todo'},
        {'status': 'done', 'overdue': true, 'due_local': '2026-10-10T09:00'},
        {'status': 'cancelled'},
      ], now: now);
      expect([t.open, t.overdue, t.dueToday], [3, 1, 1]);
    });

    test('FAB room grows with the text size', () {
      expect(taskFabRoom(1), 136);
      expect(taskFabRoom(1.3), greaterThan(taskFabRoom(1)));
      expect(taskFabRoom(0.8), taskFabRoom(1));
    });
  });

  group('route map (SC5)', () {
    test('mode label', () {
      expect(routeModeLabel('DRIVING'), 'Driving');
      expect(routeModeLabel('walking'), 'Walking');
      expect(routeModeLabel(null), 'Driving');
    });

    test('code, never the internal id', () {
      expect(routeCodeLabel({'route_id': 'b3efb74d-b3ef-4d99-b86f-e5f6416177d5', 'route_desc': 'RTE-0001'}), 'RTE-0001');
      expect(routeCodeLabel({'route_id': 'b3efb74d-b3ef-4d99-b86f-e5f6416177d5'}), '');
    });

    test('place label prefers the address', () {
      expect(placeLabel('Main Bazaar, Ahmedpur', 1, 2), 'Main Bazaar, Ahmedpur');
      expect(placeLabel('', 29.1234567, 71.2), '29.12346, 71.20000');
      expect(placeLabel(null, 1, 2), '1.00000, 2.00000');
    });

    test('stops from the waypoints JSON', () {
      final s = routeStops('[{"lat":29.1,"lng":71.2,"waypoint_name":"Stop 1","waypoint_address":"A"},'
          '{"lat":"29.2","lng":"71.3","waypoint_name":"Stop 2"},{"lat":null,"lng":1},'
          '{"lat":29.3,"lng":71.4,"waypoint_address":null}]');
      expect(s.length, 3);
      expect(s.first.point, const LatLng(29.1, 71.2));
      expect(s[1].address, '');
      expect(s[2].name, 'Stop 3');
      expect(s[2].address, '');
      expect(routeStops('not json'), isEmpty);
      expect(routeStops(null), isEmpty);
      expect(routeStops([{'lat': 1, 'lng': 2}]).length, 1);
    });
  });
}
