// 26 Oct (stale-data audit): the pure helpers added for CRM / Help Desk / Timekeeper / Fleet.
import 'package:flutter_test/flutter_test.dart';

import 'package:GPS_Workforce_Monitor/Services/wf_fleet.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refresh.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_timekeeper.dart';

void main() {
  group('fleet notices reach the Fleet hub', () {
    test('a fleet notice is the fleet topic (not features)', () {
      expect(WfRefresh.topicOfNotice('fleet_vehicle_assigned', null), 'fleet');
      expect(WfRefresh.topicOfNotice(null, 'work_order'), 'fleet');
    });
    test('fleet re-reads /config and is still told to the screens', () {
      expect(WfRefresh.needsConfig({'fleet'}), isTrue);
      expect(WfRefresh.needsConfig({'crm'}), isFalse);
      expect(WfRefresh.needsConfig({'all'}), isTrue);
      expect(WfRefresh.configTopics.contains('fleet'), isFalse);
      expect(WfRefresh.matches({'fleet'}, {'fleet', 'features'}), isTrue);
      expect(WfRefresh.matches({'features'}, {'fleet', 'features'}), isTrue);
    });
    test('timekeeper role is re-checked on timekeeper / features / config / all', () {
      for (final t in ['timekeeper', 'features', 'config', 'all']) {
        expect(WfRefresh.rechecksTimekeeper({t}), isTrue, reason: t);
      }
      expect(WfRefresh.rechecksTimekeeper({'crm'}), isFalse);
    });
  });

  group('termination reasons from home', () {
    test('no list → the built-in reasons', () {
      expect(WfTimekeeper.termReasonsOf(null), WfTimekeeper.termReasons);
      expect(WfTimekeeper.termReasonsOf({'lists': {}}), WfTimekeeper.termReasons);
      expect(WfTimekeeper.termReasonsOf({'lists': {'terminationReasons': []}}), WfTimekeeper.termReasons);
    });
    test('maps and labels; Other always offered', () {
      final l = WfTimekeeper.termReasonsOf({'lists': {'terminationReasons': [
        {'code': 'THEFT', 'label': 'Theft'},
        {'reasonCode': 'HEALTH', 'name': 'Health'},
        'Contract Ended',
        {'code': 'MISCONDUCT'},
        {'code': '', 'label': ''},
      ]}});
      expect(l, [('Theft', 'THEFT'), ('Health', 'HEALTH'), ('Contract Ended', 'CONTRACT_ENDED'), ('Misconduct', 'MISCONDUCT'), ('Other', 'OTHER')]);
      expect(WfTimekeeper.reasonCode('Theft', l), 'THEFT');
      expect(WfTimekeeper.reasonCode('Unknown', l), 'OTHER');
      expect(WfTimekeeper.reasonLabel('THEFT', l), 'Theft');
      expect(WfTimekeeper.reasonLabel('ABSCONDING', l), 'Absconding');   // an older request keeps its label
    });
    test('the server list with its own Other is not doubled', () {
      final l = WfTimekeeper.termReasonsOf({'lists': {'termReasons': [{'code': 'OTHER', 'label': 'Something else'}]}});
      expect(l, [('Something else', 'OTHER')]);
    });
    test('defaults unchanged', () {
      expect(WfTimekeeper.reasonCode('Poor Performance'), 'POOR_PERFORMANCE');
      expect(WfTimekeeper.reasonLabel('HEALTH'), 'Health Issues');
    });
  });

  group('default ranges move on with the day', () {
    test('report range: same day kept, next day rolled, picked kept', () {
      final d1 = DateTime(2026, 10, 31, 23, 50), d2 = DateTime(2026, 11, 1, 0, 5);
      expect(WfTimekeeper.reportRangeRoll(d1, DateTime(2026, 10, 31, 23, 59), picked: false), isNull);
      expect(WfTimekeeper.reportRangeRoll(d1, d2, picked: false), (DateTime(2026, 11, 1), DateTime(2026, 11, 1)));
      expect(WfTimekeeper.reportRangeRoll(d1, d2, picked: true), isNull);
    });
    test('fleet trips: today follows the date unless picked', () {
      final y = DateTime(2026, 10, 25, 22), now = DateTime(2026, 10, 26, 8);
      expect(WfFleet.rollToday(y, now, picked: false), now);
      expect(WfFleet.rollToday(y, now, picked: true), y);
      expect(WfFleet.rollToday(DateTime(2026, 10, 26, 1), now, picked: false), DateTime(2026, 10, 26, 1));
    });
  });

  test('resetMemory forgets failed photos', () {
    WfTimekeeper.failedPhotos.add('https://x/a');
    WfTimekeeper.resetMemory();
    expect(WfTimekeeper.failedPhotos, isEmpty);
  });
}
