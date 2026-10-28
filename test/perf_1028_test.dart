// Build 83 (28 Oct): app performance — MOBILE_API §36, Work-Force perf contract v1.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_perf.dart';
import 'package:GPS_Workforce_Monitor/ui/app_busy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const rules = PerfRules(enabled: true, slowScreenMs: 3000, frozenMs: 5000, slowCallMs: 5000, maxEventsPerHour: 20);

  setUp(() {
    WfPerf.debugRules = rules;
    WfPerf.clock = () => DateTime.utc(2026, 10, 28, 10, 20);
    WfPerf.resetForTest();
  });
  tearDown(() {
    WfPerf.debugRules = null;
    WfPerf.clock = DateTime.now;
  });

  // the keys sent to Work-Force on 28 Oct (v1), plus the two Timekeeper screens added in build 83
  const agreed = {
    'app_start', 'sign_in_start', 'company_code', 'sign_in', 'device_not_authorized', 'permissions', 'consent', 'setup',
    'change_password', 'settings', 'diagnostics', 'device_health', 'sync_details', 'company_help',
    'home', 'clock_in', 'clock_out', 'selfie', 'break_sheet', 'early_out_sheet', 'attendance_report', 'my_month',
    'my_timeline', 'my_day', 'location_session', 'site_map', 'route_map', 'navigation', 'schedule', 'schedule_hub', 'actions',
    'notifications', 'news', 'announcement', 'profile', 'payslips', 'leave_form', 'leave_list', 'expense_form',
    'expense_list', 'loan_form', 'loan_list', 'complaint', 'suggestion', 'surveys', 'team', 'visit_result', 'my_reviews',
    'tasks_list', 'task_detail', 'task_form', 'task_search', 'task_performance', 'task_notifications', 'timesheet', 'chats', 'chat',
    'fieldops_hub', 'shops_list', 'shop_picker', 'shops_map', 'shop_detail', 'shop_add', 'visit_form', 'my_visits', 'plan',
    'orders', 'order_form', 'stock', 'stock_receive', 'fieldops_summary',
    'crm_hub', 'crm_leads', 'crm_lead', 'crm_lead_form', 'crm_pipeline', 'crm_deal', 'crm_contacts', 'crm_activities',
    'crm_products', 'crm_quotation', 'crm_visit', 'crm_target', 'crm_commissions',
    'hd_hub', 'hd_tickets', 'hd_ticket', 'hd_new_ticket', 'hd_jobs', 'hd_job', 'hd_customers',
    'tk_hub', 'tk_attendance', 'tk_crew', 'tk_person', 'tk_wager', 'tk_leave_report', 'tk_pay', 'tk_report', 'tk_profile',
    'tk_requests', 'tk_terminate',
    'fleet_hub', 'fleet_fuel', 'fleet_fuel_history', 'fleet_trips', 'fleet_defect', 'fleet_vehicle_form',
  };

  test('every mapped screen key is on the agreed list and fits the pattern; every class exists', () {
    expect(WfPerf.screenKeys.values.toSet().difference(agreed), isEmpty);
    expect(agreed.every(WfPerf.validKey), isTrue);
    final src = Directory('lib').listSync(recursive: true).whereType<File>()
        .where((f) => f.path.endsWith('.dart')).map((f) => f.readAsStringSync()).join('\n');
    final missing = WfPerf.screenKeys.keys.where((c) => !RegExp('class $c extends').hasMatch(src)).toList();
    expect(missing, isEmpty);
  });

  test('/config.perf: thresholds only from the server; no block or enabled false = off', () {
    expect(PerfRules.of(null).enabled, isFalse);
    expect(PerfRules.of({'perf': {'enabled': false, 'slowScreenMs': 3000}}).enabled, isFalse);
    final r = PerfRules.of({'perf': {'enabled': true, 'slowScreenMs': 2500, 'frozenMs': '4000', 'maxEventsPerHour': 7}});
    expect([r.enabled, r.slowScreenMs, r.frozenMs, r.slowCallMs, r.maxEventsPerHour], [true, 2500, 4000, null, 7]);
  });

  test('screen opens: summary per screen-hour; slow ones also an event; app_start slow = cold_start', () {
    WfPerf.screenOpened('home', 400);
    WfPerf.screenOpened('home', 3200);
    WfPerf.screenOpened('app_start', 3500);
    WfPerf.screenOpened('Bad Key', 9000);
    final sums = WfPerf.sumsForTest();
    final home = sums.entries.firstWhere((e) => e.key.endsWith('|home')).value as Map;
    expect([home['o'], home['s'], home['m']], [2, 1, 3200]);
    expect(WfPerf.eventsForTest.map((e) => '${e['kind']}:${e['screen']}:${e['durationMs']}'),
        ['slow_screen:home:3200', 'cold_start:app_start:3500']);
  });

  test('switched off: nothing is measured', () {
    WfPerf.debugRules = const PerfRules();
    WfPerf.screenOpened('home', 9000);
    WfPerf.froze(9000, screen: 'home');
    WfPerf.call('/tasks/12', 9000, status: 200);
    expect(WfPerf.sumsForTest(), isEmpty);
    expect(WfPerf.eventsForTest, isEmpty);
  });

  test('frozen counts on the screen and as an event; slow_call path without ids or query', () {
    WfPerf.froze(4000, screen: 'home');   // below frozenMs
    WfPerf.froze(6000, screen: 'visit_form');
    WfPerf.call('/tasks/123/comments?x=1', 4999, status: 200);
    WfPerf.call('/tasks/123/comments?x=1', 7000, status: 200);
    WfPerf.call('/perf', 9000, status: 200);   // never our own send
    final ev = WfPerf.eventsForTest;
    expect(ev.map((e) => e['kind']), ['frozen', 'slow_call']);
    expect(ev[1]['apiPath'], '/tasks/:id/comments');
    expect(ev[1]['httpStatus'], 200);
    final vf = WfPerf.sumsForTest().entries.firstWhere((e) => e.key.endsWith('|visit_form')).value as Map;
    expect([vf['o'], vf['f']], [0, 1]);
  });

  test('freeze from the tick gap; a long gap is the phone suspending the app', () {
    expect(WfPerf.frozenFor(260, tickMs: 250), 10);
    expect(WfPerf.frozenFor(250, tickMs: 250), isNull);
    expect(WfPerf.frozenFor(6250, tickMs: 250), 6000);
    expect(WfPerf.frozenFor(90000, tickMs: 250), isNull);
  });

  test('cold start from the process start only when the process was started for the screen', () {
    expect(WfPerf.coldStartMs(mainMs: 1500, processMs: 2300), 2300);
    expect(WfPerf.coldStartMs(mainMs: 1500, processMs: 600000), 1500);   // started earlier by the tracking service
    expect(WfPerf.coldStartMs(mainMs: 1500), 1500);
    expect(WfPerf.coldStartMs(mainMs: 1500, processMs: 900), 1500);
  });

  test('percentiles, nearest rank', () {
    final s = [for (var i = 1; i <= 100; i++) i * 10];
    expect(WfPerf.percentile(s, 0.5), 500);
    expect(WfPerf.percentile(s, 0.95), 950);
    expect(WfPerf.percentile([700], 0.95), 700);
    expect(WfPerf.percentile([], 0.5), 0);
  });

  test('events: at most maxEventsPerHour each hour, the oldest dropped first', () {
    final ev = [
      for (var m = 0; m < 5; m++) {'at': DateTime.utc(2026, 10, 28, 9, m).toIso8601String(), 'n': m},
      {'at': DateTime.utc(2026, 10, 28, 10, 1).toIso8601String(), 'n': 9},
    ];
    expect(WfPerf.capEvents(ev, 3).map((e) => e['n']), [2, 3, 4, 9]);
    expect(WfPerf.capEvents(ev, 0), isEmpty);
  });

  test('pack: finished hours only, whole clock hours, ≤ 100 each, one build a batch, 14 days', () {
    final now = DateTime.utc(2026, 10, 28, 10, 20);
    String k(String screen, DateTime h, {int build = 83}) =>
        WfPerf.sumKey(version: '8.7.0', build: build, hour: h, screen: screen);
    PerfSum sum(List<int> ms) {
      final s = PerfSum();
      for (final m in ms) {
        s.add(m, slow: m >= 3000);
      }
      return s;
    }
    final sums = {
      k('home', DateTime.utc(2026, 10, 28, 9)): sum([400, 600, 3400]),
      k('home', DateTime.utc(2026, 10, 28, 10)): sum([500]),   // this hour: stays
      k('home', DateTime.utc(2026, 10, 10, 9)): sum([500]),   // older than 14 days
      k('shops_list', DateTime.utc(2026, 10, 28, 8), build: 82): sum([900]),
      for (var i = 0; i < 150; i++) k('s$i', DateTime.utc(2026, 10, 28, 9)): sum([100]),
    };
    final events = [
      {'clientRef': 'e1', 'kind': 'slow_call', 'at': '2026-10-28T09:05:00.000Z', 'durationMs': 6000,
        'apiPath': '/tasks', 'httpStatus': 200, 'network': 'wifi', 'v': '8.7.0', 'b': 83},
    ];
    final p = WfPerf.pack(sums, events, now);
    expect(p.open.keys, [k('home', DateTime.utc(2026, 10, 28, 10))]);
    final b83 = p.batches.where((b) => b['build'] == 83).toList();
    expect(b83.length, 2);
    expect((b83[0]['summaries'] as List).length, 100);
    expect((b83[1]['summaries'] as List).length, 51);
    expect((b83[0]['events'] as List).single, {'clientRef': 'e1', 'kind': 'slow_call', 'at': '2026-10-28T09:05:00.000Z',
        'durationMs': 6000, 'apiPath': '/tasks', 'httpStatus': 200, 'network': 'wifi'});
    final home = (b83[0]['summaries'] as List).firstWhere((s) => s['screen'] == 'home');
    expect(home, {'screen': 'home', 'from': '2026-10-28T09:00:00.000Z', 'to': '2026-10-28T10:00:00.000Z',
        'opens': 3, 'p50Ms': 600, 'p95Ms': 3400, 'maxMs': 3400, 'slow': 1, 'frozen': 0});
    expect(p.batches.where((b) => b['build'] == 82).single['appVersion'], '8.7.0');
  });

  test('send outcome: 2xx sent; consent hold / 429 / 5xx / offline kept; 400 dropped', () {
    expect(WfPerf.outcomeOf(200), 'sent');
    expect(WfPerf.outcomeOf(409, code: 'CONSENT_REQUIRED'), 'keep');
    expect(WfPerf.outcomeOf(429), 'keep');
    expect(WfPerf.outcomeOf(503), 'keep');
    expect(WfPerf.outcomeOf(0), 'keep');
    expect(WfPerf.outcomeOf(400), 'drop');
  });

  testWidgets('screen scan: the top listed class names the route; only visible indeterminate spinners count as loading',
      (tester) async {
    expect(WfPerfScan.isSpinner(const CircularProgressIndicator()), isTrue);
    expect(WfPerfScan.isSpinner(const LinearProgressIndicator(value: 0.4)), isFalse);
    expect(WfPerfScan.isSpinner(const AppBusyMarker(child: SizedBox())), isTrue);
    await tester.pumpWidget(const MaterialApp(home: Column(children: [
      Offstage(child: CircularProgressIndicator()),
      LinearProgressIndicator(value: 0.5),
    ])));
    final scan = WfPerfScan.of(tester.element(find.byType(MaterialApp)));
    expect([scan.key, scan.loading], [null, false]);
    await tester.pumpWidget(const MaterialApp(home: Column(children: [CircularProgressIndicator()])));
    expect(WfPerfScan.of(tester.element(find.byType(MaterialApp))).loading, isTrue);
    expect(WfPerf.keyOf(['PermissionsFlow', 'LocationScreen']), 'permissions');
    expect(WfPerf.keyOf(['Scaffold', 'FoVisitFormScreen']), 'visit_form');
    expect(WfPerf.keyOf(['Scaffold']), isNull);
  });
}
