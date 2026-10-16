import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  String hm(DateTime d) => '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  final evening = DateTime(2026, 10, 16, 19, 0);
  final midday = DateTime(2026, 10, 16, 12, 0);
  const shift = {'start': '09:00', 'end': '17:00'};

  group('bare arrays', () {
    test('shops / my-shops / pay bare array is read as items', () {
      final j = WfFieldOps.decode(http.Response('[{"id":"1","name":"A"}]', 200));
      expect(j['items'], isA<List>());
      final p = WfFieldOps.decode(http.Response('[{"line_id":"L1","run_id":"R"},{"run_id":"R"}]', 200));
      expect(WfTimekeeper.payLines(p).map((l) => l['line_id']), ['L1']);
      expect(WfTimekeeper.payLines({'lines': [{'line_id': 'L2'}]}).single['line_id'], 'L2');
    });
  });

  test('location reply words: replay / queued / sent', () {
    expect(WfFieldOps.locationReplyWords(const FoResult.sent({'id': 'x', 'status': 'pending', 'replay': true})), startsWith('Already sent'));
    expect(WfFieldOps.locationReplyWords(const FoResult.sent({'id': 'x', 'status': 'pending'})), startsWith('Sent.'));
    expect(WfFieldOps.locationReplyWords(const FoResult.queued()), startsWith('Saved on this phone'));
  });

  test('request statuses submitted / requested count as pending', () {
    expect(WfTimekeeper.requestStatus('submitted'), 'pending');
    expect(WfTimekeeper.requestStatus('requested'), 'pending');
    expect(WfTimekeeper.requestStatus(null), 'pending');
    expect(WfTimekeeper.requestStatus('approved'), 'approved');
    final rows = WfTimekeeper.crewRowRequests([{'person_id': 'p1', 'status': 'submitted', 'from': '2026-10-20', 'to': '2026-10-21'}],
        [{'person_id': 'p2', 'status': 'requested'}], const []);
    expect(rows.length, 2);
    expect(WfTimekeeper.terminatedIds(const {}, [{'person_id': 'p2', 'status': 'requested'}]), {'p2'});
    expect(WfTimekeeper.terminationHidden({'id': 'p3', 'termination': 'requested'}, const {}, const {}, const {}), isTrue);
  });

  group('overtime', () {
    test('no shift key (older server): nothing changes', () {
      expect(WfTimekeeper.overtimeLabel({'overtimeAllowed': false}, evening), isNull);
      expect(WfTimekeeper.clockInBlockedByShift({'state': 'not_marked'}, evening), isFalse);
    });
    test('inside shift: nothing', () {
      expect(WfTimekeeper.overtimeLabel({'shift': shift, 'overtimeAllowed': false}, midday), isNull);
    });
    test('after shift, allowed with minutes left', () {
      final r = {'shift': shift, 'overtimeAllowed': true, 'overtimeRemainingMinutes': 45};
      expect(WfTimekeeper.overtimeLabel(r, evening), 'Overtime · 45 min left');
      expect(WfTimekeeper.clockInBlockedByShift(r, evening), isFalse);
      expect(WfTimekeeper.overtimeLabel({'shift': shift, 'overtimeAllowed': true, 'overtimeRemainingMinutes': null}, evening), 'Overtime');
    });
    test('after shift, not allowed: blocked', () {
      final r = {'shift': shift, 'overtimeAllowed': false};
      expect(WfTimekeeper.overtimeLabel(r, evening), 'Shift ended — overtime not allowed');
      expect(WfTimekeeper.clockInBlockedByShift(r, evening), isTrue);
      expect(WfTimekeeper.clockInBlockedByShift({'shift': null, 'overtimeAllowed': false}, midday), isTrue);
    });
    test('night shift', () {
      final r = {'shift': {'start': '22:00', 'end': '06:00'}, 'overtimeAllowed': false};
      expect(WfTimekeeper.afterShift(r, DateTime(2026, 1, 1, 7)), isTrue);
      expect(WfTimekeeper.afterShift(r, DateTime(2026, 1, 1, 23)), isFalse);
    });
    test('end line while in overtime', () {
      final r = {'state': 'in', 'sessions_today': [{'in': 'x', 'out': null, 'overtime': true}], 'overtimeRemainingMinutes': 30};
      expect(WfTimekeeper.overtimeEndLine(r, evening, hm), 'Overtime · ends 19:30');
      expect(WfTimekeeper.overtimeEndLine({'state': 'in', 'overtime': true}, evening, hm), 'Overtime · no time limit');
      expect(WfTimekeeper.overtimeEndLine({'state': 'in'}, evening, hm), isNull);
    });
    test('mark reply overtime + error words', () {
      final m = WfTimekeeper.mapResults({'results': [{'clientRef': 'a', 'ok': true, 'overtime': true, 'overtimeEndsAt': '2026-10-16T20:00:00Z'}]});
      expect(m['a']!.overtime, isTrue);
      expect(m['a']!.overtimeEndsAt, '2026-10-16T20:00:00Z');
      expect(WfTimekeeper.errorWords('OVERTIME_NOT_ALLOWED', 'db text'), 'Shift ended — overtime not allowed');
      expect(WfTimekeeper.errorWords('NO_SHIFT', null), contains('No shift'));
      expect(WfTimekeeper.notCountedWords('OVERTIME_NOT_ALLOWED'), 'Shift ended — overtime not allowed');
      expect(WfTimekeeper.resultWords(const TkResult('a', ok: true, queued: true, code: 'SERVER_ERROR', message: 'relation x does not exist')),
          isNot(contains('relation')));
    });
    test('report day + session overtime', () {
      expect(WfTimekeeper.dayOvertimeLine({'overtimeMinutes': 90, 'overtimeStatus': 'pending_approval'}), 'Overtime 1h 30m · pending approval');
      expect(WfTimekeeper.dayOvertimeLine({'overtimeMinutes': 0}), isNull);
      expect(WfTimekeeper.overtimeTag({'overtime': true}), ' · Overtime');
      expect(WfTimekeeper.sessionText({'in': '2026-10-16T17:00:00', 'out': '2026-10-16T17:30:00', 'minutes': 30, 'overtime': true}, hm),
          endsWith('Overtime'));
    });
  });
}
