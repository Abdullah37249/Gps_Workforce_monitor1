


import '../Services/wf_api.dart';
import 'dart:convert';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../ui/app_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../AppColors.dart';
import '../Services/wf_today.dart';
import '../Services/wf_refresh.dart';
import 'route_map_screen.dart';
import 'navigation_screen.dart';
import '../Services/wf_server.dart';

// ═══════════════════════════════════════════════════════════════════════════
// schedule_screen.dart
//
// Opens when user taps "Schedule" in the bottom nav bar.
// Reads empId and companyCode from SharedPreferences (same as LeaveViewModel).
// Fetches routes from:
//   params: emp_id, company_code
//
// Displays cards exactly like the screenshot:
//   - Date badge (teal pill, top-left)
//   - Status badge (Approved/Pending, top-right)
//   - Route name (bold title)
//   - Clock icon + time range
//   - GPS View button (always shown)
//   - Start button (shown only when status is NOT Approved)
// ═══════════════════════════════════════════════════════════════════════════

// ── v10.11 (test run 1): pure schedule helpers (unit-tested) ─────────────────

/// '2026-10-09' / ISO → 'Fri 9 Oct' ('Fri 9 Oct 2025' in another year); '—' when missing (SC7).
String scheduleDayText(dynamic raw, {DateTime? now}) {
  final s = '${raw ?? ''}'.trim();
  if (s.isEmpty || s == 'null') return '—';
  final d = DateTime.tryParse(s.length >= 10 ? s.substring(0, 10) : s);
  if (d == null) return s;
  // UI (15 Oct): company today (server clock + shift) when no [now] is given.
  return DateFormat(d.year == (now ?? WfToday.lastCompanyToday ?? DateTime.now()).year ? 'EEE dd MMM' : 'EEE dd MMM yyyy').format(d);
}

/// 850 → '850 m', 1530 → '1.5 km', 109325 → '109 km' (SC11).
String distanceText(double meters) {
  if (meters < 1000) return '${meters.round()} m';
  final km = meters / 1000;
  return km < 100 ? '${km.toStringAsFixed(1)} km' : '${km.round()} km';
}

/// Monday of [d]'s week (the same week as the Weekly filter and the timesheet).
DateTime weekStartOf(DateTime d) => DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday - 1));

/// The 7 days (Mon–Sun) of [d]'s week.
List<DateTime> weekDaysOf(DateTime d) {
  final s = weekStartOf(d);
  return [for (var i = 0; i < 7; i++) DateTime(s.year, s.month, s.day + i)];
}

/// A month as calendar rows of 7, Monday first; null = a blank cell. Every day of the
/// month is in it (5 or 6 rows when needed — SC1: the last week was cut off).
List<List<DateTime?>> monthGrid(DateTime month) {
  final first = DateTime(month.year, month.month, 1);
  final days = DateTime(month.year, month.month + 1, 0).day;
  final lead = first.weekday - 1;
  final rows = ((lead + days) / 7).ceil();
  return [
    for (var r = 0; r < rows; r++)
      [
        for (var c = 0; c < 7; c++)
          (() {
            final n = r * 7 + c - lead + 1;
            return n < 1 || n > days ? null : DateTime(month.year, month.month, n);
          })(),
      ],
  ];
}

/// A visit still "Pending" on a day before today is shown as missed (SC8).
String visitStatusForDisplay(String status, DateTime? day, DateTime now) {
  if (day == null || status.toLowerCase() != 'pending') return status;
  final today = DateTime(now.year, now.month, now.day);
  return DateTime(day.year, day.month, day.day).isBefore(today) ? 'Missed' : status;
}

class ScheduleScreen extends StatefulWidget {
  /// When false, the screen renders just its body content (no Scaffold /
  /// AppBar) so it can be embedded inline — e.g. inside ScheduleHubScreen's
  /// "Routes" tab. Default true keeps the original standalone behaviour.
  final bool showAppBar;

  /// Optional period to filter routes by: 'Daily' | 'Weekly' | 'Monthly' |
  /// 'Kanban'. Passed in by ScheduleHubScreen so the Daily/Weekly/Monthly/
  /// Kanban tabs also affect the Routes tab. Defaults to null, which means
  /// "no filtering" — i.e. exactly the original standalone behaviour.
  final String? periodFilter;

  /// Reference date used for Weekly/Monthly filtering — the date picked
  /// from ScheduleHubScreen's inline calendar. Defaults to null, which
  /// falls back to today (original behaviour).
  final DateTime? referenceDate;

  /// Optional — fired with the freshly-fetched routes list every time
  /// _fetchRoutes() succeeds. Purely additive: lets ScheduleHubScreen know
  /// which dates have routes (to show a dot on its calendar). Does not
  /// change any fetching/filtering/rendering behaviour of this screen.
  final ValueChanged<List<Map<String, dynamic>>>? onRoutesLoaded;

  const ScheduleScreen({
    super.key,
    this.showAppBar = true,
    this.periodFilter,
    this.referenceDate,
    this.onRoutesLoaded,
    this.pickedDay,
    this.header,
  });

  /// v10.11 (run 1 SC2): the hub's calendar, scrolled with the route list (it was
  /// fixed above it and left the route cards a 60–250 px strip).
  final Widget? header;

  /// v9.1: the day tapped on the hub's calendar (null = the whole week / month).
  final DateTime? pickedDay;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> with WfRefreshOnChange<ScheduleScreen> {
  // 26 Oct (stale-data audit): a route / site / shift changed by HR shows while this screen is open
  // (the change came from a load that just happened → no second forced read here)
  @override
  Set<String> get refreshTopics => const {'schedule', 'sites', 'config'};
  @override
  void onServerChange() => _fetchRoutes(force: false, quiet: true);

  // ── Design tokens ──────────────────────────────────────────────────────
  static Color get _teal => AppColors.tealLight;

  // ── State ──────────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _routes = [];
  bool    _isLoading = true;
  String? _error;              // only "employee info not found" (sign in again)
  bool    _notLoaded = false;  // Owner (17 Oct): the load failed — routes on screen stay, none → AppNoDataYet

  // Employee info — loaded from SharedPreferences same as LeaveViewModel
  String _empId       = '';
  String _companyCode = '';

  @override
  void initState() {
    super.initState();
    _loadEmployeeAndFetch();
  }

  // ── Load from SharedPreferences (same keys as LeaveViewModel) ──────────
  Future<void> _loadEmployeeAndFetch() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    _empId = prefs.getString('userId')      ??
        prefs.getString('user_id')     ??
        prefs.getString('emp_id')      ??
        prefs.getString('empId')       ??
        prefs.getString('employee_id') ??
        prefs.getString('employeeId')  ?? '';

    _companyCode = prefs.getString('companyCode')   ??
        prefs.getString('company_code')  ??
        prefs.getString('COMPANY_CODE')  ?? '';

    debugPrint('📅 [ScheduleScreen] empId      : "$_empId"');
    debugPrint('📅 [ScheduleScreen] companyCode: "$_companyCode"');

    await _fetchRoutes();
  }

  // ── API call ───────────────────────────────────────────────────────────
  Future<void> _fetchRoutes({bool force = true, bool quiet = false}) async {
    if (!mounted) return;
    // 26 Oct (stale-data audit): a quiet reload keeps the routes on screen
    final keep = quiet && _routes.isNotEmpty;
    setState(() {
      if (!keep) _isLoading = true;
      _error     = null;
      _notLoaded = false;
    });
    // 26 Oct (stale-data audit): routes as the server has them now (legacyGet reads a /config up to
    // 5 min old), and today re-worked out (the period filter used the day the app started on)
    if (force) {
      try { await WfConfig.load(force: true).timeout(const Duration(seconds: 10)); } catch (_) {}
    }
    try { await WfToday.companyToday(); } catch (_) {}
    if (!mounted) return;

    // Audit 23 Oct (F8-05): no saved-emp_id gate and no "log out" message — like the Locations tab,
    // the sign-in token identifies the employee; emp_id / company_code go along only when known

    try {
      final uri = Uri.parse(
        '${WfServer.mobile}/config',
      ).replace(queryParameters: {
        if (_empId.isNotEmpty)       'emp_id':       _empId,
        if (_companyCode.isNotEmpty) 'company_code': _companyCode,
      });

      debugPrint('📅 [ScheduleScreen] Fetching: $uri');

      final response = await WfApi.legacyGet('routes', uri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));

      debugPrint('📅 [ScheduleScreen] Status: ${response.statusCode}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);

        // Handle Oracle ORDS {items:[]} or plain list
        List<dynamic> items = [];
        if (decoded is List) {
          items = decoded;
        } else if (decoded is Map && decoded['items'] is List) {
          items = decoded['items'] as List<dynamic>;
        } else if (decoded is Map && decoded['routes'] is List) {
          items = decoded['routes'] as List<dynamic>;
        }

        if (!mounted) return;   // Audit (15 Oct): the screen may be closed by now
        setState(() {
          _routes    = items.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
          _isLoading = false;
        });
        widget.onRoutesLoaded?.call(_routes);
      } else {
        if (!mounted) return;
        setState(() {
          _notLoaded = true;   // Owner (17 Oct): never an error
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('❌ [ScheduleScreen] Fetch error: $e');
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _notLoaded = true;   // Owner (17 Oct): never an error
        _isLoading = false;
      });
    }
  }

  // ── Field helpers ──────────────────────────────────────────────────────

  String _getDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ??
        r['ROUTE_DATE']    ?? r['route_date']    ??
        r['DATE']          ?? r['date']          ?? '';
    return scheduleDayText(raw);   // v10.11 (run 1 SC7): "Sat 10 Oct", not "2026-10-10"
  }

  String _getTimeRange(Map<String, dynamic> r) {
    final start = r['START_TIME'] ?? r['start_time'] ??
        r['FROM_TIME']  ?? r['from_time']  ?? '';
    final end   = r['END_TIME']   ?? r['end_time']   ??
        r['TO_TIME']    ?? r['to_time']     ?? '';
    return AppDateFmt.clockRange(start, end);   // 12-hour display (owner, 30 Oct)
  }

  String _getRouteName(Map<String, dynamic> r) =>
      (r['ROUTE_NAME'] ?? r['route_name'] ?? 'Route').toString();

  String _getStatus(Map<String, dynamic> r) =>
      (r['STATUS'] ?? r['status'] ??
          r['ROUTE_STATUS'] ?? r['route_status'] ?? 'Pending').toString();

  bool _isApproved(String status) => status.toLowerCase() == 'approved';

  String _getDesc(Map<String, dynamic> r) =>
      (r['ROUTE_DESC'] ?? r['route_desc'] ?? '').toString().trim();

  String _getOriginAddress(Map<String, dynamic> r) =>
      (r['ORIGIN_ADDRESS'] ?? r['origin_address'] ?? '').toString().trim();

  String _getDestAddress(Map<String, dynamic> r) =>
      (r['DEST_ADDRESS'] ?? r['dest_address'] ?? '').toString().trim();

  String _getTotalDistance(Map<String, dynamic> r) =>
      (r['TOTAL_DISTANCE'] ?? r['total_distance'] ?? '').toString().trim();

  String _getTotalDuration(Map<String, dynamic> r) =>
      (r['TOTAL_DURATION'] ?? r['total_duration'] ?? '').toString().trim();

  String _getTravelMode(Map<String, dynamic> r) =>
      (r['TRAVEL_MODE'] ?? r['travel_mode'] ?? '').toString().trim();

  String _getTotalWaypoints(Map<String, dynamic> r) =>
      (r['TOTAL_WAYPOINTS'] ?? r['total_waypoints'] ?? '').toString().trim();

  // ── Period filter helpers (Daily / Weekly / Monthly / Kanban) ──────────
  // Daily / Weekly / Monthly filter _routes by date relative to today.
  // Kanban does not filter by date — it groups all routes by status into
  // board columns instead. Only active when widget.periodFilter is set
  // (i.e. when embedded inside ScheduleHubScreen) — standalone usage is
  // unaffected.
  DateTime? _getRawDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ??
        r['ROUTE_DATE']    ?? r['route_date']    ??
        r['DATE']          ?? r['date'];
    if (raw == null || raw.toString().isEmpty) return null;
    return DateTime.tryParse(raw.toString());
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  bool _isSameWeek(DateTime a, DateTime b) {
    final weekStart = b.subtract(Duration(days: b.weekday - 1));
    final startDay  = DateTime(weekStart.year, weekStart.month, weekStart.day);
    final endDay    = startDay.add(const Duration(days: 6));
    final aDay      = DateTime(a.year, a.month, a.day);
    return !aDay.isBefore(startDay) && !aDay.isAfter(endDay);
  }

  bool _isSameMonth(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month;

  List<Map<String, dynamic>> _applyPeriodFilter(
      List<Map<String, dynamic>> items) {
    final period = widget.periodFilter;
    if (period == null || period == 'Kanban') return items;
    // UI (15 Oct): company today (server clock + shift), not the phone date.
    final today = WfToday.lastCompanyToday ?? DateTime.now();
    final ref   = widget.referenceDate ?? today;
    return items.where((r) {
      final d = _getRawDate(r);
      if (d == null) return false;
      if (widget.pickedDay != null && period != 'Daily') return _isSameDay(d, widget.pickedDay!);
      switch (period) {
        case 'Weekly':
          return _isSameWeek(d, ref);
        case 'Monthly':
          return _isSameMonth(d, ref);
        default: // 'Daily'
          return _isSameDay(d, today);
      }
    }).toList();
  }

  Map<String, List<Map<String, dynamic>>> _groupRoutesByStatus(
      List<Map<String, dynamic>> items) {
    final Map<String, List<Map<String, dynamic>>> groups = {};
    for (final r in items) {
      final status = _getStatus(r);
      groups.putIfAbsent(status, () => []).add(r);
    }
    return groups;
  }

  // ── Build ──────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    if (!widget.showAppBar) {
      // Embedded mode — body only (used inside ScheduleHubScreen's
      // "Routes" tab, which already shows its own title/tabs/toggle).
      return _buildBody();
    }

    // UI (15 Oct): standard BannerScaffold + AppBanner like the other hubs.
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Field operations',
        title: 'Schedule',
        subtitle: 'Your assigned sites',
        leading: const BannerBackButton(),
        action: BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _loadEmployeeAndFetch),
      ),
      body: _buildBody(),
    );
  }

  /// With a [ScheduleScreen.header]: the state below the header, all in one scrolling list.
  Widget _withHeader(Widget child) {
    final h = widget.header;
    if (h == null) return child;
    return RefreshIndicator(
      color: _teal,
      onRefresh: _loadEmployeeAndFetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [h, child],
      ),
    );
  }

  Widget _buildBody() {
    if (widget.header != null && widget.periodFilter != 'Kanban') {
      if (_isLoading) return _withHeader(Padding(padding: const EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(color: AppColors.tealLight, strokeWidth: 3))));
      if (_error != null) {
        return _withHeader(AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: _error!,
            actionLabel: 'Refresh', onAction: _loadEmployeeAndFetch));
      }
      // Owner (17 Oct): never an error — saved copy or AppNoDataYet
      if (_notLoaded && _routes.isEmpty) return _withHeader(AppNoDataYet(what: 'your routes', onRefresh: _loadEmployeeAndFetch));
      if (_routes.isEmpty) return _withHeader(const AppEmptyState(icon: Icons.calendar_today_outlined, title: 'No routes scheduled', message: ''));
      if (_applyPeriodFilter(_routes).isEmpty) {
        final label = widget.pickedDay != null && widget.periodFilter != 'Daily'
            ? 'No routes on ${scheduleDayText(widget.pickedDay!.toIso8601String())}'
            : 'No routes for this ${switch (widget.periodFilter ?? 'Daily') { 'Weekly' => 'week', 'Monthly' => 'month', _ => 'day' }}';
        return _withHeader(AppEmptyState(icon: Icons.event_busy_rounded, title: label, message: ''));
      }
    }
    if (_isLoading) {
      return Center(
        child: CircularProgressIndicator(
          color: AppColors.tealLight,
          strokeWidth: 3,
        ),
      );
    }

    // UI (15 Oct): error / empty states use the shared AppEmptyState.
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          child: AppEmptyState(
            icon: Icons.info_outline_rounded,
            title: 'Not available',
            message: _error!,
            actionLabel: 'Refresh',
            actionIcon: Icons.refresh_rounded,
            onAction: _loadEmployeeAndFetch,
          ),
        ),
      );
    }
    // Owner (17 Oct): never an error — saved copy or AppNoDataYet
    if (_notLoaded && _routes.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: AppNoDataYet(what: 'your routes', onRefresh: _loadEmployeeAndFetch),
        ),
      );
    }

    if (_routes.isEmpty) {
      return const Center(
        child: SingleChildScrollView(
          child: AppEmptyState(icon: Icons.calendar_today_outlined, title: 'No routes scheduled', message: ''),
        ),
      );
    }

    // ── Kanban view — groups all routes by status into board columns ─────
    if (widget.periodFilter == 'Kanban') {
      return _buildRoutesKanban();
    }

    // ── Daily / Weekly / Monthly — filter by date (only when periodFilter
    //    is set, i.e. when embedded inside ScheduleHubScreen) ─────────────
    final filtered = _applyPeriodFilter(_routes);

    if (filtered.isEmpty) {
      final label = widget.pickedDay != null && widget.periodFilter != 'Daily'
          ? 'No routes on ${scheduleDayText(widget.pickedDay!.toIso8601String())}'
          : 'No routes for this ${switch (widget.periodFilter ?? 'Daily') { 'Weekly' => 'week', 'Monthly' => 'month', _ => 'day' }}';
      // Adapts to the available height (this list is also embedded in the
      // Schedule hub with very little room) — never overflows.
      return LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxHeight < 160) {
            return Center(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.event_busy_rounded, color: AppColors.textMuted, size: 20),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          return Center(
            child: SingleChildScrollView(
              child: AppEmptyState(
                icon: Icons.event_busy_rounded,
                title: label,
                message: '',
              ),
            ),
          );
        },
      );
    }

    return RefreshIndicator(
      color: _teal,
      onRefresh: _loadEmployeeAndFetch,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: widget.header == null ? const EdgeInsets.symmetric(horizontal: 16, vertical: 16) : const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: filtered.length + (widget.header == null ? 0 : 1),
        itemBuilder: (context, i) {
          if (widget.header != null && i == 0) return widget.header!;
          final index = widget.header == null ? i : i - 1;
          final r = filtered[index];
          final status     = _getStatus(r);
          final isApproved = _isApproved(status);
          return _RouteCard(
            route:         r,
            date:          _getDate(r),
            timeRange:     _getTimeRange(r),
            routeName:     _getRouteName(r),
            status:        status,
            isApproved:    isApproved,
            desc:          _getDesc(r),
            originAddress: _getOriginAddress(r),
            destAddress:   _getDestAddress(r),
            totalDistance: _getTotalDistance(r),
            totalDuration: _getTotalDuration(r),
            travelMode:    _getTravelMode(r),
            totalWaypoints: _getTotalWaypoints(r),
          );
        },
      ),
    );
  }

  // ── Kanban board for Routes — grouped by status into columns ───────────
  Widget _buildRoutesKanban() {
    final groups = _groupRoutesByStatus(_routes);
    const order  = ['Pending', 'Approved', 'Rejected', 'Cancelled'];
    final keys   = [
      ...order.where(groups.containsKey),
      ...groups.keys.where((k) => !order.contains(k)),
    ];

    return RefreshIndicator(
      color: _teal,
      onRefresh: _loadEmployeeAndFetch,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.62,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: keys.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final key      = keys[i];
                final colItems = groups[key]!;
                return _KanbanColumn(
                  title: key,
                  count: colItems.length,
                  children: colItems.map((r) {
                    final status     = _getStatus(r);
                    final isApproved = _isApproved(status);
                    return _RouteCard(
                      route:         r,
                      date:          _getDate(r),
                      timeRange:     _getTimeRange(r),
                      routeName:     _getRouteName(r),
                      status:        status,
                      isApproved:    isApproved,
                      desc:          _getDesc(r),
                      originAddress: _getOriginAddress(r),
                      destAddress:   _getDestAddress(r),
                      totalDistance: _getTotalDistance(r),
                      totalDuration: _getTotalDuration(r),
                      travelMode:    _getTravelMode(r),
                      totalWaypoints: _getTotalWaypoints(r),
                    );
                  }).toList(),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Route Card  —  professional redesign
// ─────────────────────────────────────────────────────────────────────────────
class _RouteCard extends StatelessWidget {
  final Map<String, dynamic> route;
  final String date;
  final String timeRange;
  final String routeName;
  final String status;
  final bool   isApproved;
  final String desc;
  final String originAddress;
  final String destAddress;
  final String totalDistance;
  final String totalDuration;
  final String travelMode;
  final String totalWaypoints;

  const _RouteCard({
    required this.route,
    required this.date,
    required this.timeRange,
    required this.routeName,
    required this.status,
    required this.isApproved,
    required this.desc,
    required this.originAddress,
    required this.destAddress,
    required this.totalDistance,
    required this.totalDuration,
    required this.travelMode,
    required this.totalWaypoints,
  });


  @override
  Widget build(BuildContext context) {
    // ── Build "4 Stops · 28 km · 1h 45m" style summary line ───────────────
    final statsParts = <String>[];
    if (totalWaypoints.isNotEmpty && totalWaypoints != '0') {
      statsParts.add('$totalWaypoints Stops');
    }
    if (totalDistance.isNotEmpty) statsParts.add(totalDistance);
    if (totalDuration.isNotEmpty) statsParts.add(totalDuration);
    final statsLine = statsParts.join(' · ');

    // v10.11 (run 1 SC2): the card body opens the route map too (it did nothing)
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: route['origin_lat'] == null
          ? null
          : () => Navigator.push(context, MaterialPageRoute(builder: (_) => RouteMapScreen(route: route))),
      child: Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [

          // ── Date badge + status badge ───────────────────────────────
          // owner (17 Oct): no Spacer — it took half the free room and cut the date ("Fri 16 …")
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [AppColors.bannerStart, AppColors.bannerEnd],
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                  ),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  date,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textOnDark,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              )),
              const SizedBox(width: 8),
              _StatusBadge(status: status),
            ],
          ),

          const SizedBox(height: 10),

          // ── Route name ────────────────────────────────────────────────
          Text(
            routeName,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),

          if (desc.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              desc,
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.textMuted,
                fontWeight: FontWeight.w500,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],

          // ── Time row ─────────────────────────────────────────────────
          if (timeRange.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.access_time_rounded,
                    size: 14, color: AppColors.textMuted),
                const SizedBox(width: 5),
                Expanded(child: Text(
                  timeRange,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                )),
              ],
            ),
          ],

          // ── Stops · Distance · Duration row ─────────────────────────
          if (statsLine.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  travelMode.isNotEmpty
                      ? _travelModeIcon(travelMode)
                      : Icons.alt_route_rounded,
                  size: 14,
                  color: AppColors.textMuted,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    statsLine,
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],

          const SizedBox(height: 12),

          // ── Action buttons ───────────────────────────────────────────
          // v9.2: GPS View only when the route's stops are on the phone (a scheduled route
          // that is not allocated has none); the Start button takes the rest of the row.
          Row(
            children: [
              if (route['origin_lat'] != null) _GpsViewButton(route: route),
              // v10.5 (audit 14): allocated (approved) routes and route visits can be started too
              if (route['origin_lat'] != null) ...[
                const SizedBox(width: 10),
                Expanded(child: _StartButton(route: route)),
              ],
            ],
          ),
        ],
      ),
    ),
    );
  }

  static IconData _travelModeIcon(String mode) {
    final m = mode.toLowerCase();
    if (m == 'walking' || m == 'walk')  return Icons.directions_walk_rounded;
    if (m == 'cycling' || m == 'cycle') return Icons.directions_bike_rounded;
    return Icons.directions_car_rounded;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Kanban column — fixed-width vertical lane used by the Kanban board view
// ─────────────────────────────────────────────────────────────────────────────
class _KanbanColumn extends StatelessWidget {
  final String title;
  final int count;
  final List<Widget> children;

  const _KanbanColumn({
    required this.title,
    required this.count,
    required this.children,
  });

  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;

  Color get _dotColor {
    switch (title.toLowerCase()) {
      case 'approved':
        return AppColors.tealLight;
      case 'rejected':
      case 'cancelled':
        return AppColors.error;
      default:
        return _tealDark;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 280,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.tealDarkLt.withOpacity(0.6),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(color: _dotColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.cardBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _tealDark,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: children.isEmpty
                ? Center(
              child: Text(
                'Empty',
                style: TextStyle(
                  color: _teal.withOpacity(0.6),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
                : ListView(children: children),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// GPS View Button — opens RouteMapScreen for this route
// ─────────────────────────────────────────────────────────────────────────────
class _GpsViewButton extends StatelessWidget {
  final Map<String, dynamic> route;
  const _GpsViewButton({required this.route});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => RouteMapScreen(route: route),
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppColors.bannerStart, AppColors.bannerEnd],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(999),
          boxShadow: [
            BoxShadow(
              color: AppColors.bannerEnd.withOpacity(0.30),
              blurRadius: 12,
              spreadRadius: -4,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.map_rounded, size: 15, color: AppColors.textOnDark),
            SizedBox(width: 6),
            Text(
              'GPS View',
              style: TextStyle(
                color: AppColors.textOnDark,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Status Badge — light pill (used on white card background)
// ─────────────────────────────────────────────────────────────────────────────
class _StatusBadge extends StatelessWidget {
  final String status;
  const _StatusBadge({required this.status});

  @override
  Widget build(BuildContext context) {
    Color bg;
    Color fg;
    String label;

    switch (status.toLowerCase()) {
      case 'approved':
        bg    = AppColors.successBg;
        fg    = AppColors.tealLight;
        label = 'Allocated';   // v8.1: /config routes are the allocations in force (no approval step)
        break;
      case 'pending':
        bg    = AppColors.warningBg;
        fg    = AppColors.warning;
        label = 'Pending';
        break;
      case 'rejected':
        bg    = AppColors.errorBg;
        fg    = AppColors.error;
        label = 'Rejected';
        break;
      case 'cancelled':
        bg    = AppColors.errorBg;
        fg    = AppColors.error;
        label = 'Cancelled';
        break;
      default:
        bg    = AppColors.surface;
        fg    = AppColors.textSecondary;
        label = status;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Start Button — compact pill, sits alongside GPS View
// ─────────────────────────────────────────────────────────────────────────────
class _StartButton extends StatelessWidget {
  final Map<String, dynamic> route;
  const _StartButton({required this.route});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => NavigationScreen(route: route),
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.primary.withOpacity(0.10),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.play_arrow_rounded, color: AppColors.primary, size: 15),
            const SizedBox(width: 6),
            Text(
              'Start',
              style: TextStyle(
                color: AppColors.primary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}