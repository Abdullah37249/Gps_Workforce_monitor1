// Owner (17 Oct): "change everything through push notification" — HR changes reach the phone at
// once; a removed site / shift is removed from the phone too.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/constants.dart';
import 'package:GPS_Workforce_Monitor/Database/util.dart' as util;
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_push.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_overtime_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_auth_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refresh.dart';

Map<String, dynamic> site(String id, String name, {double lat = 31.5, double r = 100}) =>
    {'location_id': id, 'location_name': name, 'lat_in': lat, 'lng_in': 74.3, 'radius': r, 'shape_type': 'circle', 'shape_coords': ''};

void main() {
  test('REFRESH is a command (push + heartbeat, run once by id)', () {
    expect(WfPush.commands, contains('REFRESH'));
  });

  test('topics of a REFRESH: list, single, comma text; none = all', () {
    expect(WfRefresh.topicsOf({'topics': ['Profile', 'leave']}), {'profile', 'leave'});
    expect(WfRefresh.topicsOf({'payload': {'topic': 'sites'}}), {'sites'});
    expect(WfRefresh.topicsOf({'topics': 'shift, payslip'}), {'shift', 'payslip'});
    expect(WfRefresh.topicsOf({}), {WfRefresh.all});
    expect(WfRefresh.topicsOf(null), {WfRefresh.all});
  });

  test('a screen reloads only for its topics (or all)', () {
    expect(WfRefresh.matches({'leave'}, {'leave'}), isTrue);
    expect(WfRefresh.matches({'all'}, {'payslip'}), isTrue);
    expect(WfRefresh.matches({'loans'}, {'leave', 'attendance'}), isFalse);
  });

  test('a NOTIFY refreshes what it is about', () {
    expect(WfRefresh.topicOfNotice('payslip_ready', null), 'payslip');
    expect(WfRefresh.topicOfNotice('attendance_corrected', null), 'attendance');
    expect(WfRefresh.topicOfNotice('shift_changed', null), 'shift');
    expect(WfRefresh.topicOfNotice('allocation_ended', null), 'sites');
    expect(WfRefresh.topicOfNotice('leave_approved', 'leave_request'), 'leave');
    expect(WfRefresh.topicOfNotice('loan_rejected', 'loan'), 'loans');
    expect(WfRefresh.topicOfNotice('expense_approved', 'expense_claim'), 'expenses');
    expect(WfRefresh.topicOfNotice('x', 'hd_ticket'), 'helpdesk');
    expect(WfRefresh.topicOfNotice('x', 'nothing'), isNull);
  });

  test('the picked site is found by id, else by name; a gone id is gone', () {
    final sites = [site('a', 'Afzaal'), site('b', 'MetaXperts')];
    expect(WfRefresh.findPicked('b', 'whatever', sites)?['location_name'], 'MetaXperts');
    expect(WfRefresh.findPicked('', 'afzaal', sites)?['location_id'], 'a');
    expect(WfRefresh.findPicked('zz', 'Afzaal', sites), isNull);
  });

  test('a removed site is removed from the phone (and said once)', () async {
    SharedPreferences.setMockInitialValues({
      WfConfig.kSelectedLocationId: 'gone', 'selected_location_name': 'Old site', 'selected_lat': 1.0, 'selected_radius': 50.0,
    });
    final p = await SharedPreferences.getInstance();
    expect(await WfRefresh.reconcileSite(p, [site('a', 'Afzaal')]), 'removed');
    for (final k in WfRefresh.selectedSiteKeys) {
      expect(p.containsKey(k), isFalse, reason: k);
    }
    expect(p.getString(WfRefresh.kSiteRemovedNotice), 'Old site');
  });

  test('not while clocked in: the shift goes on, removed after the clock-out', () async {
    SharedPreferences.setMockInitialValues({WfConfig.kSelectedLocationId: 'gone', 'selected_location_name': 'Old', 'isClockedIn': true});
    final p = await SharedPreferences.getInstance();
    expect(await WfRefresh.reconcileSite(p, const []), 'kept');
    expect(p.getString(WfConfig.kSelectedLocationId), 'gone');
  });

  test('a changed site: the phone takes the new outline and name', () async {
    SharedPreferences.setMockInitialValues({
      WfConfig.kSelectedLocationId: 'a', 'selected_location_name': 'Afzaal', 'selected_lat': 31.5, 'selected_lng': 74.3, 'selected_radius': 100.0,
      'selected_shape_type': 'circle',
    });
    final p = await SharedPreferences.getInstance();
    expect(await WfRefresh.reconcileSite(p, [site('a', 'Afzaal Awais', lat: 31.6, r: 150)]), 'updated');
    expect(p.getString('selected_location_name'), 'Afzaal Awais');
    expect(p.getDouble('selected_lat'), 31.6);
    expect(p.getDouble('selected_radius'), 150);
    expect(await WfRefresh.reconcileSite(p, [site('a', 'Afzaal Awais', lat: 31.6, r: 150)]), 'kept');
  });

  test('no shift today (start: null in the 8 days) → the old saved times go', () async {
    SharedPreferences.setMockInitialValues({'cached_entry_time': '09:00', 'cached_end_time': '18:00', 'cached_shift_schedule': '{}'});
    final p = await SharedPreferences.getInstance();
    final today = DateTime(2026, 10, 17);
    Map<String, dynamic> cfg(dynamic start) => {'shifts': [
          {'date': '2026-10-16', 'start': '2026-10-16T04:00:00Z'},
          {'date': '2026-10-17', 'start': start, 'clockIn': {'refuse': start == null ? 'NO_SHIFT' : null}},
        ]};
    expect(await WfRefresh.reconcileShift(p, cfg('2026-10-17T04:00:00Z'), today: today), isFalse);
    expect(await WfRefresh.reconcileShift(p, {}, today: today), isFalse);   // not said → kept
    expect(p.getString('cached_entry_time'), '09:00');
    expect(await WfRefresh.reconcileShift(p, cfg(null), today: today), isTrue);
    expect(p.containsKey('cached_entry_time'), isFalse);
    expect(p.containsKey('cached_end_time'), isFalse);
    expect(p.getString('cached_shift_schedule'), '{}');   // the week stays (other days may have shifts)
  });

  test('new refusal codes read in plain words', () {
    expect(WfOvertimeRules.refusedText('LOCATION_REQUIRED'), contains('location could not be found'));
    expect(WfOvertimeRules.refusedText('WEAK_GPS'), contains('GPS signal was too weak'));
    expect(WfOvertimeRules.refusedText('LOCATION_INACTIVE'), contains('no longer active'));
    expect(WfOvertimeRules.refusedText('NO_SHIFT'), WfOvertimeRules.noShiftText);
  });

  test('a password reset / unused phone ends the session', () {
    expect(WfAuthState.sessionEnded, containsAll(['PASSWORD_RESET', 'TOKEN_EXPIRED']));
  });

  test('name / designation from /config reach Home without a new sign-in', () async {
    SharedPreferences.setMockInitialValues({prefUserName: 'Afaq', prefUserDesignation: 'Flutter'});
    final p = await SharedPreferences.getInstance();
    final before = WfRefresh.profile.value;
    expect(await WfRefresh.applyProfile(p, {'name': 'Afaq Shahzad', 'designation': 'Senior Flutter'}), isTrue);
    expect(p.getString(prefUserName), 'Afaq Shahzad');
    expect(util.emp_job, 'Senior Flutter');
    expect(WfRefresh.profile.value, before + 1);
    expect(await WfRefresh.applyProfile(p, {'name': 'Afaq Shahzad', 'designation': 'Senior Flutter'}), isFalse);
    expect(await WfRefresh.applyProfile(p, {'name': ''}), isFalse);   // an empty name never blanks it
    expect(p.getString(prefUserName), 'Afaq Shahzad');
  });
}
