// Phase 0 (17 Oct audit): release-blocker fixes — pure rules.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_repository.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_wipe.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/ViewModels/attendance_view_model.dart';
import 'package:GPS_Workforce_Monitor/Services/live_distance.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_policy.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_privacy.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_background_sync.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_auth.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_tasks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_today.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_push.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

void main() {
  group('C1: old native location buffer is imported by Dart (never by plain native SQLite)', () {
    test('records map to queued points; no position or 0,0 is skipped; session unknown', () {
      const json = '''[
        {"locationtracking_id":"KT-1","locationtracking_date":"2026-10-12","locationtracking_time":"09:00:05",
         "user_id":"E1","booker_name":"Ali","designation":"","company_code":"METAX1",
         "lat_in":31.5,"lng_in":74.3,"accuracy":12.5,"timestamp_ms":1760259605000},
        {"lat_in":0.0,"lng_in":0.0,"locationtracking_id":"KT-2"},
        {"lng_in":74.3},
        {"lat_in":"31.6","lng_in":"74.4","at_utc":"2026-10-12T04:01:00.000Z","company_code":null,"accuracy":0}
      ]''';
      final rows = DBHelper.legacyNativePointRows(json, companyCode: 'NOW1', nowMs: 99);
      expect(rows.length, 2);
      expect(rows[0]['locationtracking_id'], 'KT-1');
      expect(rows[0]['at_utc'], '2025-10-12T09:00:05.000Z');
      expect(rows[0]['accuracy'], 12.5);
      expect(rows[0]['designation'], 'GPS');
      expect(rows[0]['company_code'], 'METAX1');
      expect(rows[0]['posted'], 0);
      expect(rows[0].containsKey('session_id'), isTrue);
      expect(rows[0]['session_id'], isNull);
      expect(rows[1]['locationtracking_id'], 'LEGACY-99-3');
      expect(rows[1]['lat_in'], 31.6);
      expect(rows[1]['at_utc'], '2026-10-12T04:01:00.000Z');
      expect(rows[1]['company_code'], 'NOW1');          // "null" in the file → the company now
      expect(rows[1].containsKey('accuracy'), isFalse);  // 0 = no accuracy, never "perfect"
    });
    test('an empty file gives nothing; a non-array is refused (the file is kept aside)', () {
      expect(DBHelper.legacyNativePointRows('  ', nowMs: 1), isEmpty);
      expect(() => DBHelper.legacyNativePointRows('{"a":1}', nowMs: 1), throwsFormatException);
      expect(() => DBHelper.legacyNativePointRows('[1,', nowMs: 1), throwsFormatException);
    });
  });

  group('A1/A2/E3: clock replies are read honestly', () {
    test('clock-in: already clocked in and a stored-but-refused 200 are refusals, not successes', () {
      expect(AttendanceRepository.classifyForTest(409, '{"code":"ALREADY_CLOCKED_IN","message":"Already clocked in"}'), 'rejected');
      expect(AttendanceRepository.classifyForTest(200,
          '{"refused":true,"accepted":false,"code":"GEOFENCE_REFUSED","sessionId":null,"geo":{"reason":"OUTSIDE"}}'), 'rejected');
      expect(AttendanceRepository.classifyForTest(200, '{"id":"a","receipt":{"status":"refused","code":"SELFIE_REQUIRED"}}'), 'rejected');
      expect(AttendanceRepository.classifyForTest(200, '{"id":"a","sessionId":"s","duplicate":false}'), 'success');
      expect(AttendanceRepository.classifyForTest(200, '{"id":"a","duplicate":true,"receipt":{"status":"stored"}}'), 'success');
      expect(AttendanceRepository.classifyForTest(409, '{"code":"CONSENT_REQUIRED"}'), 'retryable');
      expect(AttendanceRepository.classifyForTest(409, '{"code":"GEOFENCE_REFUSED"}'), 'rejected');
    });
    test('clock-out: a coded 409 refuses it; only ALREADY_CLOCKED_OUT and an old uncoded duplicate count as stored', () {
      for (final c in ['AFTER_SIGN_OUT', 'APP_DISABLED', 'EMPLOYEE_INACTIVE', 'NOT_CLOCKED_IN']) {
        expect(AttendanceOutRepository.classifyForTest(409, '{"code":"$c"}'), 'rejected', reason: c);
      }
      expect(AttendanceOutRepository.classifyForTest(409, '{"code":"CONSENT_REQUIRED"}'), 'retryable');
      expect(AttendanceOutRepository.classifyForTest(409, '{"code":"ALREADY_CLOCKED_OUT"}'), 'success');
      expect(AttendanceOutRepository.classifyForTest(200, '{"refused":true,"code":"ALREADY_CLOCKED_OUT"}'), 'success');
      expect(AttendanceOutRepository.classifyForTest(200, '{"refused":true,"code":"GEOFENCE_REFUSED","message":"x"}'), 'rejected');
      expect(AttendanceOutRepository.classifyForTest(409, '{"status":"DUPLICATE"}'), 'success');
      expect(AttendanceOutRepository.classifyForTest(200, '{"id":"o1"}'), 'success');
    });
    test('C2: a clock-out waits only while its clock-in is unsent or to be retried', () {
      expect(AttendanceOutRepository.clockInBlocksClockOut(0), isTrue);
      expect(AttendanceOutRepository.clockInBlocksClockOut(2), isTrue);
      expect(AttendanceOutRepository.clockInBlocksClockOut(1), isFalse);
      expect(AttendanceOutRepository.clockInBlocksClockOut(3), isFalse);   // refused: stored refused too
      expect(AttendanceOutRepository.clockInBlocksClockOut(null), isFalse); // no row: never blocked for ever
    });
    test('the employee is told the real reason', () {
      expect(AttendanceViewModel.clockInRefusalText(code: 'ALREADY_CLOCKED_IN', message: 'x', status: 409),
          contains('already clocked in on the server'));
      expect(AttendanceViewModel.clockInRefusalText(code: 'ALREADY_CLOCKED_IN', message: 'x', status: 409, clockOutWaiting: true),
          contains('last clock-out has not reached it yet'));
      // 28 Oct (§7): the app's own words with what to do, by geo.reason; never a raw code
      expect(AttendanceViewModel.clockInRefusalText(code: 'GEOFENCE_REFUSED', message: 'Outside the site', status: 409, distanceM: 312.4),
          'You are outside your work area. Move inside it and clock in again. (312 m away)');
      expect(AttendanceViewModel.clockInRefusalText(code: 'GEOFENCE_REFUSED', message: 'x', status: 409, geoReason: 'NOT_ALLOCATED_HERE'),
          contains('not assigned to this place'));
      for (final c in ['PLACE_REQUIRED', 'SELFIE_REQUIRED', 'MOCK_LOCATION', 'WEAK_GPS', 'NO_SHIFT', 'CLOCKIN_NOT_OPEN', 'CLOCKIN_CLOSED']) {
        final t = AttendanceViewModel.clockInRefusalText(code: c, message: 'server words', status: 409);
        expect(t, isNot(contains(c)), reason: c);
        expect(t, isNot('server words'), reason: c);
      }
      expect(AttendanceViewModel.clockInRefusalText(code: 'SOMETHING_NEW', message: 'Server says why.', status: 409), 'Server says why.');
      expect(AttendanceViewModel.clockInRefusalText(code: '', message: '', status: 400), isNot(contains('400')));
      expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"GEOFENCE_REFUSED"}'),
          'The server did not accept this clock-in (GEOFENCE_REFUSED).');
      expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"OVERTIME_NOT_ALLOWED"}'), contains('overtime is not allowed'));
      expect(WfOvertimeRules.refusedMessage('{"refused":true,"code":"NO_SHIFT"}'), WfOvertimeRules.noShiftText);
    });
  });

  group('E1/E2: a sign-out never promises what it cannot keep', () {
    test('visit results in the queue are counted as not kept', () {
      expect(WfOutbox.notKeptVisitActions([
        '{"id":"1","type":"start","visitId":"v"}',
        '{"id":"2","type":"complete","visitId":"v","outcome":"done"}',
        'not json',
      ]), 1);
    });
    test('the question names what is deleted', () {
      expect(WfWipe.unsentText(3, 0), contains('they stay on this phone (encrypted)'));
      final t = WfWipe.unsentText(3, 1);
      expect(t, contains('2 records stay on this phone'));
      expect(t, contains('1 record (visit results or vehicle forms) can be sent only while you are signed in'));
      expect(WfWipe.unsentText(1, 1), isNot(contains('stay on this phone')));
      // owner (20 Oct): the warning's wording
      expect(WfWipe.unsentText(3, 0), startsWith("3 records haven't been sent yet. Connect to the internet and wait for them to send before signing out."));
      expect(WfWipe.unsentText(1, 0), startsWith("1 record hasn't been sent yet."));
    });
  });

  group('B1–B5: distance travelled is honest', () {
    // ~111.2 m per 0.001 degree of latitude
    DistanceFix f(double dLat, int sec, {double acc = 5, double spd = -1}) =>
        DistanceFix(lat: 31.0 + dLat, lng: 74.0, accuracyM: acc, atMs: sec * 1000, speedMps: spd);

    test('B2: standing still for 20 min adds no "uncertain" km, and the departure step is counted', () {
      final s = LiveDistanceState();
      addFix(s, f(0, 0, acc: 8));
      // 40 fixes every 30 s wandering a few metres (GPS jitter)
      for (var i = 1; i <= 40; i++) {
        addFix(s, f((i % 2 == 0 ? 0.00004 : -0.00004), i * 30, acc: 8));
      }
      expect(s.uncertainM, 0);
      expect(s.countedM, 0);
      // walks away: 30 s later 120 m north
      addFix(s, f(0.00108, 41 * 30, acc: 6, spd: 4));
      expect(s.countedM, closeTo(120, 2));
      expect(s.uncertainM, 0);
    });
    test('B2: a real gap (no fixes for 6 min) still goes to uncertain', () {
      final s = LiveDistanceState();
      addFix(s, f(0, 0));
      addFix(s, f(0.01, 360));   // 1.1 km after 6 min with no fixes in between
      expect(s.countedM, 0);
      expect(s.uncertainM, closeTo(1112, 5));
    });
    test('B2: after standing still, a 5 km spike 30 s later is a jump, not distance', () {
      final s = LiveDistanceState();
      addFix(s, f(0, 0));
      for (var i = 1; i <= 20; i++) { addFix(s, f(0, i * 30)); }   // 10 min still
      addFix(s, f(0.045, 21 * 30));   // 5 km in 30 s
      expect(s.countedM, 0);
      expect(s.jumpsExcluded, 1);
    });
    test('B3: unknown speed (0.0 without speed accuracy) is unknown, so fast driving is counted', () {
      expect(knownSpeedMps(0.0, 0.0), -1);
      expect(knownSpeedMps(0.0, 0.4), 0.0);
      expect(knownSpeedMps(22.0, 0.8), 22.0);
      expect(knownBearing(0.0, 0.0), isNull);
      expect(knownBearing(90.0, 5.0), 90.0);
      final s = LiveDistanceState();
      addFix(s, f(0, 0));
      addFix(s, f(0.0054, 30, spd: knownSpeedMps(0.0, 0.0)));   // 600 m in 30 s = 72 km/h, speed unknown
      expect(s.jumpsExcluded, 0);
      expect(s.countedM, closeTo(600, 5));
    });
    test('B4: the last movement is the anchor time of the same session', () {
      expect(lastMovementAtMs({'clockIn': 'A', 'm': 10, 'anchor': {'lat': 1, 'lng': 2, 'atMs': 1234}}, clockIn: 'A'), 1234);
      expect(lastMovementAtMs({'clockIn': 'B', 'anchor': {'atMs': 1234}}, clockIn: 'A'), isNull);
      expect(lastMovementAtMs({'clockIn': 'A', 'atMs': 99}, clockIn: 'A'), 99);   // the old shape
      expect(lastMovementAtMs({'clockIn': 'A'}, clockIn: 'A'), isNull);
    });
    test('the saved state keeps the last fix seen across restarts', () {
      final s = LiveDistanceState();
      addFix(s, f(0, 0)); addFix(s, f(0.00003, 30));
      final back = LiveDistanceState.fromJson(s.toJson());
      expect(back.lastSeen!.atMs, 30000);
      expect(back.anchor!.atMs, 0);
    });
  });

  group('Fake GPS (owner 17 Oct): refused at clock-in, ends the shift at once (owner 5 Nov)', () {
    test('refused for every company, whatever the setting', () {
      expect(WfPolicy.mockRefusal({'gpsRules': {'mockLocation': 'flag'}}, mocked: true, clockIn: true), isNotNull);
      expect(WfPolicy.mockRefusal(null, mocked: true, clockIn: true), contains('Fake location detected'));
      expect(WfPolicy.mockRefusal(null, mocked: false, clockIn: true), isNull);
    });
    test('a fake location is "on" while the last fake fix is at most 60 s old', () {
      expect(WfPolicy.fakeLocationOnAt(0, 1000000), isFalse);
      expect(WfPolicy.fakeLocationOnAt(1000000 - 59000, 1000000), isTrue);
      expect(WfPolicy.fakeLocationOnAt(1000000 - 61000, 1000000), isFalse);
    });
    test('the automatic fake-GPS clock-out is sent as mock_location (D-125)', () {
      expect(WfApi.mapReason('System Clockout - Fake GPS'), 'mock_location');
      expect(WfApi.mapReason('mock_location'), 'mock_location');
      expect(WfApi.mapReason('System Clockout - Location Off'), 'location_off');
      expect(WfApi.mapReason('Shift End - Auto Clockout'), 'shift_end');
    });
  });

  group('Play policy: the privacy link is never made up', () {
    test('only an https address is used; the server one wins over the build one', () {
      expect(WfPrivacy.clean('https://example.com/privacy'), 'https://example.com/privacy');
      expect(WfPrivacy.clean('http://example.com/privacy'), isNull);
      expect(WfPrivacy.clean(''), isNull);
      expect(WfPrivacy.clean(null), isNull);
      expect(WfPrivacy.pick('https://a.example/p', 'https://b.example/p'), 'https://a.example/p');
      expect(WfPrivacy.pick(null, 'https://b.example/p'), 'https://b.example/p');
      expect(WfPrivacy.pick(null, ''), isNull);
    });
  });

  group('Blocker 5: the shift service sends when the app is swiped away', () {
    const now = 10000000;
    test('the screen side counts as there while its mark is at most 150 s old', () {
      expect(WfBackgroundSync.uiAlive(now - 30000, now), isTrue);
      expect(WfBackgroundSync.uiAlive(now - 150000, now), isTrue);
      expect(WfBackgroundSync.uiAlive(now - 151000, now), isFalse);
      expect(WfBackgroundSync.uiAlive(null, now), isFalse);
    });
    test('a heartbeat from the service: only with the screen side gone, about once a minute', () {
      expect(WfBackgroundSync.beatDue(uiAliveMs: now - 10000, nowMs: now, lastBeatMs: 0), isFalse);
      expect(WfBackgroundSync.beatDue(uiAliveMs: now - 200000, nowMs: now, lastBeatMs: 0), isTrue);
      expect(WfBackgroundSync.beatDue(uiAliveMs: null, nowMs: now, lastBeatMs: now - 30000), isFalse);
      expect(WfBackgroundSync.beatDue(uiAliveMs: null, nowMs: now, lastBeatMs: now - 60000), isTrue);
      // 17 Oct (Work-Force): a screen mark written by a process that is gone (Android restarted the
      // app when a permission was lowered) is a screen that is gone
      expect(WfBackgroundSync.uiAlive(now - 10000, now, markPid: 111, myPid: 222), isFalse);
      expect(WfBackgroundSync.uiAlive(now - 10000, now, markPid: 222, myPid: 222), isTrue);
      expect(WfBackgroundSync.beatDue(uiAliveMs: now - 10000, nowMs: now, lastBeatMs: 0, markPid: 111, myPid: 222), isTrue);
      // "send now" (location access changed) skips the one-minute spacing, once
      expect(WfBackgroundSync.beatDue(uiAliveMs: null, nowMs: now, lastBeatMs: now - 20000, sendNowMs: now - 5000), isTrue);
      expect(WfBackgroundSync.beatDue(uiAliveMs: null, nowMs: now, lastBeatMs: now - 20000, sendNowMs: now - 30000), isFalse);
      // …but never while the screen side is sending
      expect(WfBackgroundSync.beatDue(uiAliveMs: now - 10000, nowMs: now, lastBeatMs: 0, sendNowMs: now), isFalse);
    });
    test('after the server ended recording the service stays only to send what is saved (≤ 15 min)', () {
      expect(WfBackgroundSync.stopped('signed_out'), isTrue);
      expect(WfBackgroundSync.stopped(''), isFalse);
      expect(WfBackgroundSync.stopped(null), isFalse);
      expect(WfBackgroundSync.serviceMayStop(pending: 0, stoppedAtMs: now, nowMs: now), isTrue);
      expect(WfBackgroundSync.serviceMayStop(pending: 4, stoppedAtMs: now - 60000, nowMs: now), isFalse);
      expect(WfBackgroundSync.serviceMayStop(pending: 4, stoppedAtMs: now - 15 * 60000, nowMs: now), isTrue);
    });
  });

  group('Security quick fixes', () {
    const own = ['https://workforce.metaxperts.net/api/v1/mobile'];
    test('M2: the token goes only to this app\'s own server, https only', () {
      expect(WfAuth.tokenAllowedFor('https://workforce.metaxperts.net/api/v1/mobile/helpdesk/jobs/1/files/2', ownBases: own), isTrue);
      expect(WfAuth.tokenAllowedFor('https://evil.example.com/x.png', ownBases: own), isFalse);
      expect(WfAuth.tokenAllowedFor('http://workforce.metaxperts.net/x.png', ownBases: own), isFalse);
      expect(WfAuth.tokenAllowedFor('https://workforce.metaxperts.net:8443/x.png', ownBases: own), isFalse);
      final h = WfAuth.headersForUrl({'Authorization': 'Bearer t', 'Accept': 'image/*'}, 'https://cdn.example.com/a.jpg', ownBases: own);
      expect(h.containsKey('Authorization'), isFalse);
      expect(h['Accept'], 'image/*');
    });
    test('M4: a downloaded file name can never leave the temporary folder', () {
      expect(WfTasks.safeFileName('../shared_prefs/FlutterSharedPreferences.xml'), 'FlutterSharedPreferences.xml');
      expect(WfTasks.safeFileName('..\\..\\a.txt'), 'a.txt');
      expect(WfTasks.safeFileName('.hidden'), 'hidden');
      expect(WfTasks.safeFileName('..'), 'file');
      expect(WfTasks.safeFileName(null), 'file');
      expect(WfTasks.safeFileName('report\u0000.pdf'), 'report.pdf');
      final long = WfTasks.safeFileName('${'a' * 200}.pdf');
      expect(long.length, 120);
      expect(long.endsWith('.pdf'), isTrue);
    });
  });

  group('Phase 1: new phone events (owner-approved)', () {
    Map f(String kind, Map<String, dynamic> d, {String at = '2026-10-17T06:00:00.000Z', String source = 'os_callback'}) =>
        {'kind': kind, 'at': at, 'bootId': 'b1', 'elapsedMs': 1, 'source': source, ...d};
    test('screen on / off / unlock', () {
      final c = DeviceFactClassifier();
      expect(c.feed(f('screen', {'state': 'off'})).single.type, 'SCREEN_OFF');
      expect(c.feed(f('screen', {'state': 'unlock'})).single.type, 'SCREEN_UNLOCKED');
      expect(c.feed(f('screen', {'state': 'x'})), isEmpty);
    });
    test('blocked internet and Data Saver are reported when they start, and closed later', () {
      final c = DeviceFactClassifier();
      final s1 = c.feed(f('net_blocked', {'blocked': true})).single;
      expect(s1.type, 'APP_NETWORK_BLOCKED');
      expect(s1.data['phase'], 'start');
      final e1 = c.feed(f('net_blocked', {'blocked': false}, at: '2026-10-17T06:10:00.000Z')).single;
      expect(e1.data['durationMs'], 600000);
      expect(c.feed(f('restrict_bg', {'status': 'on', 'initial': true}, source: 'poll')).single.type, 'APP_BACKGROUND_DATA_RESTRICTED');
      expect(c.feed(f('restrict_bg', {'status': 'exempt'}, source: 'poll')).single.confidence, 'estimated');
    });
    test('data used per network is an estimate with its method', () {
      final e = DeviceFactClassifier().feed(f('data_usage',
          {'mobileRx': 100, 'mobileTx': 20, 'wifiRx': 1000, 'wifiTx': 50, 'sinceMs': 1792210000000, 'method': 'uid_counters_sampled'},
          source: 'poll')).single;
      expect(e.type, 'DATA_USAGE');
      expect(e.data['mobileBytes'], 120);
      expect(e.data['wifiBytes'], 1050);
      expect(e.confidence, 'estimated');
    });
    test('swipe-away, dropped facts and standby bucket names', () {
      final c = DeviceFactClassifier();
      expect(c.feed(f('task_removed', {'clockedIn': true})).single.type, 'APP_SWIPED_AWAY');
      expect(c.feed(f('facts_dropped', {'count': 7}, source: 'inferred')).single.data['count'], 7);
      expect(standbyBucketName(45), 'restricted');
      expect(standbyBucketName(99), isNull);
      for (final t in kDeviceEventTypes) {
        expect(RegExp(r'^[A-Z][A-Z0-9_]{1,40}$').hasMatch(t), isTrue, reason: t);   // Work-Force A6
      }
    });
  });

  group('D-127: the server\'s official distance', () {
    test('shown as km · accuracy · estimated; the formula in plain words', () {
      final d = ServerDistance.fromJson({'distanceKm': 42.3, 'measuredKm': 39.2, 'estimatedKm': 3.1, 'driftRemovedKm': 0.8,
          'gpsMinutes': 422, 'dutyMinutes': 480, 'accuracyPct': 88, 'band': 'amber', 'method': 'measured+estimated'})!;
      expect(d.line(), '42.3 km · 88% accurate · 3.1 km estimated');
      expect(d.explain(), contains('GPS working 422 of 480 min'));
      expect(ServerDistance.fromJson({'distanceKm': 0, 'method': 'none'})!.line(), 'No distance: no GPS points');
      expect(ServerDistance.fromJson(null), isNull);
      expect(ServerDistance.fromJson({'distanceKm': 5.04, 'measuredKm': 5.04, 'estimatedKm': 0, 'accuracyPct': 97})!.line(),
          '5.0 km · 97% accurate');
    });
  });

  test('A32 17 Oct: today\'s shift is found by date, not by the kept copy\'s today flag', () {
    final shift = {'week': [
      {'date': '2026-10-16', 'kind': 'workday', 'start': '09:00', 'end': '12:15', 'today': true},
      {'date': '2026-10-17', 'kind': 'workday', 'start': '09:00', 'end': '18:00', 'today': false},
    ]};
    expect(WfToday.todayEntry(shift, '2026-10-17')!['end'], '18:00');
    // 26 Oct (stale-data audit): no date match in a dated week = an old copy → no entry (not the flag)
    expect(WfToday.todayEntry(shift, '2026-10-20'), isNull);
  });

  group('Push (17 Oct contract)', () {
    Map<String, dynamic> d(Map<String, dynamic> x) => {'v': '1', 'id': 'c1', 'at': '2026-10-17T07:00:00Z', 'employeeId': 'E9', ...x};
    test('only a v1 push for this employee is taken; payload is a JSON string', () {
      final m = WfPush.parse(d({'type': 'session_closed', 'payload': '{"sessionId":"s1","at":"2026-10-17T07:00:00Z"}'}), 'E9')!;
      expect(m.type, 'SESSION_CLOSED');
      expect(m.payload['sessionId'], 's1');
      expect(WfPush.parse(d({'type': 'SIGN_OUT'}), 'E1'), isNull);          // another employee
      expect(WfPush.parse(d({'type': 'SIGN_OUT', 'employeeId': ''}), 'E9'), isNull);
      expect(WfPush.parse({...d({'type': 'SIGN_OUT'}), 'v': '2'}, 'E9'), isNull);   // a shape we don't know
      expect(WfPush.parse(d({'type': 'NOTIFY', 'payload': 'not json'}), 'E9')!.payload, isEmpty);
    });
    test('a command id runs once (push and heartbeat share it)', () {
      expect(WfCommandSeen.contains(['a', 'b'], 'b'), isTrue);
      expect(WfCommandSeen.contains(['a'], ''), isFalse);
    });
    test('a NOTIFY tap opens the inbox', () {
      expect(notificationRoute('inbox:123'), 'inbox');
    });
  });
}

