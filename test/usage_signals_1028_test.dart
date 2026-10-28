// Phase D (28 Oct): success signals — Work-Force usage contract v1.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_error_reporter.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_usage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 10, 28, 10, 20);
  String k(String f, {int build = 82, DateTime? hour, String outcome = 'ok', String? mode}) => WfUsage.keyOf(
      version: '8.7.0', build: build, hour: hour ?? DateTime.utc(2026, 10, 28, 9), feature: f, outcome: outcome, mode: mode);

  test('every contract key fits the pattern; 35 keys, 8 with a mode', () {
    expect(WfUsage.features.length, 35);
    expect(WfUsage.features.every(WfUsage.validKey), isTrue);
    expect(WfUsage.modeFeatures.difference(WfUsage.features), isEmpty);
    expect(WfUsage.modeFeatures.length, 8);
    expect(WfUsage.validKey('Clock-In'), isFalse);
  });

  test('mode only on the contract\'s features, only when known', () {
    expect(WfUsage.modeFor('clock_in', true), 'offline');
    expect(WfUsage.modeFor('tk_mark', false), 'online');
    expect(WfUsage.modeFor('heartbeat', true), isNull);
    expect(WfUsage.modeFor('clock_in', null), isNull);
  });

  test('pack: finished hours sent as one-hour windows; the current hour stays; >14 days dropped', () {
    final counts = {
      k('clock_in', mode: 'offline'): 3,
      k('home_tap'): 120,
      k('heartbeat', hour: DateTime.utc(2026, 10, 28, 10)): 5,   // current hour
      k('heartbeat', hour: DateTime.utc(2026, 10, 10, 9)): 7,    // 18 days old
    };
    final p = WfUsage.pack(counts, now);
    expect(p.open, {k('heartbeat', hour: DateTime.utc(2026, 10, 28, 10)): 5});
    expect(p.batches, hasLength(1));
    final b = p.batches.single;
    expect(b['appVersion'], '8.7.0');
    expect(b['build'], 82);
    final items = (b['items'] as List).cast<Map>();
    final ci = items.firstWhere((i) => i['feature'] == 'clock_in');
    expect(ci, {'feature': 'clock_in', 'outcome': 'ok', 'count': 3, 'from': '2026-10-28T09:00:00.000Z', 'to': '2026-10-28T10:00:00.000Z', 'mode': 'offline'});
    expect(items.firstWhere((i) => i['feature'] == 'home_tap').containsKey('mode'), isFalse);
  });

  test('pack: one batch per build, at most 200 items each', () {
    final counts = <String, int>{
      for (var h = 0; h < 250; h++) k('home_tap', hour: DateTime.utc(2026, 10, 18).add(Duration(hours: h))): 1,
      k('clock_in', build: 81): 2,
    };
    final p = WfUsage.pack(counts, now);
    final b82 = p.batches.where((b) => b['build'] == 82).toList();
    expect(b82.map((b) => (b['items'] as List).length), [200, 50]);
    expect(p.batches.where((b) => b['build'] == 81), hasLength(1));
  });

  test('send outcomes: 2xx sent; 400 / 404 dropped; consent hold, 429, 5xx, offline kept', () {
    expect(WfUsage.outcomeOf(200), 'sent');
    expect(WfUsage.outcomeOf(400), 'drop');
    expect(WfUsage.outcomeOf(404), 'drop');
    for (final s in [0, 401, 408, 429, 500, 502]) {
      expect(WfUsage.outcomeOf(s), 'keep', reason: '$s');
    }
    expect(WfUsage.outcomeOf(409, code: 'CONSENT_REQUIRED'), 'keep');
    expect(WfUsage.outcomeOf(409, code: 'SOMETHING_ELSE'), 'drop');
  });

  test('error reports name the feature (only to a server that knows the field)', () {
    expect(WfUsage.featureOf(apiPath: '/attendance/clock-in'), 'clock_in');
    expect(WfUsage.featureOf(apiPath: '/locations'), 'location_upload');
    expect(WfUsage.featureOf(screen: '/home'), 'home_tap');
    expect(WfUsage.featureOf(message: "DatabaseException(database is locked) sql 'SELECT * FROM battery_events'"), 'db_sync_battery');
    expect(WfUsage.featureOf(screen: '/permissions'), 'permission_request');
    expect(WfUsage.featureOf(screen: '/somewhere'), isNull);
    final withF = WfErrorReporter.buildItem('x', screen: '/home', withFeature: true);
    expect(withF['feature'], 'home_tap');
    final older = WfErrorReporter.buildItem('x', screen: '/home', withFeature: false);
    expect(older.containsKey('feature'), isFalse);
  });

  test('switched off (older server / false): nothing is counted', () async {
    SharedPreferences.setMockInitialValues({});
    WfUsage.debugEnabled = false;
    WfUsage.note('clock_in');
    await WfUsage.save();
    final p = await SharedPreferences.getInstance();
    expect(p.getString(WfUsage.kCounts), isNull);
  });

  test('switched on: counts add up and survive a save', () async {
    SharedPreferences.setMockInitialValues({});
    WfUsage.debugEnabled = true;
    WfUsage.clock = () => now;
    WfUsage.note('clock_in', offline: false);
    WfUsage.note('clock_in', offline: false);
    WfUsage.note('not a key');
    await WfUsage.save();
    final p = await SharedPreferences.getInstance();
    final m = jsonDecode(p.getString(WfUsage.kCounts)!) as Map;
    expect(m.values.single, 2);
    expect(m.keys.single, endsWith('|clock_in|ok|online'));
    WfUsage.debugEnabled = null;
  });

  test('queued records map to their usage keys (deliveries are visits of kind stock_delivery)', () {
    expect(WfFieldOps.usageKey('visit', '/field-ops/visits', {}), 'field_visit_submit');
    expect(WfFieldOps.usageKey('visit', '/field-ops/visits', {'kind': 'stock_delivery'}), 'stock_delivery');
    expect(WfFieldOps.usageKey('shop', '/field-ops/shops', {}), 'shop_add');
    expect(WfFieldOps.usageKey('fo_order', '/field-ops/orders', {}), 'order_book');
    expect(WfFieldOps.usageKey('tk_marks', '/timekeeper/marks', {}), 'tk_mark');
    expect(WfFieldOps.usageKey('hd_job', '/helpdesk/jobs/1/checkin', {}), 'hd_job_checkin');
    expect(WfFieldOps.usageKey('hd_job', '/helpdesk/jobs/1/parts/2/remove', {}), isNull);
    for (final k in ['field_visit_submit', 'stock_delivery', 'shop_add', 'order_book', 'stock_receive', 'tk_mark', 'crm_visit', 'hd_job_checkin']) {
      expect(WfUsage.features, contains(k));
    }
  });
}
