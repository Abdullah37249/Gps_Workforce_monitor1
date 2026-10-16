// Timekeeper review (16 Oct): My crew sections, Attendance actions, terminations pending,
// department → designation filtering on the wager form.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_attendance_screen.dart' show TkActionButtons;
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_hub_screen.dart' show kTkQuickActions;
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_geo_fence.dart';
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_wager_screen.dart' show tkJobsOfDept, tkShifts;
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_report_screen.dart' show dayStatusWords;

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
    test('person_type first, then is_wager', () {
      expect(WfTimekeeper.isWager({'person_type': 'wager'}), isTrue);
      expect(WfTimekeeper.isWager({'person_type': 'employee', 'is_wager': true}), isFalse);
      expect(WfTimekeeper.isWager({'is_wager': true}), isTrue);
      expect(WfTimekeeper.isWager({'person_type': null, 'is_wager': false}), isFalse);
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

  group('terminationHidden', () {
    test('server termination pending hides', () {
      expect(WfTimekeeper.terminationHidden({'id': 1, 'termination': 'pending'}, const {}, const {}, const {}), isTrue);
    });
    test('requests list pending / confirmed hides', () {
      expect(WfTimekeeper.terminationHidden({'id': 2}, const {}, const {}, {'2'}), isTrue);
    });
    test('local mark: hides on an older server without the field', () {
      expect(WfTimekeeper.terminationHidden({'id': 3}, {'3': 'r'}, const {}, const {}), isTrue);
    });
    test('server says null once sent: the server wins', () {
      expect(WfTimekeeper.terminationHidden({'id': 3, 'termination': null}, {'3': 'r'}, const {}, const {}), isFalse);
    });
    test('server null but the request is still in the queue: still hidden', () {
      expect(WfTimekeeper.terminationHidden({'id': 3, 'termination': null}, {'3': 'r'}, {'r'}, const {}), isTrue);
    });
    test('nothing pending: shown', () {
      expect(WfTimekeeper.terminationHidden({'id': 4, 'termination': null}, const {}, const {}, const {}), isFalse);
    });
  });

  group('tkJobsOfDept', () {
    final jobs = <Map>[
      {'id': 'j1', 'title': 'Mason', 'departmentId': 'd1'},
      {'id': 'j2', 'title': 'Driver', 'department_id': 'd2'},
      {'id': 'j3', 'title': 'Helper', 'departmentId': null},
    ];
    test('the chosen department plus company-wide (null)', () {
      expect(tkJobsOfDept(jobs, 'd1')!.map((j) => j['id']), ['j1', 'j3']);
      expect(tkJobsOfDept(jobs, 'd2')!.map((j) => j['id']), ['j2', 'j3']);
    });
    test('a department without designations → empty (form blocks)', () {
      expect(tkJobsOfDept(jobs.take(2).toList(), 'd3'), isEmpty);
    });
    test('no department chosen yet → only company-wide', () {
      expect(tkJobsOfDept(jobs, null)!.map((j) => j['id']), ['j3']);
    });
    test('no department key in the data → null (all jobs, as before)', () {
      expect(tkJobsOfDept([{'id': 'j1', 'title': 'Mason'}], 'd1'), isNull);
    });
  });

  group('tkShifts', () {
    test('absent → null (field hidden)', () => expect(tkShifts({}), isNull));
    test('empty → [] (Send blocked)', () => expect(tkShifts({'shifts': []}), isEmpty));
    test('listed', () => expect(tkShifts({'shifts': [{'id': 's1', 'name': 'Day'}, 'x']})!.length, 1));
  });

  group('attendance report', () {
    test('default range: 1st of the month to today', () {
      final (a, b) = WfTimekeeper.reportDefaultRange(DateTime(2026, 10, 16, 15));
      expect(a, DateTime(2026, 10, 1));
      expect(b, DateTime(2026, 10, 16));
    });
    test('at most 62 days, in order', () {
      expect(WfTimekeeper.reportRangeError(DateTime(2026, 1, 1), DateTime(2026, 3, 3)), isNull);   // 62 days
      expect(WfTimekeeper.reportRangeError(DateTime(2026, 1, 1), DateTime(2026, 3, 4)), isNotNull);
      expect(WfTimekeeper.reportRangeError(DateTime(2026, 2, 2), DateTime(2026, 2, 1)), isNotNull);
    });
    test('people, days, sessions, missing and offline flags', () {
      final j = {
        'people': [
          {'id': 1, 'full_name': 'A', 'days': [
            {'date': '2026-10-01', 'sessions': [{'in': 'x', 'out': 'y', 'minutes': 450, 'offlineIn': true}], 'missingIn': false, 'missingOut': false},
            {'date': '2026-10-02', 'sessions': [{'in': 'x', 'out': null}], 'missingOut': true},
          ], 'totals': {'minutes': 450}},
          'junk',
        ],
      };
      final p = WfTimekeeper.reportPeople(j);
      expect(p.length, 1);
      final d = WfTimekeeper.reportDays(p.first);
      expect(WfTimekeeper.dayMissing(d[0]), isFalse);
      expect(WfTimekeeper.dayMissing(d[1]), isTrue);
      expect(WfTimekeeper.sessionOffline(WfTimekeeper.reportSessions(d[0]).first), isTrue);
      expect(WfTimekeeper.minutesText(450), '7h 30m');
      expect(WfTimekeeper.minutesText(null), '0m');
    });
  });

  group('wager pay', () {
    test('grouped by run, in order; unpaid lines', () {
      final g = WfTimekeeper.payByRun([
        {'line_id': 'l1', 'run_id': 'r1', 'paid_on': null},
        {'line_id': 'l2', 'run_id': 'r2', 'paid_on': '2026-10-10'},
        {'line_id': 'l3', 'run_id': 'r1'},
      ]);
      expect(g.map((e) => e.$1['run_id']), ['r1', 'r2']);
      expect(g.first.$2.map((l) => l['line_id']), ['l1', 'l3']);
      expect(WfTimekeeper.payUnpaid(g.first.$2.first), isTrue);
      expect(WfTimekeeper.payUnpaid(g.last.$2.first), isFalse);
    });
    test('409 words', () {
      expect(WfTimekeeper.payErrorWords('ALREADY_PAID', null), contains('already'));
      expect(WfTimekeeper.payErrorWords('OTHER', 'Server says'), 'Server says');
    });
  });

  test('report day status in plain words', () {
    expect(dayStatusWords('weekly_off'), 'Weekly off');
    expect(dayStatusWords('incomplete'), 'Missing in / out');
    expect(dayStatusWords('some_new_code'), 'Some new code');
  });

  group('round 3', () {
    final rows = <Map<String, dynamic>>[
      {'id': '1', 'full_name': 'Ali Khan', 'code': 'W-001', 'person_type': 'wager', 'father_name': 'Akbar'},
      {'id': '2', 'full_name': 'Sara', 'code': 'E-002', 'is_wager': false},
    ];
    test('tabs', () {
      expect(WfTimekeeper.byTab(rows, 'all').length, 2);
      expect(WfTimekeeper.byTab(rows, 'wager').map((r) => r['id']), ['1']);
      expect(WfTimekeeper.byTab(rows, 'employee').map((r) => r['id']), ['2']);
    });
    test('search by name, ID or father name', () {
      expect(WfTimekeeper.search(rows, 'ali').map((r) => r['id']), ['1']);
      expect(WfTimekeeper.search(rows, 'e-002').map((r) => r['id']), ['2']);
      expect(WfTimekeeper.search(rows, 'akbar').map((r) => r['id']), ['1']);
      expect(WfTimekeeper.search(rows, '  ').length, 2);
    });
    test('timer text', () {
      final now = DateTime.utc(2026, 10, 16, 12, 0, 0);
      expect(WfTimekeeper.timerText('2026-10-16T09:58:55Z', now), '02:01:05');
      expect(WfTimekeeper.timerText('2026-10-16T13:00:00Z', now), '00:00:00');
      expect(WfTimekeeper.timerText(null, now), '');
    });
    test('reason code', () {
      expect(WfTimekeeper.reasonCode('Poor Performance'), 'POOR_PERFORMANCE');
      expect(WfTimekeeper.reasonCode('Absconding'), 'ABSCONDING');
      expect(WfTimekeeper.reasonCode('??'), 'OTHER');
      expect(WfTimekeeper.termReasons.length, 8);
    });
    test('leave report: range overlap and tabs', () {
      final items = <Map<String, dynamic>>[
        {'person_id': 1, 'from': '2026-10-01', 'to': '2026-10-03'},
        {'person_id': 2, 'from': '2026-09-28T00:00:00Z', 'to': '2026-10-01T00:00:00Z'},
        {'person_id': 2, 'from': '2026-11-01', 'to': '2026-11-02'},
        {'person_id': 3, 'from': '2026-10-05', 'is_wager': true},
      ];
      final f = DateTime(2026, 10, 1), t = DateTime(2026, 10, 31);
      expect(WfTimekeeper.leaveReport(items, f, t).length, 3);
      expect(WfTimekeeper.leaveReport(items, f, t, tab: 'wager', wagerIds: {'1'}).map((i) => i['person_id']), [1, 3]);
      expect(WfTimekeeper.leaveReport(items, f, t, tab: 'employee', wagerIds: {'1'}).map((i) => i['person_id']), [2]);
    });
  });

  group('round 4', () {
    test('Health Issues → HEALTH; labels back from reason_code', () {
      expect(WfTimekeeper.reasonCode('Health Issues'), 'HEALTH');
      expect(WfTimekeeper.reasonLabel('HEALTH'), 'Health Issues');
      expect(WfTimekeeper.reasonLabel(null), isNull);
      expect(WfTimekeeper.reasonLabel('NOPE'), isNull);
    });
    test('reason = remarks only, the label when empty', () {
      expect(WfTimekeeper.reasonText('Misconduct', ' fought on site '), 'fought on site');
      expect(WfTimekeeper.reasonText('Misconduct', '  '), 'Misconduct');
    });
    test('remarks required only for OTHER (min 3)', () {
      expect(WfTimekeeper.remarksError('OTHER', 'ab'), isNotNull);
      expect(WfTimekeeper.remarksError('OTHER', 'abc'), isNull);
      expect(WfTimekeeper.remarksError('MISCONDUCT', ''), isNull);
    });
    test('not_counted results are kept as warnings', () {
      final m = WfTimekeeper.mapResults({'results': [
        {'clientRef': 'a', 'ok': true, 'status': 'not_counted', 'refused_code': 'OUTSIDE_SITE'},
        {'clientRef': 'b', 'ok': true},
      ]});
      expect(m['a']!.ok && m['a']!.notCounted, isTrue);
      expect(m['a']!.refusedCode, 'OUTSIDE_SITE');
      expect(m['b']!.notCounted, isFalse);
      expect(WfTimekeeper.notCountedWords('OUTSIDE_SITE'), 'Saved but not counted: You are outside the site');
      expect(WfTimekeeper.notCountedWords('PHOTO_REQUIRED'), 'Saved but not counted: A photo is required');
      expect(WfTimekeeper.errorWords('OUTSIDE_SITE', 'x'), 'You are outside the site');
    });
    test('per-person photo rule overrides TkRules', () {
      const rules = TkRules(photoAtIn: true, photoAtOut: false);
      expect(WfTimekeeper.photoNeeded(rules, {}, 'in'), isTrue);
      expect(WfTimekeeper.photoNeeded(rules, {'photo_required_in': false}, 'in'), isFalse);
      expect(WfTimekeeper.photoNeeded(rules, {'photo_required_out': true}, 'out'), isTrue);
    });
    test('site fence: warn only when known and outside', () {
      final row = {'site_check': true, 'site_fence': {'lat': 31.5, 'lng': 74.3, 'radiusM': 200}};
      expect(WfGeoFence.outsideSiteFence(row, 31.5, 74.3), isFalse);
      expect(WfGeoFence.outsideSiteFence(row, 31.52, 74.3), isTrue);   // about 2.2 km
      expect(WfGeoFence.outsideSiteFence({...row, 'site_check': false}, 31.52, 74.3), isNull);
      expect(WfGeoFence.outsideSiteFence({'site_check': true}, 31.52, 74.3), isNull);
      expect(WfGeoFence.outsideSiteFence(row, null, null), isNull);
    });
    test('profile on top of the crew row', () {
      final r = WfTimekeeper.profileRow({'id': '1', 'full_name': 'A', 'state': 'not_marked', 'code': 'W1'}, {
        'father_name': 'B', 'phone': '0300', 'designation': 'Mason', 'code': '',
        'shift': {'name': 'Day', 'summary': '08:00–17:00'},
        'today': {'state': 'leave', 'in_at': null, 'out_at': null},
      });
      expect(r['father_name'], 'B');
      expect(r['code'], 'W1');   // blank in the profile: the crew row's kept
      expect(r['shift_name'], 'Day');
      expect(r['shift_summary'], '08:00–17:00');
      expect(r['state'], 'on_leave');
      expect(WfTimekeeper.profileRow({'id': '1'}, null), {'id': '1'});
    });
    test('recent days newest first', () {
      final d = WfTimekeeper.recentDays({'recent': [{'date': '2026-10-01', 'minutes': 60}, {'date': '2026-10-03', 'status': 'absent'}]});
      expect(d.map((e) => e['date']), ['2026-10-03', '2026-10-01']);
      expect(d.last['totalMinutes'], 60);
    });
    test('search also by phone and designation', () {
      final rows = <Map<String, dynamic>>[{'full_name': 'A', 'phone': '0300-111', 'designation': 'Mason'}];
      expect(WfTimekeeper.search(rows, '0300').length, 1);
      expect(WfTimekeeper.search(rows, 'mason').length, 1);
    });
  });

  group('site fence shapes', () {
    Map row(Map shape) => {'site_check': true, 'site_fence': {'locationId': 'L1', 'versionNo': 2, 'shape': shape}};
    test('circle', () {
      final r = row({'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 200});
      expect(WfGeoFence.outsideSiteFence(r, 31.5005, 74.3), isFalse);
      expect(WfGeoFence.outsideSiteFence(r, 31.52, 74.3), isTrue);
    });
    test('polygon', () {
      final r = row({'type': 'polygon', 'coordinates': [
        {'lat': 31.0, 'lng': 74.0}, {'lat': 31.0, 'lng': 74.1}, {'lat': 31.1, 'lng': 74.1}, {'lat': 31.1, 'lng': 74.0},
      ]});
      expect(WfGeoFence.outsideSiteFence(r, 31.05, 74.05), isFalse);
      expect(WfGeoFence.outsideSiteFence(r, 31.2, 74.05), isTrue);
    });
    test('rectangle', () {
      final r = row({'type': 'rectangle', 'ne': {'lat': 31.1, 'lng': 74.1}, 'sw': {'lat': 31.0, 'lng': 74.0}});
      expect(WfGeoFence.outsideSiteFence(r, 31.05, 74.05), isFalse);
      expect(WfGeoFence.outsideSiteFence(r, 31.05, 74.2), isTrue);
    });
    test('unknown or broken shape, or no fence: no hint', () {
      expect(WfGeoFence.outsideSiteFence(row({'type': 'hexagon'}), 31.0, 74.0), isNull);
      expect(WfGeoFence.outsideSiteFence(row({'type': 'polygon', 'coordinates': [{'lat': 1, 'lng': 1}]}), 31.0, 74.0), isNull);
      expect(WfGeoFence.outsideSiteFence({'site_check': true, 'site_fence': null}, 31.0, 74.0), isNull);
    });
  });

  group('round 5', () {
    String t(DateTime d) => '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
    test('timer and In since use the open session, else in_at', () {
      final row = {'state': 'in', 'in_at': '2026-10-16T15:28:00', 'session_in_at': '2026-10-16T15:30:00'};
      expect(WfTimekeeper.sessionStart(row), '2026-10-16T15:30:00');
      expect(WfTimekeeper.sessionStart({'in_at': 'x'}), 'x');
      expect(WfTimekeeper.timerText(WfTimekeeper.sessionStart(row), DateTime(2026, 10, 16, 15, 30, 5)), '00:00:05');
      expect(WfTimekeeper.attendanceLine(row, t), 'In since 15:30');
      expect(WfTimekeeper.attendanceLine({'state': 'in', 'in_at': '2026-10-16T15:28:00'}, t), 'In since 15:28');
    });
    test('finished sessions as rows', () {
      final row = {'sessions_today': [
        {'in': '2026-10-16T17:02:00', 'out': '2026-10-16T17:04:00', 'minutes': 2},
        {'in': '2026-10-16T18:00:00', 'out': null},
        {'in': '2026-10-16T08:00:00', 'out': '2026-10-16T09:30:00'},
      ]};
      final l = WfTimekeeper.sessionsToday(row);
      expect(l.length, 2);
      expect(WfTimekeeper.sessionText(l[0], t), 'In 17:02 → Out 17:04 · 2 min');
      expect(WfTimekeeper.sessionText(l[1], t), 'In 8:00 → Out 9:30 · 1h 30m');
      expect(WfTimekeeper.sessionsToday({}), isEmpty);
    });
    test('on leave: line, no clock-in, left out of Mark all, plain words', () {
      final row = {'state': 'on_leave', 'leave': {'type': 'Sick'}};
      expect(WfTimekeeper.attendanceLine(row, t), 'Today on leave · Sick');
      expect(WfTimekeeper.attendanceLine({'state': 'on_leave'}, t), 'Today on leave');
      expect(WfTimekeeper.attendanceAction(row), isNull);
      expect(WfTimekeeper.notMarked([Map<String, dynamic>.from(row)]), isEmpty);
      expect(WfTimekeeper.errorWords('ON_LEAVE', null), 'On leave today — not clocked in');
      expect(WfTimekeeper.notCountedWords('ON_LEAVE'), 'On leave today — not clocked in');
    });
    test('hub quick actions: 4 tiles, one Attendance', () {
      expect(kTkQuickActions.map((a) => a.$2), ['Register wager', 'Attendance', 'Wager leave', 'Terminate']);
    });
    for (final w in [320.0, 411.0]) {
      testWidgets('three action buttons fit at $w px', (tester) async {
        tester.view.physicalSize = Size(w, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: Padding(
          padding: const EdgeInsets.all(30),   // the list and card padding
          child: TkActionButtons(onIn: () {}, onOut: null, onLeave: () {}),
        ))));
        expect(tester.takeException(), isNull);
        expect(find.text('Clock In'), findsOneWidget);
        expect(find.text('Clock Out'), findsOneWidget);
        expect(find.text('Leave'), findsOneWidget);
        expect(find.byIcon(Icons.login_rounded), w < 340 ? findsNothing : findsOneWidget);
      });
    }
  });

  test('crew line: the last session, not first in / last out', () {
    expect(WfTimekeeper.lastSessionLine({'in_at': 'a', 'out_at': 'd', 'sessions_today': [
      {'in': 'a', 'out': 'b'}, {'in': 'c', 'out': 'd'}]}), 'In c · Out d');
    expect(WfTimekeeper.lastSessionLine({'in_at': 'a', 'out_at': 'b'}), 'In a · Out b');
  });

  test('worked today = sum of finished sessions', () {
    expect(WfTimekeeper.workedToday({'sessions_today': [{'minutes': 1}, {'minutes': 98}, {'minutes': null}]}),
        WfTimekeeper.minutesText(99));
  });

  group('round 6', () {
    test('geo reason words', () {
      expect(WfTimekeeper.geoWords({'reason': 'OUTSIDE', 'distanceM': 312.4}), 'Outside the allowed location (312 m away)');
      expect(WfTimekeeper.geoWords({'reason': 'NOT_ALLOCATED_HERE'}), 'Not allocated to this location');
      expect(WfTimekeeper.geoWords({'reason': 'NO_ALLOCATION'}), 'No location allocated — ask HR');
      expect(WfTimekeeper.geoWords({'reason': 'WEAK_GPS'}), 'GPS too weak — move to open sky and try again');
      expect(WfTimekeeper.geoWords({'reason': 'MOCK_LOCATION'}), 'Fake location detected');
      expect(WfTimekeeper.geoWords(null), isNull);
    });
    test('refused online / not counted offline with GEOFENCE_REFUSED', () {
      const geo = {'reason': 'OUTSIDE', 'distanceM': 80};
      expect(WfTimekeeper.resultWords(const TkResult('a', code: 'GEOFENCE_REFUSED', geo: geo)), 'Outside the allowed location (80 m away)');
      expect(WfTimekeeper.resultWords(const TkResult('a', ok: true, notCounted: true, refusedCode: 'GEOFENCE_REFUSED', geo: geo)),
          'Saved but not counted: Outside the allowed location (80 m away)');
      final m = WfTimekeeper.mapResults({'results': [{'clientRef': 'x', 'ok': false, 'error': {'code': 'GEOFENCE_REFUSED'}, 'geo': geo}]});
      expect(m['x']!.geo?['reason'], 'OUTSIDE');
      expect(WfTimekeeper.flagWords('out_outside_fence'), 'Clocked out outside the allowed location');
    });
    test('toast tone', () {
      expect(WfTimekeeper.markTone(const TkResult('a', ok: true)), 'success');
      expect(WfTimekeeper.markTone(const TkResult('a', ok: true, flags: ['outside_site'])), 'warning');
      expect(WfTimekeeper.markTone(const TkResult('a', ok: true, flags: ['out_outside_fence'])), 'warning');
      expect(WfTimekeeper.markTone(const TkResult('a', ok: true, notCounted: true)), 'warning');
      expect(WfTimekeeper.markTone(const TkResult('a', ok: true, queued: true)), 'info');
      expect(WfTimekeeper.markTone(const TkResult('a', ok: true, queued: true, code: 'SERVER_ERROR', message: 'm')), 'warning');
      expect(WfTimekeeper.markTone(const TkResult('a', code: 'NOT_IN')), 'error');
    });
    test('server error: retryable, its own message', () {
      expect(WfTimekeeper.isServerError('SERVER_ERROR', 200), isTrue);
      expect(WfTimekeeper.isServerError(null, 503), isTrue);
      expect(WfTimekeeper.isServerError('NOT_IN', 409), isFalse);
      expect(WfTimekeeper.resultWords(const TkResult('a', ok: true, queued: true, code: 'SERVER_ERROR', message: 'The server could not save this mark; it will be sent again')),
          'The server could not save this mark; it will be sent again');
    });
    test('fence hint for a geofenced person', () {
      final row = {'geofencing': true, 'fences': [
        {'locationId': 'A', 'name': 'Yard', 'shape': {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 100}},
        {'locationId': 'B', 'name': 'Depot', 'shape': {'type': 'rectangle', 'ne': {'lat': 31.61, 'lng': 74.41}, 'sw': {'lat': 31.6, 'lng': 74.4}}},
      ]};
      expect(WfTimekeeper.fenceHint(row, 31.5, 74.3), (false, null));         // inside the first
      expect(WfTimekeeper.fenceHint(row, 31.605, 74.405), (false, null));     // inside the second
      expect(WfTimekeeper.fenceHint(row, 31.51, 74.3), (true, 'Yard'));       // outside both, nearest Yard
      expect(WfTimekeeper.fenceHint(row, 31.62, 74.42), (true, 'Depot'));
      expect(WfTimekeeper.fenceHint({'geofencing': true, 'fences': [{'shape': {'type': 'hexagon'}}]}, 31.0, 74.0), (null, null));
    });
    test('not geofenced: the site hint as before', () {
      final row = {'site_check': true, 'site_fence': {'shape': {'type': 'circle', 'center': {'lat': 31.5, 'lng': 74.3}, 'radiusM': 200}}};
      expect(WfTimekeeper.fenceHint(row, 31.52, 74.3).$1, isTrue);
      expect(WfTimekeeper.fenceHint(row, 31.5, 74.3).$1, isFalse);
    });
  });

  test('Mark all summary: queued and server-error marks are waiting, not marked', () {
    final res = [
      const TkResult('a', ok: true),
      const TkResult('b', ok: true, flags: ['outside_site']),
      const TkResult('c', ok: true, queued: true),
      const TkResult('d', ok: true, queued: true, code: 'SERVER_ERROR', message: 'm'),
      const TkResult('e', ok: true, notCounted: true),
      const TkResult('f', code: 'NOT_IN'),
    ];
    expect(WfTimekeeper.markSummary(res, 6), '2 of 6 marked · 2 waiting to send');
    expect(WfTimekeeper.markSummary(const [TkResult('a', ok: true)], 1), '1 of 1 marked');
  });

  group('round 7', () {
    test('requireOwnClockIn from the rules, default false', () {
      expect(TkRules.fromJson({'requireOwnClockIn': true}).requireOwnClockIn, isTrue);
      expect(TkRules.fromJson({}).requireOwnClockIn, isFalse);
      expect(const TkRules().requireOwnClockIn, isFalse);
    });
    test('marking held back only when the rule is on and I am not clocked in', () {
      const on = TkRules(requireOwnClockIn: true), off = TkRules();
      expect(WfTimekeeper.markingBlocked(on, false), isTrue);
      expect(WfTimekeeper.markingBlocked(on, true), isFalse);
      expect(WfTimekeeper.markingBlocked(off, false), isFalse);
    });
    test('TIMEKEEPER_NOT_CLOCKED_IN words, online and not counted', () {
      expect(WfTimekeeper.errorWords('TIMEKEEPER_NOT_CLOCKED_IN', 'x'), 'Clock in yourself first to mark your crew');
      expect(WfTimekeeper.notCountedWords('TIMEKEEPER_NOT_CLOCKED_IN'), 'Clock in yourself first to mark your crew');
      expect(WfTimekeeper.resultWords(const TkResult('a', ok: true, notCounted: true, refusedCode: 'TIMEKEEPER_NOT_CLOCKED_IN')),
          'Clock in yourself first to mark your crew');
    });
    test("the server's geo message wins, ours is the fallback", () {
      expect(WfTimekeeper.geoWords({'reason': 'MOCK_LOCATION', 'message': 'Fake GPS detected'}), 'Fake GPS detected');
      expect(WfTimekeeper.geoWords({'reason': 'WEAK_GPS', 'message': ' '}), 'GPS too weak — move to open sky and try again');
    });
  });
}
