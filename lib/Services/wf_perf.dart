// ═════════════════════════════════════════════════════════════════════════════
// WfPerf — app performance (build 83, MOBILE_API §36, Work-Force perf contract v1, 28 Oct; owner-approved)
//
// How long screens take to show their content, freezes, slow server calls and the cold start, so
// the owner sees the worst screens per build (Super Admin → App & UI health).
//   - On only while /config says "perf": {"enabled": true, ...}. Thresholds come only from there;
//     enabled false (or no block) = nothing measured, everything kept is cleared.
//   - Screen open time: from the push of the screen until the first frame on which the screen has
//     no loading spinner left (its first data shown, saved copy or server). Only screens of the
//     §36 key list; one left before its content shows, or still loading after 30 s, is not counted.
//   - frozen: no UI work for ≥ frozenMs while the app is in front (same on Android and iOS),
//     recorded when the app answers again. A real ANR kill is never seen here (Play Console).
//   - slow_call: one call slower than slowCallMs while the app is in front, as the phone saw it.
//   - app_start: cold starts only, from the process start to the first screen with content.
//   - Sent as POST /perf: finished clock hours as per-screen summaries, events above the thresholds
//     (≤ maxEventsPerHour each hour, oldest dropped first). ≤ 100 of each a batch, 14 days, one
//     batch a minute, a batch keeps its clientRef across retries.
//   - No names, texts, coordinates, shop / customer data or query strings: screen keys, times,
//     the call path with ids as ":id", the HTTP status and the connection type only.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../ui/app_busy.dart';
import 'wf_action.dart';
import 'wf_api.dart';
import 'wf_errors.dart';
import 'wf_net_monitor.dart';
import 'wf_usage.dart';

/// The /config.perf block. A threshold the server leaves out turns that kind of event off.
class PerfRules {
  final bool enabled;
  final int? slowScreenMs;
  final int? frozenMs;
  final int? slowCallMs;
  final int maxEventsPerHour;
  /// Build 96 (LABLI1): the server takes `failed_call` events and the network detail of a call
  /// (failStage, ipFamily, carrier, ipv6) — /config perf.callDetail: true. Off until it says so.
  final bool callDetail;
  const PerfRules({this.enabled = false, this.slowScreenMs, this.frozenMs, this.slowCallMs, this.maxEventsPerHour = 0,
      this.callDetail = false});

  factory PerfRules.of(Map<String, dynamic>? cfg) {
    final p = cfg?['perf'];
    if (p is! Map) return const PerfRules();
    int? n(dynamic v) {
      final x = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
      return x == null || x <= 0 ? null : x;
    }
    return PerfRules(
      enabled: p['enabled'] == true,
      slowScreenMs: n(p['slowScreenMs']),
      frozenMs: n(p['frozenMs']),
      slowCallMs: n(p['slowCallMs']),
      maxEventsPerHour: n(p['maxEventsPerHour']) ?? 0,
      callDetail: p['callDetail'] == true,
    );
  }
}

class WfPerf {
  WfPerf._();

  /// Screen class → §36 screen key (v1, sent to Work-Force 28 Oct; stable, only additions).
  /// The first listed class found from the top of a route names it, so a flow's outer screen
  /// (PermissionsFlow) wins over the pages inside it.
  static const Map<String, String> screenKeys = {
    // Start and account
    'SignInStart': 'sign_in_start', 'CodeScreen': 'company_code', 'LoginScreen': 'sign_in',
    'DeviceNotAuthorizedScreen': 'device_not_authorized', 'PermissionsFlow': 'permissions',
    'SetupScreen': 'setup', 'ChangePasswordScreen': 'change_password',
    'SettingsScreen': 'settings', 'DiagnosticsScreen': 'diagnostics', 'DeviceHealthScreen': 'device_health',
    'SyncDetailsScreen': 'sync_details', 'CompanyScreen': 'company_help',
    // Home and attendance
    'HomeScreen': 'home', 'FaceCaptureScreen': 'selfie', 'BreaksScreen': 'break_sheet',
    'EarlyOutSheet': 'early_out_sheet', 'AttendanceReportScreen': 'attendance_report',
    'MyMonthScreen': 'my_month', 'MyTimelineScreen': 'my_timeline', 'LocationSelectionScreen': 'location_session',
    'SiteMapScreen': 'site_map', 'RouteMapScreen': 'route_map', 'NavigationScreen': 'navigation',
    'ScheduleScreen': 'schedule', 'ScheduleHubScreen': 'schedule_hub', 'ActionsScreen': 'actions',
    // Self-service
    'NotificationsInboxScreen': 'notifications', 'AnnouncementScreen': 'announcement',
    'EmployeeProfileScreen': 'profile', 'SalarySlipScreen': 'payslips', 'SalarySlipDetailScreen': 'payslips',
    'LeaveScreen': 'leave_form', 'LeaveHistoryScreen': 'leave_list', 'LeaveDetailScreen': 'leave_list',
    'ExpenseClaimScreen': 'expense_form', 'ExpenseHistoryScreen': 'expense_list', 'ExpenseDetailScreen': 'expense_list',
    'LoanAdvanceScreen': 'loan_form', 'LoanHistoryScreen': 'loan_list', 'LoanDetailScreen': 'loan_list',
    'ComplaintScreen': 'complaint', 'NewComplaintScreen': 'complaint', 'ComplaintDetailScreen': 'complaint',
    'SuggestionScreen': 'suggestion', 'SurveysScreen': 'surveys', 'SurveyAnswerScreen': 'surveys',
    'TeamScreen': 'team', 'MyReviewsScreen': 'my_reviews', 'ReviewDetailScreen': 'my_reviews',
    // Tasks and chats
    'TaskScreen': 'tasks_list', 'TaskDetailScreen': 'task_detail', 'TaskFormScreen': 'task_form',
    'TaskSearchScreen': 'task_search', 'TaskPerformanceScreen': 'task_performance',
    'TaskNotificationSettingsScreen': 'task_notifications', 'TimesheetScreen': 'timesheet',
    'ChatsScreen': 'chats', 'ChatThreadScreen': 'chat',
    // Field Operations
    'FieldOpsHubScreen': 'fieldops_hub', 'FoMyShopsScreen': 'shops_list', 'FoShopPickerScreen': 'shop_picker',
    'FoShopsMapScreen': 'shops_map', 'FoShopDetailScreen': 'shop_detail', 'FoAddShopScreen': 'shop_add',
    'FoVisitFormScreen': 'visit_form', 'FoMyVisitsScreen': 'my_visits', 'FoVisitDetailScreen': 'my_visits',
    'FoPlanScreen': 'plan', 'FoPlanMapScreen': 'plan', 'FoMyOrdersScreen': 'orders', 'FoOrderScreen': 'orders',
    'FoOrderFormScreen': 'order_form', 'FoStockScreen': 'stock', 'FoReturnScreen': 'stock',
    'FoStockDocScreen': 'stock_receive', 'FoSummaryScreen': 'fieldops_summary',
    // CRM
    'CrmHubScreen': 'crm_hub', 'CrmLeadsScreen': 'crm_leads', 'CrmLeadScreen': 'crm_lead',
    'CrmLeadFormScreen': 'crm_lead_form', 'CrmPipelineScreen': 'crm_pipeline', 'CrmDealScreen': 'crm_deal',
    'CrmContactsScreen': 'crm_contacts', 'CrmContactScreen': 'crm_contacts', 'CrmContactFormScreen': 'crm_contacts',
    'CrmActivitiesScreen': 'crm_activities', 'CrmProductsScreen': 'crm_products', 'CrmQuotationScreen': 'crm_quotation',
    'CrmVisitScreen': 'crm_visit', 'CrmTargetScreen': 'crm_target', 'CrmCommissionsScreen': 'crm_commissions',
    // Help Desk
    'HdHubScreen': 'hd_hub', 'HdTicketsScreen': 'hd_tickets', 'HdTicketScreen': 'hd_ticket',
    'HdNewTicketScreen': 'hd_new_ticket', 'HdJobsScreen': 'hd_jobs', 'HdJobScreen': 'hd_job',
    'HdCustomersScreen': 'hd_customers', 'HdCustomerFormScreen': 'hd_customers',
    // Timekeeper
    'TkHubScreen': 'tk_hub', 'TkAttendanceScreen': 'tk_attendance', 'TkCrewScreen': 'tk_crew',
    'TkLeaveScreen': 'tk_person', 'TkWagerFormScreen': 'tk_wager', 'TkLeaveReportScreen': 'tk_leave_report',
    'TkPayScreen': 'tk_pay', 'TkReportScreen': 'tk_report', 'TkProfileScreen': 'tk_profile',
    'TkRequestsScreen': 'tk_requests', 'TkTerminateScreen': 'tk_terminate',
    // Fleet (on hold)
    'FleetHubScreen': 'fleet_hub', 'FleetFuelScreen': 'fleet_fuel', 'FleetFuelHistoryScreen': 'fleet_fuel_history',
    'FleetTripsScreen': 'fleet_trips', 'FleetDefectScreen': 'fleet_defect', 'FleetVehicleFormScreen': 'fleet_vehicle_form',
  };

  static const String appStartKey = 'app_start';
  static const Set<String> kinds = {'slow_screen', 'frozen', 'slow_call', 'cold_start', 'failed_call'};

  static const String kSums = 'wf_perf_sums';
  static const String kEvents = 'wf_perf_events';
  static const String kOutbox = 'wf_perf_outbox';
  static const String kCapped = 'wf_perf_capped';
  static const int maxItems = 100;
  static const int maxSamples = 500;   // per screen per hour; enough for p95
  static const Duration maxAge = Duration(days: 14);
  static const Duration openTimeout = Duration(seconds: 30);
  /// A gap longer than this is the phone suspending the app, not a freeze.
  static const Duration maxFreeze = Duration(seconds: 60);
  /// A process started more than this before main() was started for a service, not for the screen.
  static const int coldStartWindowMs = 10000;

  static const MethodChannel _native = MethodChannel('com.metaxperts.gwm/exit_reason');

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;
  @visibleForTesting
  static PerfRules? debugRules;

  static PerfRules _rules = const PerfRules();
  static PerfRules get rules => debugRules ?? _rules;
  static bool get enabled => rules.enabled;

  static final Map<String, PerfSum> _sums = {};
  static final List<Map<String, dynamic>> _events = [];
  static Timer? _saveTimer;
  static String _version = '';
  static int _build = 0;
  static DateTime? _lastSend;
  static Future<void>? _flushing;
  static bool _coldDone = false;
  static bool _loaded = false;
  static String? _screenNow;

  /// The §36 key of the screen in front (null = not a listed screen).
  static String? get currentScreen => _screenNow;

  /// Pure: the contract's key pattern.
  static bool validKey(String k) => RegExp(r'^[a-z][a-z0-9_.]{1,59}$').hasMatch(k);

  /// Reads the /config switch and thresholds — called at start and after every /config.
  static Future<void> load() async {
    try {
      _rules = PerfRules.of(await WfConfig.cached());
    } catch (_) {
      _rules = const PerfRules();
    }
    _loaded = true;
    if (_build == 0) {
      try {
        final p = await PackageInfo.fromPlatform();
        _version = p.version;
        _build = int.tryParse(p.buildNumber) ?? 0;
      } catch (_) {}
    }
    if (!enabled) {
      _sums.clear();   // switched off: nothing measured, the queue cleared
      _events.clear();
      try {
        final p = await SharedPreferences.getInstance();
        await p.remove(kSums);
        await p.remove(kEvents);
        await p.remove(kOutbox);
        await p.remove(kCapped);
      } catch (_) {}
    }
  }

  static bool get inFront => _inFront();

  /// The connection now: wifi | mobile | none (same values in /perf and /errors).
  static Future<String> networkNow() => _network();

  static bool _inFront() {
    try {
      final s = WidgetsBinding.instance.lifecycleState;
      return s == null || s == AppLifecycleState.resumed;
    } catch (_) {
      return false;   // no UI binding (a background engine)
    }
  }

  // ── recording ────────────────────────────────────────────────────────────────

  /// One screen showed its content [ms] after it was opened.
  static void screenOpened(String screen, int ms) {
    final r = rules;
    if (!r.enabled || !validKey(screen) || ms < 0) return;
    final slow = r.slowScreenMs != null && ms >= r.slowScreenMs!;
    _sum(screen).add(ms, slow: slow);
    if (slow) _event(screen == appStartKey ? 'cold_start' : 'slow_screen', screen: screen, durationMs: ms);
    _scheduleSave();
  }

  /// The UI did not answer for [ms] on [screen].
  static void froze(int ms, {String? screen}) {
    final r = rules;
    if (!r.enabled || r.frozenMs == null || ms < r.frozenMs!) return;
    final s = screen ?? _screenNow;
    if (s != null && validKey(s)) _sum(s).frozen++;
    _event('frozen', screen: s, durationMs: ms);
    _scheduleSave();
  }

  /// One server call took [ms] (status null = no answer). Called by WfApi for every call.
  static void call(String path, int ms, {int? status}) {
    final r = rules;
    if (!r.enabled || r.slowCallMs == null || ms < r.slowCallMs!) return;
    final p = WfErrors.apiPath(path);
    if (p == '/perf' || !_inFront()) return;   // only what the employee waits for; never our own send
    _event('slow_call', screen: _screenNow, durationMs: ms, apiPath: p, httpStatus: status);
    _scheduleSave();
  }

  /// Build 96 (LABLI1): a call that failed on the network — where it broke (dns / connect / tls /
  /// response), v4 or v6, and the carrier. Only while the server takes it (perf.callDetail); also
  /// from the background (a queue send is what fails on a dead link).
  static void failedCall(String path, int ms, {required String stage, String? family}) {
    final r = rules;
    if (!r.enabled || !r.callDetail) return;
    final p = WfErrors.apiPath(path);
    if (p == '/perf') return;
    final f = WfNetMonitor.view.value.facts;
    _event('failed_call', screen: _screenNow, durationMs: ms, apiPath: p,
        detail: callDetail(stage: stage, family: family, carrier: f.carrier, ipv6: f.ipv6));
    _scheduleSave();
  }

  /// Pure: the network detail of a failed call (nulls left out). [facts] = WfNetMonitor's last facts.
  static Map<String, dynamic> callDetail({required String stage, String? family, String? carrier, bool? ipv6}) => {
        'failStage': stage,
        if (family != null) 'ipFamily': family,
        if (carrier != null && carrier.trim().isNotEmpty)
          'carrier': carrier.trim().length > 60 ? carrier.trim().substring(0, 60) : carrier.trim(),   // server: ≤60
        if (ipv6 != null) 'ipv6': ipv6,
      };

  static PerfSum _sum(String screen) {
    final k = sumKey(version: _version, build: _build, hour: WfUsage.hourOf(clock()), screen: screen);
    return _sums.putIfAbsent(k, () => PerfSum());
  }

  static void _event(String kind, {String? screen, required int durationMs, String? apiPath, int? httpStatus, Map<String, dynamic>? detail}) {
    final e = <String, dynamic>{
      'clientRef': const Uuid().v4(),
      'kind': kind,
      'at': clock().toUtc().toIso8601String(),
      if (screen != null && validKey(screen)) 'screen': screen,
      'durationMs': durationMs,
      if (apiPath != null) 'apiPath': apiPath,
      if (httpStatus != null) 'httpStatus': httpStatus,
      if (detail != null) ...detail,
      'v': _version,
      'b': _build,
    };
    _events.add(e);
    unawaited(_network().then((n) => e['network'] = n));
  }

  static Future<String> _network() async {
    try {
      final c = await Connectivity().checkConnectivity();
      if (c.contains(ConnectivityResult.wifi) || c.contains(ConnectivityResult.ethernet)) return 'wifi';
      if (c.contains(ConnectivityResult.mobile)) return 'mobile';
      return c.every((x) => x == ConnectivityResult.none) ? 'none' : 'mobile';
    } catch (_) {
      return 'none';
    }
  }

  static void _scheduleSave() {
    _saveTimer ??= Timer(const Duration(seconds: 30), () {
      _saveTimer = null;
      unawaited(save());
    });
  }

  /// Pure: the stored key of one screen-hour.
  static String sumKey({required String version, required int build, required DateTime hour, required String screen}) =>
      [version, '$build', hour.toIso8601String(), screen].join('|');

  /// Adds what is in memory to the stored data.
  static Future<void> save() async {
    if (_sums.isEmpty && _events.isEmpty) return;
    final sums = Map<String, PerfSum>.of(_sums);
    final events = List<Map<String, dynamic>>.of(_events);
    _sums.clear();
    _events.clear();
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final stored = decodeSums(p.getString(kSums));
      sums.forEach((k, s) => stored[k] = (stored[k] ?? PerfSum())..merge(s));
      await p.setString(kSums, jsonEncode({for (final e in stored.entries) e.key: e.value.toJson()}));
      final all = [..._decodeEvents(p.getString(kEvents)), ...events];
      // APP-3b (29 Oct): how many the cap dropped, so the server shows "at least N"
      final capped = decodeCounts(p.getString(kCapped));
      droppedBy(all, rules.maxEventsPerHour).forEach((k, n) => capped[k] = (capped[k] ?? 0) + n);
      await p.setString(kCapped, jsonEncode(capped));
      await p.setString(kEvents, jsonEncode(capEvents(all, rules.maxEventsPerHour)));
    } catch (_) {}
  }

  static Map<String, PerfSum> decodeSums(String? raw) {
    try {
      final m = jsonDecode(raw ?? '{}') as Map;
      return {for (final e in m.entries) '${e.key}': PerfSum.fromJson(e.value as Map)};
    } catch (_) {
      return {};
    }
  }

  static List<Map<String, dynamic>> _decodeEvents(String? raw) {
    try {
      return [for (final e in jsonDecode(raw ?? '[]') as List) Map<String, dynamic>.from(e as Map)];
    } catch (_) {
      return [];
    }
  }

  /// Pure: at most [perHour] events in each clock hour, the newest kept (oldest dropped first).
  static List<Map<String, dynamic>> capEvents(List<Map<String, dynamic>> events, int perHour) {
    if (perHour <= 0) return [];
    final byHour = <String, List<Map<String, dynamic>>>{};
    for (final e in events) {
      final at = DateTime.tryParse('${e['at']}');
      if (at == null) continue;
      byHour.putIfAbsent(WfUsage.hourOf(at).toIso8601String(), () => []).add(e);
    }
    final out = <Map<String, dynamic>>[];
    for (final list in byHour.values) {
      list.sort((a, b) => '${a['at']}'.compareTo('${b['at']}'));
      out.addAll(list.length > perHour ? list.sublist(list.length - perHour) : list);
    }
    out.sort((a, b) => '${a['at']}'.compareTo('${b['at']}'));
    return out;
  }

  /// Pure: the events [capEvents] leaves out, counted per "version|build|hour|kind".
  static Map<String, int> droppedBy(List<Map<String, dynamic>> events, int perHour) {
    final kept = capEvents(events, perHour).map((e) => e['clientRef']).toSet();
    final out = <String, int>{};
    for (final e in events) {
      final at = DateTime.tryParse('${e['at']}');
      if (at == null || kept.contains(e['clientRef'])) continue;
      final k = '${e['v']}|${e['b']}|${WfUsage.hourOf(at).toIso8601String()}|${e['kind']}';
      out[k] = (out[k] ?? 0) + 1;
    }
    return out;
  }

  static Map<String, int> decodeCounts(String? raw) {
    try {
      final m = jsonDecode(raw ?? '{}') as Map;
      return {for (final e in m.entries) '${e.key}': (e.value as num).toInt()};
    } catch (_) {
      return {};
    }
  }

  /// Pure: the [q] percentile (nearest rank) of [samples].
  static int percentile(List<int> samples, double q) {
    if (samples.isEmpty) return 0;
    final s = [...samples]..sort();
    final i = (q * s.length).ceil() - 1;
    return s[i.clamp(0, s.length - 1)];
  }

  /// Pure: finished hours as batches (one app version + build each, ≤ [max] summaries and events
  /// each, the cap counts in the first), and what is still open (the current hour: its events wait
  /// until the hour is over, so the hourly cap sees all of them). Anything older than 14 days is dropped.
  static ({List<Map<String, dynamic>> batches, Map<String, PerfSum> open, List<Map<String, dynamic>> openEvents,
      Map<String, int> openCapped}) pack(Map<String, PerfSum> sums, List<Map<String, dynamic>> events, DateTime now,
      {int max = maxItems, Map<String, int> capped = const {}}) {
    final open = <String, PerfSum>{};
    final openEvents = <Map<String, dynamic>>[];
    final openCapped = <String, int>{};
    final caps = <String, List<Map<String, dynamic>>>{};
    final current = WfUsage.hourOf(now);
    final oldest = now.toUtc().subtract(maxAge);
    final summaries = <String, List<Map<String, dynamic>>>{};
    final evs = <String, List<Map<String, dynamic>>>{};
    sums.forEach((k, s) {
      final p = k.split('|');
      if (p.length != 4 || s.opens <= 0 && s.frozen <= 0) return;
      final from = DateTime.tryParse(p[2]);
      if (from == null || from.isBefore(oldest)) return;
      if (!from.isBefore(current)) {
        open[k] = s;
        return;
      }
      summaries.putIfAbsent('${p[0]}|${p[1]}', () => []).add({
        'screen': p[3],
        'from': from.toIso8601String(),
        'to': from.add(const Duration(hours: 1)).toIso8601String(),
        'opens': s.opens,
        'p50Ms': percentile(s.samples, 0.5),
        'p95Ms': percentile(s.samples, 0.95),
        'maxMs': s.max,
        'slow': s.slow,
        'frozen': s.frozen,
      });
    });
    for (final e in events) {
      final at = DateTime.tryParse('${e['at']}');
      if (at == null || at.isBefore(oldest)) continue;
      if (!WfUsage.hourOf(at).isBefore(current)) {
        openEvents.add(e);
        continue;
      }
      evs.putIfAbsent('${e['v']}|${e['b']}', () => []).add({
        for (final f in e.entries)
          if (f.key != 'v' && f.key != 'b') f.key: f.value,
      });
    }
    capped.forEach((k, n) {
      final p = k.split('|');
      final from = p.length == 4 ? DateTime.tryParse(p[2]) : null;
      if (from == null || from.isBefore(oldest) || n <= 0) return;
      if (!from.isBefore(current)) {
        openCapped[k] = n;
        return;
      }
      caps.putIfAbsent('${p[0]}|${p[1]}', () => []).add({'from': from.toIso8601String(), 'kind': p[3], 'dropped': n});
    });
    final batches = <Map<String, dynamic>>[];
    for (final vb in {...summaries.keys, ...evs.keys, ...caps.keys}) {
      final i = vb.indexOf('|');
      final s = summaries[vb] ?? const [], e = evs[vb] ?? const [];
      for (var n = 0; n == 0 || n < math.max(s.length, e.length); n += max) {
        batches.add({
          'appVersion': vb.substring(0, i),
          'build': int.tryParse(vb.substring(i + 1)) ?? 0,
          'summaries': s.length > n ? s.sublist(n, math.min(n + max, s.length)) : const [],
          'events': e.length > n ? e.sublist(n, math.min(n + max, e.length)) : const [],
          if (n == 0 && caps[vb] != null) 'capped': caps[vb],
        });
      }
    }
    return (batches: batches, open: open, openEvents: openEvents, openCapped: openCapped);
  }

  /// Pure: what happens to a sent batch — 'sent', 'drop' or 'keep' (same rules as usage:
  /// 409 kept only for the consent hold, 429 / 5xx / offline kept, 400 and other 4xx dropped).
  static String outcomeOf(int status, {String? code}) => WfUsage.outcomeOf(status, code: code);

  // ── sending ──────────────────────────────────────────────────────────────────

  /// Sync scheduler task: moves finished hours and the events into the outbox, sends one batch
  /// (at most one a minute).
  static Future<void> flush() => _flushing ??= _flush().whenComplete(() => _flushing = null);

  static Future<void> _flush() async {
    if (!enabled) return;
    try {
      await save();
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final packed = pack(decodeSums(p.getString(kSums)), _decodeEvents(p.getString(kEvents)), clock(),
          capped: decodeCounts(p.getString(kCapped)));
      final outbox = [...(p.getStringList(kOutbox) ?? const <String>[])];
      for (final b in packed.batches) {
        outbox.add(jsonEncode({'clientRef': const Uuid().v4(), ...b}));
      }
      final cut = clock().toUtc().subtract(maxAge);
      outbox.removeWhere((s) {
        try {
          final b = jsonDecode(s) as Map;
          final times = [
            for (final x in b['summaries'] as List) '${x['to']}',
            for (final x in b['events'] as List) '${x['at']}',
            for (final x in (b['capped'] as List?) ?? const []) '${x['from']}',
          ];
          return times.every((t) => (DateTime.tryParse(t) ?? cut).isBefore(cut));
        } catch (_) {
          return true;
        }
      });
      await p.setString(kSums, jsonEncode({for (final e in packed.open.entries) e.key: e.value.toJson()}));
      await p.setString(kEvents, jsonEncode(packed.openEvents));
      await p.setString(kCapped, jsonEncode(packed.openCapped));
      await p.setStringList(kOutbox, outbox);
      if (outbox.isEmpty) return;
      final now = clock();
      if (_lastSend != null && now.difference(_lastSend!) < const Duration(minutes: 1)) return;
      if (!await WfApi.mayReport()) return;   // build 96: never from a signed-out phone
      _lastSend = now;
      final batch = Map<String, dynamic>.from(jsonDecode(outbox.first) as Map);
      int status;
      String? code;
      try {
        final r = await WfApi.post('/perf', {
          ...batch,
          'platform': Platform.isIOS ? 'ios' : 'android',
          'os': RegExp(r'\d+(\.\d+)*').firstMatch(Platform.operatingSystemVersion)?.group(0) ?? '',
        });
        status = r.statusCode;
        if (status == 409) code = WfApi.errorCode(r);
      } catch (_) {
        status = 0;
      }
      if (outcomeOf(status, code: code) == 'keep') return;
      await p.reload();
      final now2 = [...(p.getStringList(kOutbox) ?? const <String>[])]..remove(outbox.first);
      await p.setStringList(kOutbox, now2);
    } catch (e) {
      debugPrint('⚠️ [perf] not sent: ${e.runtimeType}');
    }
  }

  // ── screens, freezes, cold start ─────────────────────────────────────────────

  static final WfPerfObserver observer = WfPerfObserver();
  static Timer? _ticker;
  static Stopwatch? _tick;
  static int _lastTickMs = 0;

  /// Starts the freeze watch (called once from main after runApp; the navigator observer is in
  /// GetMaterialApp.navigatorObservers).
  static void start() {
    unawaited(load());
    _tick ??= Stopwatch()..start();
    _ticker ??= Timer.periodic(const Duration(milliseconds: 250), (_) => _onTick());
  }

  static void _onTick() {
    final now = _tick!.elapsedMilliseconds;
    final gap = now - _lastTickMs;
    _lastTickMs = now;
    if (!enabled || !_inFront()) return;
    final ms = frozenFor(gap, tickMs: 250);
    if (ms != null) froze(ms);
  }

  /// Pure: the freeze in a gap of [gapMs] between two ticks [tickMs] apart (null = none; a gap
  /// longer than [maxFreeze] is the phone suspending the app).
  static int? frozenFor(int gapMs, {required int tickMs}) {
    final ms = gapMs - tickMs;
    if (ms <= 0 || ms > maxFreeze.inMilliseconds) return null;
    return ms;
  }

  /// Longer than this is never an app start (a sign-in or a permission screen waited for a person).
  static const int coldStartMaxMs = 60000;

  /// The first screen with content after a cold start: [mainMs] after main() started.
  static Future<void> firstContent(int mainMs) async {
    if (_coldDone) return;
    _coldDone = true;
    if (mainMs > coldStartMaxMs) return;   // a person, not the app, took that long (30 Oct)
    int? processMs;
    if (Platform.isAndroid) {
      try {
        processMs = await _native.invokeMethod<int>('processAgeMs');
      } catch (_) {}
    }
    screenOpened(appStartKey, coldStartMs(mainMs: mainMs, processMs: processMs));
  }

  /// Pure: the cold start — from the process start when the process was started for this screen,
  /// otherwise (started earlier by a service, or not known) from main().
  static int coldStartMs({required int mainMs, int? processMs}) {
    if (processMs == null || processMs < mainMs || processMs - mainMs > coldStartWindowMs) return mainMs;
    return processMs;
  }

  /// Pure: the §36 key of the first listed screen class in [classNames] (top first).
  static String? keyOf(Iterable<String> classNames) {
    for (final c in classNames) {
      final k = screenKeys[c];
      if (k != null) return k;
    }
    return null;
  }

  static void _front(String? key) {
    _screenNow = key;
  }

  @visibleForTesting
  static void resetForTest() {
    _sums.clear();
    _events.clear();
    _coldDone = false;
    _screenNow = null;
  }

  @visibleForTesting
  static List<Map<String, dynamic>> get eventsForTest => _events;
  @visibleForTesting
  static Map<String, dynamic> sumsForTest() => {for (final e in _sums.entries) e.key: e.value.toJson()};
}

/// One screen in one clock hour.
class PerfSum {
  int opens = 0, slow = 0, frozen = 0, max = 0;
  final List<int> samples = [];

  void add(int ms, {required bool slow}) {
    opens++;
    if (slow) this.slow++;
    if (ms > max) max = ms;
    if (samples.length < WfPerf.maxSamples) {
      samples.add(ms);
    } else {
      samples[opens % WfPerf.maxSamples] = ms;   // keeps a spread of the hour
    }
  }

  void merge(PerfSum o) {
    opens += o.opens;
    slow += o.slow;
    frozen += o.frozen;
    max = math.max(max, o.max);
    for (final s in o.samples) {
      if (samples.length >= WfPerf.maxSamples) break;
      samples.add(s);
    }
  }

  Map<String, dynamic> toJson() => {'o': opens, 's': slow, 'f': frozen, 'm': max, 'x': samples};

  static PerfSum fromJson(Map j) {
    int n(dynamic v) => v is num ? v.toInt() : 0;
    final s = PerfSum()
      ..opens = n(j['o'])
      ..slow = n(j['s'])
      ..frozen = n(j['f'])
      ..max = n(j['m']);
    final x = j['x'];
    if (x is List) s.samples.addAll(x.whereType<num>().map((e) => e.toInt()));
    return s;
  }
}

/// Times every pushed screen of the §36 list from its push to its first frame with content.
class WfPerfObserver extends NavigatorObserver {
  final Map<Route<dynamic>, String?> _keys = {};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _track(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _keys.remove(oldRoute);
    if (newRoute != null) _track(newRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    WfAction.note('back', _keys.remove(route));   // APP-3a: the last action
    if (previousRoute != null && _keys.containsKey(previousRoute)) WfPerf._front(_keys[previousRoute]);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _keys.remove(route);

  void _track(Route<dynamic> route) {
    if (route is! ModalRoute) return;
    // the first route is pushed before the saved /config is read: measured until the switch is known.
    // Off: the screen is still named once (error reports carry it, APP-3a), nothing is timed.
    final timed = !(WfPerf._loaded && !WfPerf.enabled);
    final sw = Stopwatch()..start();
    final cold = !WfPerf._coldDone;
    _keys[route] = null;
    var lastCheck = -1000;
    var done = false;

    void check(Duration _) {
      if (done) return;
      if (!_keys.containsKey(route) || !route.isActive || !WfPerf._inFront() ||
          sw.elapsed > WfPerf.openTimeout) {
        done = true;   // left, sent to the background or still loading: not counted
        return;
      }
      final ctx = route.subtreeContext;
      if (ctx == null || sw.elapsedMilliseconds - lastCheck < 100) {
        _again(check);
        return;
      }
      lastCheck = sw.elapsedMilliseconds;
      final scan = WfPerfScan.of(ctx as Element);
      final key = scan.key;
      if (key == null) {
        done = true;   // not a listed screen
        // prod ERR-UC3ACM (iPhone, 30 Oct): the sign-in screen is not listed, so the cold start ran
        // on through 15 minutes of signing in ("app_start 898.7 s") — the first screen ends it
        if (cold) WfPerf._coldDone = true;
        return;
      }
      if (_keys[route] == null) {
        _keys[route] = key;
        if (route.isCurrent) {
          WfPerf._front(key);
          WfAction.note('open', key);
        }
      }
      if (!timed) {
        done = true;
        return;
      }
      if (scan.loading) {
        _again(check);
        return;
      }
      done = true;
      WfPerf.screenOpened(key, sw.elapsedMilliseconds);
      if (cold && _mainMs != null) unawaited(WfPerf.firstContent(_mainMs!.call()));
    }

    _again(check);
  }

  static void _again(FrameCallback f) {
    SchedulerBinding.instance.addPostFrameCallback(f);
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Milliseconds since main() started (main.dart sets it to its boot clock).
  static int Function()? _mainMs;
  static set mainClock(int Function() f) => _mainMs = f;
}

/// What a route shows: the §36 key of its screen and whether a loading spinner is still visible.
class WfPerfScan {
  final String? key;
  final bool loading;
  const WfPerfScan(this.key, this.loading);

  static WfPerfScan of(Element root) {
    String? key;
    var loading = false;
    void visit(Element e) {
      if (loading && key != null) return;
      final w = e.widget;
      if (hidden(w)) return;   // an inactive tab / offstage page is not what the employee sees
      key ??= WfPerf.screenKeys[w.runtimeType.toString()];
      if (isSpinner(w)) loading = true;
      e.visitChildren(visit);
    }
    visit(root);
    return WfPerfScan(key, loading);
  }

  /// Pure: an indeterminate spinner or a marked loading skeleton (a progress bar with a value is
  /// content, not loading).
  static bool isSpinner(Widget w) =>
      w is AppBusyMarker || (w is ProgressIndicator && w.value == null);

  /// Pure: a subtree that is built but not shown.
  static bool hidden(Widget w) =>
      (w is Offstage && w.offstage) || (w is TickerMode && !w.enabled) || (w is Visibility && !w.visible);
}
