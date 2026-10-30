import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_job_screen.dart' show hdTimes12;
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_jobs_screen.dart' show hdJobsQueryRange, hdJobsRange;
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_ticket_screen.dart' show hdSystemText, hdWorkDoneText;
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_wager_screen.dart' show tkRateError;
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

// v10.10 run 1 (5 phones, 10 Oct 2026): Help Desk, field jobs and TimeKeeper findings.
void main() {
  group('TimeKeeper', () {
    test('WF #13: photo_url null means no photo (no address, no 404 loop)', () {
      const base = 'https://h.example/api/v1/mobile';
      expect(WfTimekeeper.photoUrlOf({'id': '7', 'photo_url': null}, base), isNull);
      expect(WfTimekeeper.photoUrlOf({'id': '7', 'photo_url': ''}, base), isNull);
      expect(WfTimekeeper.photoUrlOf({'id': '7', 'photo_url': '/api/v1/mobile/timekeeper/people/7/photo'}, base),
          'https://h.example/api/v1/mobile/timekeeper/people/7/photo');
      // an older server without the key: the photo route by id
      expect(WfTimekeeper.photoUrlOf({'id': '7'}, base), '$base/timekeeper/people/7/photo');
      // a failed address is not tried again
      final url = WfTimekeeper.photoUrlOf({'id': '8'}, base)!;
      WfTimekeeper.failedPhotos.add(url);
      expect(WfTimekeeper.photoUrl({'id': '8'}, apiBase: base), isNull);
      WfTimekeeper.failedPhotos.remove(url);
    });

    test('T1 / WF #15: day chips start at the role\'s first day', () {
      final today = DateTime(2026, 10, 10);
      expect(WfTimekeeper.dayChips(today, null).length, 8);
      final c = WfTimekeeper.dayChips(today, DateTime(2026, 10, 9));
      expect(c, [DateTime(2026, 10, 10), DateTime(2026, 10, 9)]);
      // a role that starts today: only today
      expect(WfTimekeeper.dayChips(today, today), [today]);
      // a first day in the future (clock trouble) still shows today
      expect(WfTimekeeper.dayChips(today, DateTime(2026, 10, 12)), [today]);
      // across a month end
      expect(WfTimekeeper.dayChips(DateTime(2026, 11, 1), DateTime(2026, 10, 30)).last, DateTime(2026, 10, 30));
    });

    test('T4: an earlier day with no mark-out is "out_missing"', () {
      expect(WfTimekeeper.shownState({'state': 'in', 'in_at': 'x'}, isToday: false), 'out_missing');
      expect(WfTimekeeper.shownState({'state': 'in'}, isToday: true), 'in');
      expect(WfTimekeeper.shownState({'state': 'out', 'out_at': 'y'}, isToday: false), 'out');
    });

    test('T3: hours between in and out', () {
      expect(WfTimekeeper.hoursText('2026-10-10T03:00:00Z', '2026-10-10T10:30:00Z'), '7h 30m');
      expect(WfTimekeeper.hoursText('2026-10-10T03:00:00Z', '2026-10-10T05:00:00Z'), '2h');
      expect(WfTimekeeper.hoursText('2026-10-10T03:00:00Z', '2026-10-10T03:20:00Z'), '20m');
      expect(WfTimekeeper.hoursText('2026-10-10T03:00:00Z', null), '');
      expect(WfTimekeeper.hoursText('2026-10-10T05:00:00Z', '2026-10-10T03:00:00Z'), '');
    });

    test('T6: accepted marks show at once; refused ones change nothing', () {
      final rows = [
        {'id': '1', 'state': 'not_marked'},
        {'id': '2', 'state': 'in', 'in_at': '2026-10-10T03:00:00Z'},
        {'id': '3', 'state': 'not_marked'},
      ];
      final at = DateTime.utc(2026, 10, 10, 6);
      final marks = [
        TkMark(const TkPerson('1', 'A', 'C1'), 'in', 'r1', at),
        TkMark(const TkPerson('2', 'B', 'C2'), 'out', 'r2', at),
        TkMark(const TkPerson('3', 'C', 'C3'), 'in', 'r3', at),
      ];
      final out = WfTimekeeper.applyMarks(rows, marks, const [
        TkResult('r1', ok: true),
        TkResult('r2', ok: true, queued: true),
        TkResult('r3', code: 'ON_LEAVE'),
      ]);
      expect(out[0]['state'], 'in');
      expect(out[0]['in_at'], '2026-10-10T06:00:00.000Z');
      expect(out[1]['state'], 'out');
      expect(out[1]['_waiting'], isTrue);
      expect(out[1]['in_at'], '2026-10-10T03:00:00Z');
      expect(out[2]['state'], 'not_marked');
      expect(rows[0]['state'], 'not_marked');   // the input is not changed
    });

    test('T5 / T8: leave and termination sent for the crew are kept and shown', () {
      final now = DateTime.utc(2026, 10, 10, 7);
      final leave = WfTimekeeper.sentRequest('leave',
          {'clientRef': 'c1', 'personId': 'p1', 'from': '2026-10-14', 'to': '2026-10-15'}, 'Wager 1',
          const FoResult.sent({'code': 'LV-00004', 'id': '9'}), now: now);
      expect(leave['code'], 'LV-00004');
      expect(leave['status'], 'pending');
      final term = WfTimekeeper.sentRequest('termination', {'clientRef': 'c2', 'personId': 'p2', 'lastWorkingDay': '2026-10-10'},
          'Wager 2', const FoResult.queued(), now: now);
      expect(term['status'], 'waiting');
      final today = DateTime(2026, 10, 10);
      expect(WfTimekeeper.openRequestFor([leave, term], 'p1', today), 'leave');
      expect(WfTimekeeper.openRequestFor([leave, term], 'p2', today), 'termination');
      expect(WfTimekeeper.openRequestFor([leave], 'p1', DateTime(2026, 10, 16)), isNull);   // the leave is over
      // HR decided: the status comes from GET /timekeeper/leave items
      final merged = WfTimekeeper.mergeLeaveStatus([leave, term], 'p1', [
        {'code': 'LV-00004', 'status': 'approved', 'decision_note': 'ok'},
      ]);
      expect(merged.first['status'], 'approved');
      expect(merged.first['note'], 'ok');
      expect(merged.last['status'], 'waiting');
      expect(WfTimekeeper.openRequestFor(merged, 'p1', today), isNull);
      // 90 days, newest first
      final old = {...leave, 'clientRef': 'c0', 'at': '2026-06-01T00:00:00Z'};
      expect([for (final e in WfTimekeeper.keepRecent([old, leave, term], now)) e['clientRef']], ['c1', 'c2']);
    });

    test('T10: the rate must be a plain amount', () {
      expect(tkRateError('', 'daily'), 'Enter the daily rate');
      expect(tkRateError('abc-1.5.5', 'daily'), startsWith('Enter a valid daily rate'));
      expect(tkRateError('0', 'monthly'), startsWith('Enter a valid monthly salary'));
      expect(tkRateError('1500', 'daily'), isNull);
      expect(tkRateError('1500.50', 'daily'), isNull);
    });
  });

  group('Help Desk', () {
    test('H1: replies and notes waiting on the phone, oldest first, for this ticket only', () {
      final queue = <Map<String, dynamic>>[
        {'kind': 'hd_message', 'path': '/helpdesk/tickets/T1/messages', 'body': {'kind': 'agent_reply', 'body': 'second', 'recordedAt': '2026-10-10T07:10:35Z', 'clientRef': 'b'}, 'photos': []},
        {'kind': 'hd_message', 'path': '/helpdesk/tickets/T2/messages', 'body': {'kind': 'agent_reply', 'body': 'other'}, 'photos': []},
        {'kind': 'hd_job', 'path': '/helpdesk/jobs/J/check-in', 'body': {}},
        {'kind': 'hd_message', 'path': '/helpdesk/tickets/T1/messages', 'body': {'kind': 'internal_note', 'body': 'first', 'recordedAt': '2026-10-10T07:10:13Z', 'clientRef': 'a'}, 'photos': [{}, {}]},
      ];
      final l = WfHelpDesk.queuedMessagesOf(queue, 'T1');
      expect([for (final m in l) m['body']], ['first', 'second']);
      expect(l.first['kind'], 'internal_note');
      expect(l.first['_photos'], 2);
      expect(l.every((m) => m['_queued'] == true), isTrue);
    });

    test('H2: warranty read the same way from the state or the end date', () {
      final today = DateTime(2026, 10, 10);
      expect(WfHelpDesk.warrantyState('soon', '2027-01-01', today), 'soon');   // the server's state wins
      expect(WfHelpDesk.warrantyState(null, '2026-10-30', today), 'soon');
      expect(WfHelpDesk.warrantyState('none', '2026-10-30', today), 'soon');   // "none" with an end date
      expect(WfHelpDesk.warrantyState(null, '2027-06-01', today), 'active');
      expect(WfHelpDesk.warrantyState(null, '2026-10-01', today), 'expired');
      expect(WfHelpDesk.warrantyState(null, null, today), isNull);
      // the job (asset_* fields, no state) and the picker (state) now agree
      final job = {'asset_warranty_until': '2026-10-30'};
      final picker = {'warranty_state': 'soon', 'warranty_until': '2026-10-30'};
      expect(WfHelpDesk.warrantyOf(job, prefix: 'asset_', today: today), WfHelpDesk.warrantyOf(picker, today: today));
      expect(WfHelpDesk.warrantyOf(job, prefix: 'asset_', today: today).$1, 'Warranty ends soon');
    });

    test('H3: a step kept on this phone is "saved offline" even when it was sent 17 s later', () {
      final done = {'to_status': 'done', 'recorded_at': '2026-10-10T06:58:46.120Z', 'at': '2026-10-10T06:59:03Z'};
      expect(WfHelpDesk.eventSavedOffline(done, const []), isFalse);
      expect(WfHelpDesk.eventSavedOffline(done, const ['2026-10-10T06:58:46.000Z']), isTrue);
      expect(WfHelpDesk.eventSavedOffline(done, const ['2026-10-10T06:50:00.000Z']), isFalse);
      expect(WfHelpDesk.eventSavedOffline({...done, 'flags': ['offline']}, const []), isTrue);
      expect(WfHelpDesk.eventSavedOffline({'recorded_at': '2026-10-10T06:52:00Z', 'at': '2026-10-10T06:59:03Z'}, const []), isTrue);
      expect(WfHelpDesk.eventSavedOffline({...done, '_queued': true}, const ['2026-10-10T06:58:46.000Z']), isFalse);
    });

    test('H7: a step saved offline shows in the history as waiting', () {
      final j = WfHelpDesk.applyLocalStep({'status': 'planned', 'events': [{'to_status': 'planned'}]}, 'check-in',
          {'recordedAt': '2026-10-10T06:53:00Z'});
      final ev = (j['events'] as List).last as Map;
      expect(ev['to_status'], 'checked_in');
      expect(ev['_queued'], isTrue);
      expect(WfHelpDesk.eventLabel(ev), 'On site');
      final out = WfHelpDesk.applyLocalStep(j, 'check-out', {'outcome': 'not_done'});
      expect(((out['events'] as List).last as Map)['to_status'], 'not_done');
      expect((j['events'] as List).length, 2);   // the input is not changed
    });

    test('H5: Done goes by the day the job was finished', () {
      final today = DateTime(2026, 10, 10);
      final shown = hdJobsRange('done', null, today);
      final q = hdJobsQueryRange('done', shown);
      expect(q.start.isBefore(DateTime(2026, 10, 9)), isTrue);
      expect(hdJobsQueryRange('open', shown), shown);
      final rows = <Map<String, dynamic>>[
        {'code': 'FJ-2', 'planned_date': '2026-10-09', 'checked_out_at': DateTime(2026, 10, 10, 11, 58).toUtc().toIso8601String()},
        {'code': 'FJ-1', 'planned_date': '2026-10-10', 'checked_out_at': DateTime(2026, 10, 8, 12).toUtc().toIso8601String()},
        {'code': 'FJ-3', 'planned_date': '2026-10-10'},
        {'code': 'FJ-4', 'planned_date': '2026-10-01'},
      ];
      expect([for (final j in WfHelpDesk.finishedIn(rows, shown.start, shown.end)) j['code']], ['FJ-2', 'FJ-3']);
    });

    test('H9: raw keys in words; 24-hour times as the app writes them', () {
      expect(WfHelpDesk.words('in_progress'), 'In progress');
      expect(WfHelpDesk.words('walk_in'), 'Walk-in');
      expect(WfHelpDesk.words('app'), 'App');
      expect(WfHelpDesk.words('something_new'), 'Something new');
      expect(WfHelpDesk.statusLabel({'status': 'assigned'}), 'Assigned');
      expect(WfHelpDesk.statusLabel({'status': 'assigned', 'status_label': 'Given to you'}), 'Given to you');
      expect(hdTimes12('09 Oct 2026 15:00–20:00'), '09 Oct 2026 03:00 PM–08:00 PM');
      expect(hdTimes12('at 9:05 AM'), 'at 9:05 AM');
      expect(hdTimes12('00:30'), '12:30 AM');
    });

    test('H12: taking a ticket yourself reads plainly', () {
      expect(hdSystemText('Taken from the queue to Touseef by Touseef'), 'Touseef took it from the queue');
      expect(hdSystemText('Taken from the queue to Ali by Sara'), 'Taken from the queue to Ali by Sara');
    });

    test('H17: the work done typed in the details is not asked again', () {
      final fields = [
        {'id': 'f1', 'name': 'Connection type'},
        {'id': 'f2', 'name': 'Work done'},
      ];
      expect(hdWorkDoneText(fields, {'f1': 'Fiber', 'f2': ' Replaced the router '}), 'Replaced the router');
      expect(hdWorkDoneText(fields, {'f1': 'Fiber'}), isNull);
    });
  });

  test('ranges are DateTimeRange', () => expect(hdJobsRange('open', null, DateTime(2026, 10, 10)), isA<DateTimeRange>()));
}
