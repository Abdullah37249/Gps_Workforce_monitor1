// Run 2 rulings (owner, 2026-10-14): location-off grace, worked today, short-break reminders,
// running task on the timesheet, the /config employee row.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/ViewModels/location_tracker_bulk_viewmodel.dart' show serviceYieldsToApp;
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_event_chain.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_clockin_blocked.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_loc_off_grace.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_short_break_reminders.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_tasks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_worked_today.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F38 location off: 2-minute grace', () {
    final off = DateTime(2026, 10, 14, 10, 0).millisecondsSinceEpoch;
    test('inside 2 minutes → no clock-out', () {
      expect(locOffGraceOver(off, DateTime(2026, 10, 14, 10, 1, 59)), isFalse);
    });
    test('at 2 minutes → clock-out', () {
      expect(locOffGraceOver(off, DateTime(2026, 10, 14, 10, 2)), isTrue);
    });
  });

  group('F20/F60 worked today', () {
    test('breaks are taken off', () {
      expect(WfWorkedToday.text(earlierSec: 0, session: const Duration(minutes: 40), breakSec: 17 * 60), '00:23:00');
    });
    test('earlier sessions add up; never below zero', () {
      expect(WfWorkedToday.text(earlierSec: 33 * 60, session: const Duration(minutes: 10), breakSec: 0), '00:43:00');
      expect(WfWorkedToday.text(earlierSec: 0, session: const Duration(minutes: 1), breakSec: 600), '00:00:00');
    });
    test('the ledger keeps each session by its clock-in', () async {
      SharedPreferences.setMockInitialValues({});
      final p = await SharedPreferences.getInstance();
      final first = DateTime(2026, 10, 14, 16, 47);
      await WfWorkedToday.record(p, first, DateTime(2026, 10, 14, 17, 37));
      final second = DateTime(2026, 10, 14, 18, 1);
      await WfWorkedToday.record(p, second, DateTime(2026, 10, 14, 18, 5));
      expect(WfWorkedToday.earlierSeconds(p, second), 50 * 60);
      expect(WfWorkedToday.earlierSeconds(p, first), 4 * 60);
    });
  });

  group('F26 short break: remind, then end 5 min late', () {
    final planned = DateTime(2026, 10, 14, 17, 7);
    test('two reminders, only those still ahead', () {
      expect(shortBreakReminders(planned, DateTime(2026, 10, 14, 16, 55)).map((r) => r.at),
          [DateTime(2026, 10, 14, 17, 5), planned]);
      expect(shortBreakReminders(planned, DateTime(2026, 10, 14, 17, 6)).length, 1);
    });
    test('a short break ends 5 min past its limit; lunch at its planned end', () {
      final iso = planned.toUtc().toIso8601String();
      expect(WfBreaks.autoEndAt({'type': 'short', 'plannedEnd': iso}), DateTime(2026, 10, 14, 17, 12));
      expect(WfBreaks.autoEndAt({'type': 'lunch', 'plannedEnd': iso}), planned);
    });
  });

  group('F22 running task on the timesheet', () {
    final day = DateTime(2026, 10, 14);
    final now = DateTime(2026, 10, 14, 17, 30);
    test('time so far is shown', () {
      final e = runningTimesheetEntry(running: {'code': 'TSK-00003', 'started_at': DateTime(2026, 10, 14, 17, 0).toUtc().toIso8601String()},
          dayEntries: const [], day: day, now: now);
      expect(e?['minutes'], 30);
      expect(e?['task_code'], 'TSK-00003');
    });
    test('not added when the server already has a running entry', () {
      expect(runningTimesheetEntry(running: {'code': 'X'}, dayEntries: [{'running': true}], day: day, now: now), isNull);
    });
    test('started yesterday → counted from midnight', () {
      final e = runningTimesheetEntry(running: {'started_at': DateTime(2026, 10, 13, 23, 0).toUtc().toIso8601String()},
          dayEntries: const [], day: day, now: DateTime(2026, 10, 14, 0, 20));
      expect(e?['minutes'], 20);
    });
  });

  group('F15 CLOCK_IN_BLOCKED', () {
    test('agreed reasons', () {
      expect(clockInBlockedReason('geofence'), 'geofence');
      expect(clockInBlockedReason('mock'), 'mock_location');
      expect(clockInBlockedReason('gpsfix'), 'no_gps');
      expect(clockInBlockedReason('locperm'), 'permission');
      expect(clockInBlockedReason('autotime'), 'auto_time_off');
      expect(clockInBlockedReason('devopts'), 'other');
    });
    test('mock wins over geofence; nothing failed → nothing sent', () {
      expect(clockInBlockedPick({'geofence': 'Outside', 'mock': 'Mock'})?.key, 'mock');
      expect(clockInBlockedPick({}), isNull);
      expect(clockInBlockedPick({'geofence': 'Location is off', 'gpsfix': 'No GPS fix', 'locsvc': 'Off'})?.key, 'locsvc');
    });
    test('source is "user"', () {
      expect(WfApi.eventDefaults({'type': 'CLOCK_IN_BLOCKED'}, null)['source'], 'user');
    });
  });

  group('chain lease (retest fork at seq 88)', () {
    test('free when nobody holds it, it is ours, or it ran out', () {
      expect(WfEventChain.leaseFree(null, null, 'a', 1000), isTrue);
      expect(WfEventChain.leaseFree('a', 5000, 'a', 1000), isTrue);
      expect(WfEventChain.leaseFree('b', 900, 'a', 1000), isTrue);
    });
    test('held by the other isolate → wait', () {
      expect(WfEventChain.leaseFree('b', 5000, 'a', 1000), isFalse);
    });
  });

  group('home card (owner 15 Oct)', () {
    test('today line', () {
      expect(WfWorkedToday.todayLine(3 * 3600 + 56 * 60 + 30, 3), 'Today 3 h 56 m · 3 sessions');
      expect(WfWorkedToday.todayLine(600, 1), 'Today 10 m');
    });
    test('auto clock-out line only today, in plain words', () {
      final now = DateTime(2026, 10, 15, 14, 30);
      final raw = '{"atMs":${DateTime(2026, 10, 15, 14, 15).millisecondsSinceEpoch},"reason":"System Clock out - On Shift end"}';
      expect(WfWorkedToday.autoOutLine(raw, now, (d) => '2:15 PM'), 'Clocked out automatically at 2:15 PM (shift end)');
      expect(WfWorkedToday.autoOutLine(raw, DateTime(2026, 10, 16, 9), (d) => 'x'), isNull);
      expect(WfWorkedToday.autoOutWhy('System Clockout - Location Off'), 'location turned off');
    });
  });

  test('F79: heartbeat configVersion never missing when a version is known', () {
    expect(WfApi.heartbeatConfigVersion('abc', '"zzz"'), 'abc');
    expect(WfApi.heartbeatConfigVersion(null, '"e1e312c76627525f"'), 'e1e312c76627525f');
    expect(WfApi.heartbeatConfigVersion('', 'W/"x1"'), 'x1');
    expect(WfApi.heartbeatConfigVersion(null, null), isNull);
  });

  test('F82: the service takes over when the app holds the lease but stopped recording', () {
    const now = 1000000;
    expect(serviceYieldsToApp(leaseOwner: 'app', leaseUntil: now + 100000, lastPointMs: now - 30000, nowMs: now, intervalS: 60, heartbeatS: 60), isTrue);
    expect(serviceYieldsToApp(leaseOwner: 'app', leaseUntil: now + 100000, lastPointMs: now - 90000, nowMs: now, intervalS: 60, heartbeatS: 60), isFalse);
    expect(serviceYieldsToApp(leaseOwner: 'service', leaseUntil: now + 100000, lastPointMs: now - 10, nowMs: now, intervalS: 60, heartbeatS: 60), isFalse);
    expect(serviceYieldsToApp(leaseOwner: 'app', leaseUntil: now - 1, lastPointMs: now - 10, nowMs: now, intervalS: 60, heartbeatS: 60), isFalse);
  });
}
