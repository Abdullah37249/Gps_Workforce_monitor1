// v10.12 (P1 leftovers): CRM leads badge, profile task teams, timekeeper crew-row markers.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/Crm/crm_hub_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/side_drawer_screens/profile_view_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

void main() {
  test('leads badge: open_leads, else waiting_leads', () {
    expect(leadsBadge({'open_leads': 5, 'waiting_leads': 2}), 5);
    expect(leadsBadge({'waiting_leads': 2}), 2);
    expect(leadsBadge(null), 0);
  });

  test('taskTeamsOf parses and hides bad rows', () {
    expect(taskTeamsOf(null), isEmpty);
    expect(taskTeamsOf('x'), isEmpty);
    final l = taskTeamsOf([
      {'code': 'TT-01', 'name': 'Field', 'role': 'lead'},
      {'code': 'TT-02', 'name': 'Ops', 'role': 'other'},
      {'role': 'lead'},
    ]);
    expect(l.length, 2);
    expect(l[0], {'code': 'TT-01', 'name': 'Field', 'role': 'lead'});
    expect(l[1]['role'], 'member');
  });

  test('crew rows: server pending items plus unsent local ones', () {
    final today = DateTime(2026, 10, 10);
    final rows = WfTimekeeper.crewRowRequests(
      [{'person_id': 7, 'status': 'pending', 'from': '2026-10-11T00:00:00Z', 'to': '2026-10-12', 'client_ref': 'a'}],
      [{'person_id': 8, 'status': 'pending', 'client_ref': 'b'}],
      [
        {'kind': 'termination', 'personId': '9', 'status': 'waiting', 'clientRef': 'c'},
        {'kind': 'leave', 'personId': '7', 'status': 'waiting', 'clientRef': 'a'},   // already listed
        {'kind': 'leave', 'personId': '10', 'status': 'pending', 'clientRef': 'd', 'to': '2026-10-20'}, // stale local copy
      ],
    );
    expect(rows.length, 3);
    expect(WfTimekeeper.openRequestFor(rows, '7', today), 'leave');
    expect(WfTimekeeper.openRequestFor(rows, '8', today), 'termination');
    expect(WfTimekeeper.openRequestFor(rows, '9', today), 'termination');
    expect(WfTimekeeper.openRequestFor(rows, '10', today), isNull);
  });
}
