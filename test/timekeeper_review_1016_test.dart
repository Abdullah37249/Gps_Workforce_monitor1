// Timekeeper review (16 Oct): My crew sections, Attendance actions, terminations pending,
// department → designation filtering on the wager form.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_wager_screen.dart' show tkJobsOfDept;

void main() {
  group('approved / isWager', () {
    test('pending and unsent wagers are left out', () {
      final rows = <Map<String, dynamic>>[
        {'id': '1', 'state': 'in'},
        {'id': '2', 'pending': true},
        {'id': '3', '_unsentWager': true, 'pending': true},
      ];
      expect(WfTimekeeper.approved(rows).map((r) => r['id']), ['1']);
    });
    test('person_type wager goes under Wagers, anything else under Employees', () {
      expect(WfTimekeeper.isWager({'person_type': 'wager'}), isTrue);
      expect(WfTimekeeper.isWager({'person_type': 'employee'}), isFalse);
      expect(WfTimekeeper.isWager({}), isFalse);
    });
  });

  group('attendanceAction', () {
    test('state → action', () {
      expect(WfTimekeeper.attendanceAction({'state': 'not_marked'}), 'in');
      expect(WfTimekeeper.attendanceAction({'state': 'out'}), 'in');
      expect(WfTimekeeper.attendanceAction({'state': 'in'}), 'out');
      expect(WfTimekeeper.attendanceAction({'state': 'on_leave'}), isNull);
    });
    test('a mark waiting to send offers no clock action', () {
      expect(WfTimekeeper.attendanceAction({'state': 'in', '_waiting': true}), isNull);
    });
  });

  group('terminations pending', () {
    test('server pending / confirmed and local ones are hidden; rejected and none are not', () {
      final ids = WfTimekeeper.terminatedIds({'9': 'r9'}, [
        {'person_id': 1, 'status': 'pending'},
        {'person_id': 2, 'status': 'confirmed'},
        {'person_id': 3, 'status': 'rejected'},
      ]);
      expect(ids, {'9', '1', '2'});
    });
    test('a rejection (by client_ref) clears the local mark', () {
      final kept = WfTimekeeper.pruneTermPending({'5': 'a', '6': 'b'}, [
        {'client_ref': 'a', 'person_id': 5, 'status': 'rejected'},
        {'client_ref': 'b', 'person_id': 6, 'status': 'pending'},
      ]);
      expect(kept, {'6': 'b'});
    });
    test('matched by person when the client_ref is not listed; newest item wins', () {
      final kept = WfTimekeeper.pruneTermPending({'5': 'x'}, [
        {'client_ref': 'y', 'person_id': 5, 'status': 'rejected'},
        {'client_ref': 'z', 'person_id': 5, 'status': 'confirmed'},
      ]);
      expect(kept, isEmpty);
    });
    test('not on the server yet (waiting to send): kept', () {
      expect(WfTimekeeper.pruneTermPending({'5': 'x'}, const []), {'5': 'x'});
    });
  });

  group('tkJobsOfDept', () {
    final jobs = <Map>[
      {'id': 'j1', 'title': 'Mason', 'departmentId': 'd1'},
      {'id': 'j2', 'title': 'Driver', 'departmentId': 'd2'},
    ];
    test('only the chosen department', () {
      expect(tkJobsOfDept(jobs, 'd1')!.map((j) => j['id']), ['j1']);
    });
    test('a department without designations → empty (form blocks)', () {
      expect(tkJobsOfDept(jobs, 'd3'), isEmpty);
    });
    test('no department chosen yet → none offered', () {
      expect(tkJobsOfDept(jobs, null), isEmpty);
    });
    test('no department link in the data → null (all jobs, as before)', () {
      expect(tkJobsOfDept([{'id': 'j1', 'title': 'Mason'}], 'd1'), isNull);
    });
  });
}
