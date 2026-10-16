// v10.10 (run 1 S7): one answer rule for the clock-in check, power-off and battery queues.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Database/db_helper.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';

void main() {
  group('WfApi.outcomeOf', () {
    test('any 2xx is sent', () {
      for (final s in [200, 201, 202, 204, 299]) {
        expect(WfApi.outcomeOf(s), 'sent');
      }
    });
    test('hold / later answers keep it', () {
      for (final s in [0, 401, 408, 423, 426, 429, 500, 503]) {
        expect(WfApi.outcomeOf(s), 'keep', reason: '$s');
      }
      // contract (16 Oct, final): a 403 refuses that record only
      expect(WfApi.outcomeOf(403, '{"code":"MODULE_DISABLED"}'), 'refused');
      expect(WfApi.outcomeOf(403, '{"code":"FEATURE_NOT_ENTITLED"}'), 'refused');
      expect(WfApi.outcomeOf(409, '{"code":"CONSENT_REQUIRED"}'), 'keep');
    });
    test('any other answer is refused (listed and dropped)', () {
      for (final s in [300, 400, 403, 404, 409, 410, 413, 422]) {
        expect(WfApi.outcomeOf(s, '{"code":"VALIDATION"}'), 'refused', reason: '$s');
      }
      expect(WfApi.outcomeOf(400), 'refused');
    });
  });

  test('legacy stores are listed and the clear flag skips a second pass', () async {
    expect(DBHelper.legacyPrefQueues, ['gps_customers_v1', 'gps_visits_v1', 'gps_followups_v1']);
    SharedPreferences.setMockInitialValues({DBHelper.legacyClearedFlag: true, 'gps_visits_v1': '[]'});
    await DBHelper.clearLegacyQueuesOnce();
    final p = await SharedPreferences.getInstance();
    expect(p.getString('gps_visits_v1'), '[]'); // already cleared once: untouched
  });
}
