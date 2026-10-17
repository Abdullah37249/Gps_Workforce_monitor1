import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Screens/HelpDesk/hd_jobs_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/Timekeeper/tk_wager_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_policy.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

void main() {
  group('policy values from /config with today\'s fallbacks', () {
    test('missing → fallback', () {
      expect(WfPolicy.intAt(null, ['sync', 'intervalSec'], 120), 120);
      expect(WfPolicy.intAt({'sync': {}}, ['sync', 'intervalSec'], 120), 120);
    });
    test('present → used, clamped', () {
      expect(WfPolicy.intAt({'sync': {'intervalSec': 300}}, ['sync', 'intervalSec'], 120, min: 30), 300);
      expect(WfPolicy.intAt({'sync': {'intervalSec': 5}}, ['sync', 'intervalSec'], 120, min: 30), 30);
      expect(WfPolicy.intAt({'sync': {'intervalSec': '90'}}, ['sync', 'intervalSec'], 120, min: 30), 90);
      expect(WfPolicy.intAt({'sync': {'intervalSec': -1}}, ['sync', 'intervalSec'], 120), 120);
    });
    test('mockLocation: refuse refuses a mocked fix only', () {
      final refuse = {'gpsRules': {'mockLocation': 'refuse'}};
      expect(WfPolicy.mockLocationOf(refuse), 'refuse');
      expect(WfPolicy.mockLocationOf({'gpsRules': {'mockLocation': 'flag'}}), 'flag');
      expect(WfPolicy.mockLocationOf(null), 'flag');
      expect(WfPolicy.mockRefusal(refuse, mocked: true, clockIn: true), isNotNull);
      expect(WfPolicy.mockRefusal(refuse, mocked: false, clockIn: true), isNull);
      // Phase 0 (17 Oct, owner's ruling): refused for every company, whatever the setting says
      expect(WfPolicy.mockRefusal({'gpsRules': {'mockLocation': 'flag'}}, mocked: true, clockIn: true), isNotNull);
    });
  });

  group('field jobs default range', () {
    final today = DateTime(2026, 10, 9);
    test('Open shows overdue jobs up to today', () {
      final r = hdJobsRange('open', null, today);
      expect(r.end, today);
      expect(r.start.isBefore(DateTime(2026, 10, 8)), isTrue);
    });
    test('Done defaults to today; a picked range wins', () {
      expect(hdJobsRange('done', null, today), DateTimeRange(start: today, end: today));
      final picked = DateTimeRange(start: DateTime(2026, 10, 1), end: DateTime(2026, 10, 3));
      expect(hdJobsRange('open', picked, today), picked);
    });
  });

  group('wager form draft', () {
    test('empty form is not "filled"; defaults do not count', () {
      expect(tkWagerFilled(tkWagerDraft(payBasis: 'daily', joining: DateTime(2026, 10, 9))), isFalse);
    });
    test('any typed field counts', () {
      expect(tkWagerFilled(tkWagerDraft(name: 'Ali')), isTrue);
      expect(tkWagerFilled(tkWagerDraft(gender: 'male')), isTrue);
      expect(tkWagerFilled(tkWagerDraft(name: '   ')), isFalse);
    });
  });

  test('photo path under /api/v1 keeps the /api/v1 part', () {
    const base = 'https://h.example/api/v1/mobile';
    expect(WfTimekeeper.absoluteUrl('/mobile/timekeeper/wagers/requests/3/photo', base),
        'https://h.example/api/v1/mobile/timekeeper/wagers/requests/3/photo');
    expect(WfTimekeeper.absoluteUrl('/api/v1/mobile/x', base), 'https://h.example/api/v1/mobile/x');
  });
}
