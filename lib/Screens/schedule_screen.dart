


import '../Services/wf_api.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../ui/app_ui.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../AppColors.dart';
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
  });

  /// v9.1: the day tapped on the hub's calendar (null = the whole week / month).
  final DateTime? pickedDay;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  // ── Design tokens ──────────────────────────────────────────────────────
  static Color get _bgPage => AppColors.surface;
  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;

  // ── State ──────────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _routes = [];
  bool    _isLoading = true;
  String? _error;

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
  Future<void> _fetchRoutes() async {
    setState(() {
      _isLoading = true;
      _error     = null;
    });

    if (_empId.isEmpty) {
      setState(() {
        _error     = 'Employee info not found.\nPlease log out and log in again.';
        _isLoading = false;
      });
      return;
    }

    try {
      final uri = Uri.parse(
        '${WfServer.mobile}/config',
      ).replace(queryParameters: {
        'emp_id':       _empId,
        'company_code': _companyCode,
      });

      debugPrint('📅 [ScheduleScreen] Fetching: $uri');

      final response = await WfApi.legacyGet('routes', uri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));

      debugPrint('📅 [ScheduleScreen] Status: ${response.statusCode}');
      debugPrint('📅 [ScheduleScreen] Body  : ${response.body}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);

        // Handle Oracle ORDS {items:[]} or plain list
        List<dynamic> items = [];
        if (decoded is List) {
          items = decoded;
        } else if (decoded is Map && decoded.containsKey('items')) {
          items = decoded['items'] as List<dynamic>;
        } else if (decoded is Map && decoded.containsKey('routes')) {
          items = decoded['routes'] as List<dynamic>;
        }

        setState(() {
          _routes    = items.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          _isLoading = false;
        });
        widget.onRoutesLoaded?.call(_routes);
      } else {
        setState(() {
          _error     = 'Server error: ${response.statusCode}';
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('❌ [ScheduleScreen] Fetch error: $e');
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _error     = 'Failed to load schedule.\nCheck your connection and try again.';
        _isLoading = false;
      });
    }
  }

  // ── Field helpers ──────────────────────────────────────────────────────

  String _getDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ??
        r['ROUTE_DATE']    ?? r['route_date']    ??
        r['DATE']          ?? r['date']          ?? '';
    if (raw.toString().isEmpty) return '—';
    final s = raw.toString();
    return s.length >= 10 ? s.substring(0, 10) : s;
  }

  String _getTimeRange(Map<String, dynamic> r) {
    final start = r['START_TIME'] ?? r['start_time'] ??
        r['FROM_TIME']  ?? r['from_time']  ?? '';
    final end   = r['END_TIME']   ?? r['end_time']   ??
        r['TO_TIME']    ?? r['to_time']     ?? '';
    if (start.toString().isEmpty && end.toString().isEmpty) return '';
    return '${start.toString()} – ${end.toString()}';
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
    final today = DateTime.now();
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

    return Scaffold(
      backgroundColor: _bgPage,
      body: Column(
        children: [
          AppBanner(
            eyebrow: 'Field operations',
            title: 'Schedule',
            subtitle: 'Your assigned sites',
            leading: BannerBackButton(onTap: () => Navigator.maybePop(context)),
            action: BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _loadEmployeeAndFetch),
          ),
          Expanded(
            child: Transform.translate(
              offset: const Offset(0, -36),
              child: _buildBody(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return Center(
        child: CircularProgressIndicator(
          color: AppColors.tealLight,
          strokeWidth: 3,
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 48),
              const SizedBox(height: 16),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: _loadEmployeeAndFetch,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _teal,
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_routes.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_today_outlined,
                color: _teal.withOpacity(0.5), size: 56),
            const SizedBox(height: 16),
            Text(
              'No routes scheduled',
              style: TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 15,
                  fontWeight: FontWeight.w500),
            ),
          ],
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
          ? 'No routes on ${widget.pickedDay!.day}/${widget.pickedDay!.month}/${widget.pickedDay!.year}'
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
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        itemCount: filtered.length,
        itemBuilder: (context, index) {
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

  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;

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

    return Container(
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
          Row(
            children: [
              Flexible(child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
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
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              )),
              const Spacer(),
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
            colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(999),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF083C32).withOpacity(0.30),
              blurRadius: 12,
              spreadRadius: -4,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: const [
            Icon(Icons.map_rounded, size: 15, color: Colors.white),
            SizedBox(width: 6),
            Text(
              'GPS View',
              style: TextStyle(
                color: Colors.white,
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