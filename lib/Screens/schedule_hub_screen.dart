import 'HomeScreenComponents/sidebar_drawer.dart';
import '../Services/wf_refresh.dart';
import 'dart:async';
import '../Services/wf_location_settings.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
// schedule_hub_screen.dart
import '../Services/wf_api.dart';
import '../Services/wf_visit_actions.dart';
import '../Services/wf_geo_fence.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
import '../AppColors.dart';
import '../Services/wf_today.dart';
import '../ui/app_ui.dart';
import '../ui/app_date_fmt.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'HomeScreenComponents/navbar.dart';
import 'schedule_screen.dart';
import 'SelfService/visit_result_sheet.dart';
import 'schedule_filter.dart';
import '../Services/wf_server.dart';
import '../Services/wf_field_ops.dart';

import '../ui/app_toast.dart';
import '../ui/online_gate.dart';
/// Pure (audit 15 Oct): the label for a server visit status; null = no server status yet
/// ("planned" — the phone's own start / done for today still applies).
String? visitServerLabel(String status) => switch (status) {
      'completed' => 'Completed',
      'started' => 'Started',
      'not_done' => 'Not done',
      'rescheduled' => 'Rescheduled',
      'missed' => 'Missed',
      'cancelled' => 'Cancelled',
      _ => null,
    };

/// 26 Oct (stale-data audit): pure — every server status is kept (pending / planned → "Pending"),
/// so the server's answer beats the phone's saved one (a visit the portal set back to pending showed
/// the phone's old "Started"). Null = no status / an unknown word.
String? visitServerStatus(String status) {
  final s = status.trim().toLowerCase();
  return visitServerLabel(s) ?? switch (s) {
    'pending' || 'planned' || 'scheduled' => 'Pending',
    _ => null,
  };
}

class ScheduleHubScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onNavTap;

  const ScheduleHubScreen({
    super.key,
    this.currentIndex = 2,
    this.chatBadgeCount = 0,
    required this.onNavTap,
  });

  @override
  State<ScheduleHubScreen> createState() => _ScheduleHubScreenState();
}

class _ScheduleHubScreenState extends State<ScheduleHubScreen>
    with WfRefreshOnChange<ScheduleHubScreen>, WidgetsBindingObserver {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'schedule', 'sites'};
  @override
  void onServerChange() => _refreshList();

  static Color get _teal => AppColors.tealLight;
  // Phase 1 (17 Oct audit): _tealDark went with the 2-s "Verifying" toast it coloured.

  // ✅ GPS-accuracy tolerance for rectangle/polygon geofence checks (meters)
  static const double _geofenceBufferMeters = 10.0;

  static const _periodTabs = ['Daily', 'Weekly', 'Monthly'];
  String _selectedPeriod = 'Daily';
  DateTime? _pickedDay;   // v7.1: the day tapped on the calendar (null = whole week / month)
  DateTime _selectedFilterDate = WfToday.lastCompanyToday ?? DateTime.now(); // UI (15 Oct): company today

  List<Map<String, dynamic>> _routesForCalendar = [];
  bool _routesActive = false;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  String _empName = 'Employee';
  String _empInitials = '??';

  List<Map<String, dynamic>> _locations = [];
  // Owner (21 Oct, Pixel): the Field Ops beat plan's shops per day (yyyy-MM-dd), shown with the visits
  final Map<String, List<Map<String, dynamic>>> _beatDays = {};
  List<Map<String, dynamic>> get _allRows => [..._locations, for (final l in _beatDays.values) ...l];
  bool _isLoadingLocations = true;
  bool _locationsNotLoaded = false;   // Owner (17 Oct): the load failed — rows on screen stay, none → AppNoDataYet

  String _empId = '';
  String _companyCode = '';



  // Cache for location statuses - key is SCHEDULE_NO (e.g., "SCH-000021")
  final Map<String, Map<String, String>> _statusCache = {};

  /// v10.5 (audit 13/14): today's statuses kept on the phone per visit id (WfVisitActions) —
  /// a refresh no longer puts a started / completed visit back to "Pending".
  Map<String, String> _savedStatus = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);   // 26 Oct (stale-data audit): resume reload
    _loadEmployeeAndFetchLocations();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 26 Oct (stale-data audit): back on screen → the visits and their statuses as the server has
  /// them now (a portal change made while the app was in the background); at most once a minute.
  DateTime? _resumedAt;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    final now = DateTime.now(), last = _resumedAt;
    if (last != null && now.difference(last).inSeconds < 60 && !now.isBefore(last)) return;
    _resumedAt = now;
    unawaited(_refreshList());
  }


  Future<void> _loadEmployeeAndFetchLocations() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    _empId = prefs.getString('userId') ??
        prefs.getString('user_id') ??
        prefs.getString('emp_id') ??
        prefs.getString('empId') ??
        prefs.getString('employee_id') ??
        prefs.getString('employeeId') ?? '';

    _companyCode = prefs.getString('companyCode') ??
        prefs.getString('company_code') ??
        prefs.getString('COMPANY_CODE') ?? '';

    final name = prefs.getString('userName') ??
        prefs.getString('user_name') ??
        prefs.getString('empName') ??
        'Employee';
    if (!mounted) return;   // the tab may be left before prefs load (setState after dispose)
    setState(() {
      _empName = name;
      _empInitials = _getInitials(name);
    });

    debugPrint('📍 [ScheduleHubScreen] empId: "$_empId"');
    debugPrint('📍 [ScheduleHubScreen] companyCode: "$_companyCode"');

    _savedStatus = await WfVisitActions.statuses();
    await _fetchLocations();
    await _fetchBeatDay(null);
    await _fetchLocationStatuses();
    await WfVisitActions.syncQueue();   // v10.5: the outbox / heartbeat send it too
  }

  String _getInitials(String name) {
    if (name.isEmpty) return '??';
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return name[0].toUpperCase();
  }

  // ✅ Get SCHEDULE_NO from location data
  String _getScheduleNo(Map<String, dynamic> r) =>
      (r['schedule_no'] ?? r['SCHEDULE_NO'] ?? '').toString();

  /// Audit (15 Oct): each visit's real status from the server (GET /visits?from&to, Work-Force) —
  /// before, only the phone's memory of today: yesterday's completed visit showed "Missed",
  /// a reinstall showed "Pending", portal moves / cancellations never reached the app.
  /// Not available (older server) → the phone's own status, as before.
  Future<void> _fetchLocationStatuses() async {
    try {
      final now = await WfToday.companyToday(); // UI (15 Oct): company today
      String d(DateTime x) => DateFormat('yyyy-MM-dd').format(x);
      final r = await WfApi.get('/visits?from=${d(now.subtract(const Duration(days: 55)))}&to=${d(now.add(const Duration(days: 6)))}')
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return;
      final decoded = jsonDecode(r.body);
      // Audit 2: a bare array or {items}
      final items = decoded is List ? decoded : decoded is Map && decoded['items'] is List ? decoded['items'] as List : const [];
      // 26 Oct (stale-data audit): a visit with an action still waiting on this phone keeps the
      // phone's status until it is sent; every other server status (pending too) wins
      final waiting = <String>{};
      try {
        final prefs = await SharedPreferences.getInstance();
        for (final e in prefs.getStringList(WfVisitActions.kQueue) ?? const <String>[]) {
          final a = jsonDecode(e);
          if (a is Map && a['visitId'] != null) waiting.add('${a['visitId']}');
        }
      } catch (_) {}
      _statusCache.clear();
      for (final item in items.whereType<Map>()) {
        final id = '${item['id'] ?? ''}';
        final label = visitServerStatus('${item['status'] ?? ''}');
        if (id.isEmpty || label == null || waiting.contains(id)) continue;
        _statusCache[id] = {'label': label, 'updated_at': '${item['updatedAt'] ?? ''}'};
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('⚠️ [STATUS] visit status not loaded (the phone\'s own status is shown): $e');
    }
  }


  Future<void> _fetchLocations() async {
    if (!mounted) return;
    setState(() {
      _isLoadingLocations = true;
      _locationsNotLoaded = false;
    });

    // v7.1: always a fresh /config when the list loads (screen open, pull-to-refresh,
    // calendar refresh) so a visit planned in the portal shows at once; the cached
    // copy is used only when offline. No emp_id gate (the token identifies the employee).
    await WfConfig.load(force: true);

    try {
      final uri = Uri.parse(
        '${WfServer.mobile}/config',
      );   // Audit (15 Oct): no emp_id / company_code — the token identifies the employee

      debugPrint('📍 [ScheduleHubScreen] Fetching: $uri');

      final response = await WfApi.legacyGet('visits', 
        uri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));

      debugPrint('📍 [ScheduleHubScreen] Status: ${response.statusCode}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);

        List<dynamic> items = [];
        if (decoded is List) {
          items = decoded;
        } else if (decoded is Map && decoded['items'] is List) {
          items = decoded['items'] as List<dynamic>;   // null / missing items = no visits, not a crash
        }

        if (!mounted) return;   // Audit (15 Oct): the screen may be closed by now
        setState(() {
          _locations = items.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
          _isLoadingLocations = false;
        });

        debugPrint('📍 [ScheduleHubScreen] Loaded ${_locations.length} locations');
      } else {
        if (!mounted) return;
        setState(() {
          _locationsNotLoaded = true;   // Owner (17 Oct): never an error
          _isLoadingLocations = false;
        });
      }
    } catch (e) {
      debugPrint('❌ [ScheduleHubScreen] Fetch error: $e');
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _locationsNotLoaded = true;   // Owner (17 Oct): never an error
        _isLoadingLocations = false;
      });
    }
  }

  /// Owner (21 Oct, Pixel): the beat plan for [day] (null = today) when Field Operations is on.
  /// GET /field-ops/plan serves today and earlier (22 Oct, prod: a later date is refused); a week /
  /// month shows today's beats plus any tapped day's, never one call per day. Not loaded → the
  /// visits alone, no error.
  Future<void> _fetchBeatDay(DateTime? day) async {
    try {
      if (!await WfFeatures.on('fieldOps')) return;
      if (day != null && DateUtils.dateOnly(day).isAfter(DateUtils.dateOnly(_companyToday))) return;
      final plan = await WfFieldOps.plan(day).timeout(const Duration(seconds: 15));
      final rows = beatPlanRows(plan);
      final key = '${plan['date'] ?? (day == null ? '' : WfFieldOps.day(day))}';
      debugPrint('📍 [ScheduleHubScreen] beat plan $key: ${rows.length} shops');
      if (!mounted || key.isEmpty) return;
      setState(() => _beatDays[key] = rows);
    } catch (e) {
      debugPrint('⚠️ [ScheduleHubScreen] beat plan not loaded (visits only): $e');
    }
  }

  String _getScheduleDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ?? '';
    return scheduleDayText(raw);   // v10.11 (run 1 SC7): "Fri 9 Oct", not "2026-10-09"
  }

  String _getLocationTimeRange(Map<String, dynamic> r) {
    final start = r['START_TIME'] ?? r['start_time'] ?? '';
    final end = r['END_TIME'] ?? r['end_time'] ?? '';
    return AppDateFmt.clockRange(start, end, sep: ' - ');   // 12-hour display (owner, 30 Oct)
  }

  String _getLocationTitle(Map<String, dynamic> r) =>
      (r['LOCATION_NAME'] ?? r['location_name'] ??
          r['BUILDING_OFFICE'] ?? r['building_office'] ?? 'Location').toString();

  // ---------- NEW helper to expose NOTES field to UI ----------
  String _getLocationNotes(Map<String, dynamic> r) =>
      (r['NOTES'] ?? r['notes'] ?? r['NOTE'] ?? r['note'] ?? '').toString().trim();

  double? _toDouble(dynamic v) {
    if (v == null) return null;
    return double.tryParse(v.toString());
  }

  double? _getGeoLat(Map<String, dynamic> r) =>
      _toDouble(r['LAT_IN'] ?? r['lat_in'] ?? r['lat']);

  double? _getGeoLng(Map<String, dynamic> r) =>
      _toDouble(r['LNG_IN'] ?? r['lng_in'] ?? r['lng']);

  double? _getGeoRadius(Map<String, dynamic> r) =>
      _toDouble(r['RADIUS'] ?? r['radius']);

  // ✅ Geofence shape support (circle / rectangle / polygon)
  String? _getShapeType(Map<String, dynamic> r) {
    final v = r['SHAPE_TYPE'] ?? r['shape_type'];
    if (v == null) return null;
    final s = v.toString().trim().toLowerCase();
    return s.isEmpty ? null : s;
  }

  /// ✅ Unified geofence check: handles circle (LAT_IN/LNG_IN/RADIUS),
  /// rectangle (NE/SW corners), and polygon (list of points) shapes.
  bool _isInsideGeofence({
    required double userLat,
    required double userLng,
    required Map<String, dynamic> loc,
    required double geoLat,
    required double geoLng,
    required double geoRadius,
  }) {
    final shapeType = _getShapeType(loc);
    final shapeCoords = WfGeoFence.decodeCoords(loc['SHAPE_COORDS'] ?? loc['shape_coords']);

    // 🐛 DEBUG (temporary): log raw shape info to diagnose geofence mismatches
    debugPrint('🧭 [Geofence Check] shapeType=$shapeType userLat=$userLat userLng=$userLng raw_shape_coords=${loc['SHAPE_COORDS'] ?? loc['shape_coords']}');

    // v10.10: the shared check (wf_geo_fence.dart); this screen keeps its 10 m GPS buffer on
    // rectangles / polygons, and a broken rectangle / polygon still counts as outside.
    if (shapeType == 'rectangle' && shapeCoords != null) {
      return WfGeoFence.inRectangle(userLat, userLng, shapeCoords, edgeBufferM: _geofenceBufferMeters) ?? false;
    } else if (shapeType == 'polygon' && shapeCoords != null) {
      final r = WfGeoFence.inPolygon(userLat, userLng, shapeCoords['coordinates'], edgeBufferM: _geofenceBufferMeters) ?? false;
      debugPrint('🔷 [Polygon Check] userLat=$userLat userLng=$userLng buffer=${_geofenceBufferMeters}m result=$r');
      return r;
    }

    return WfGeoFence.inCircle(userLat, userLng, geoLat, geoLng, geoRadius);
  }

  DateTime? _getRawScheduleDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'];
    if (raw == null || raw.toString().isEmpty) return null;
    return DateTime.tryParse(raw.toString());
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;



  /// v9.1: an honest empty state for the day / week / month on screen.
  String _emptyText() {
    String d(DateTime x) => AppDateFmt.shortDay(x); // UI (15 Oct): AppDateFmt
    if (_pickedDay != null && _selectedPeriod != 'Daily') {
      // 22 Oct (iPhone): the server gives a beat plan for today and earlier only
      final later = DateUtils.dateOnly(_pickedDay!).isAfter(DateUtils.dateOnly(_companyToday));
      return later ? 'No visits on ${d(_pickedDay!)}. Beat shops for that day show on the day itself.' : 'No visits on ${d(_pickedDay!)}';
    }
    return switch (_selectedPeriod) {
      'Weekly' => 'No visits in the week of ${d(_selectedFilterDate.subtract(Duration(days: _selectedFilterDate.weekday - 1)))}',
      'Monthly' => 'No visits in ${DateFormat('MMMM yyyy').format(_selectedFilterDate)}',
      _ => 'No visits today (${d(_companyToday)})',
    };
  }

  List<Map<String, dynamic>> _applyPeriodFilter(List<Map<String, dynamic>> items) =>
      filterSchedule(items, period: _selectedPeriod, reference: _selectedFilterDate, pickedDay: _pickedDay, today: _companyToday);

  // UI (15 Oct): the company's today (server clock + shift), not the phone date.
  DateTime get _companyToday => WfToday.lastCompanyToday ?? DateTime.now();

  Future<bool> _isUserClockedIn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getBool('isClockedIn') ?? false;
    } catch (e) {
      debugPrint('❌ [CLOCK CHECK] Error: $e');
      return false;
    }
  }

  void _showStatusSnackBar({
    required String title,
    String? subtitle,
    required IconData icon,
    required Color color,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!mounted) return;
    AppToast.show(
      subtitle ?? title,
      title: subtitle != null ? title : null,
      tone: AppToast.toneFrom(color: color, text: '$title ${subtitle ?? ''}'),
      duration: duration,
    );
  }

  // Phase 1 (17 Oct audit): one Start / Complete at a time per visit. Taken before the first
  // await and released in finally — before, a double tap sent two VISIT_START / two results.
  final Set<String> _visitBusy = <String>{};

  // Phase 1 (17 Oct audit): what the wait popup says while the GPS fix is taken.
  static const WfWaitText _gpsWait =
      WfWaitText('Checking your location…', 'Waiting for a GPS fix — stay where the sky is visible…');

  Future<void> _handleStartTap(Map<String, dynamic> loc) async {
    final key = _getScheduleNo(loc);
    if (!_visitBusy.add(key)) return;
    try {
      await _startVisit(loc);
    } finally {
      _visitBusy.remove(key);
    }
  }

  Future<void> _handleCompleteTap(Map<String, dynamic> loc) async {
    final key = _getScheduleNo(loc);
    if (!_visitBusy.add(key)) return;
    try {
      await _completeVisit(loc);
    } finally {
      _visitBusy.remove(key);
    }
  }

  Future<void> _startVisit(Map<String, dynamic> loc) async {
    final isClockedIn = await _isUserClockedIn();
    if (!isClockedIn) {
      _showStatusSnackBar(
        title: 'Not clocked in',
        subtitle: 'Please clock in first before starting a location.',
        icon: Icons.timer_off_rounded,
        color: AppColors.error,
      );
      return;
    }

    final name = _getLocationTitle(loc);
    final scheduleNo = _getScheduleNo(loc);
    final geoLat = _getGeoLat(loc);
    final geoLng = _getGeoLng(loc);
    final geoRadius = _getGeoRadius(loc);

    if (scheduleNo.isEmpty) {
      _showStatusSnackBar(
        title: 'Error',
        subtitle: 'Schedule No not found for this location.',
        icon: Icons.error_outline_rounded,
        color: AppColors.error,
      );
      return;
    }

    if (geoLat == null || geoLng == null || geoRadius == null) {
      _showStatusSnackBar(
        title: 'Location Not Configured',
        subtitle: 'No geo-fence boundary is set up for "$name". Please contact your administrator.',
        icon: Icons.location_off_rounded,
        color: AppColors.textSecondary,
      );
      return;
    }

    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever ||
        perm == LocationPermission.denied) {
      _showStatusSnackBar(
        title: 'Location permission required',
        subtitle: 'Please allow location access so we can verify you are on-site.',
        icon: Icons.location_disabled_rounded,
        color: AppColors.error,
      );
      return;
    }

    if (!await Geolocator.isLocationServiceEnabled()) {
      _showStatusSnackBar(
        title: 'Location Services Disabled',
        subtitle: 'Please turn on device location/GPS to continue.',
        icon: Icons.location_off_rounded,
        color: AppColors.error,
      );
      return;
    }

    // Phase 1 (17 Oct audit): a blocking wait instead of a 2-s toast, and the GPS fix has a time
    // limit (before, it could wait for ever with nothing on screen).
    if (!mounted) return;
    try {
      final pos = await WfWait.run(
        context,
        () async => Geolocator.getCurrentPosition(
          locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high),
        ).timeout(const Duration(seconds: 20)),
        what: _gpsWait,
      );

      final shapeType = _getShapeType(loc);
      final isInside = _isInsideGeofence(
        userLat: pos.latitude,
        userLng: pos.longitude,
        loc: loc,
        geoLat: geoLat,
        geoLng: geoLng,
        geoRadius: geoRadius,
      );

      if (isInside) {
        // v10.5: stored first with the time and place of the tap, then sent (outbox, sign-out)
        if (!mounted) return;
        // Phase 1 (17 Oct audit): the send is shown too.
        final success = await WfWait.run(
            context,
            () => WfVisitActions.record(
                type: 'start', visitId: scheduleNo, name: name, lat: pos.latitude, lng: pos.longitude),
            what: WfWait.sending);

        // v10.11 (run 1 SC8): refused for good (dropped from the queue) — say why, keep the status
        if (WfVisitActions.lastRefusedCode.isNotEmpty) {
          _showVisitRefused(name, WfVisitActions.lastRefusedCode);
        } else if (success) {
          _showStatusSnackBar(
            title: 'Started Successfully',
            subtitle: 'You have checked in at "$name" at ${AppDateFmt.time(DateTime.now())}.',
            icon: Icons.check_circle_rounded,
            color: AppColors.tealLight,
          );
          _updateLocationStatus(loc, 'Started');
          await _fetchLocationStatuses();
        } else {
          _showStatusSnackBar(
            title: 'Started (Offline)',
            subtitle: 'You have checked in at "$name". Your action will sync when online.',
            icon: Icons.cloud_off_rounded,
            color: AppColors.warning,
          );
          _updateLocationStatus(loc, 'Started');
        }
      } else {
        if (shapeType == 'rectangle' || shapeType == 'polygon') {
          _showStatusSnackBar(
            title: 'Outside Location Range',
            subtitle: 'You must be inside the marked boundary of "$name" to start.',
            icon: Icons.wrong_location_rounded,
            color: AppColors.error,
            duration: const Duration(seconds: 4),
          );
        } else {
          final distanceM = WfGeoFence.metres(
            pos.latitude, pos.longitude, geoLat, geoLng,
          );
          _showStatusSnackBar(
            title: 'Outside Location Range',
            subtitle: 'You must be within ${geoRadius.toStringAsFixed(0)} m of "$name" to start. '
                'You are currently ${distanceText(distanceM)} away.',   // v10.11 (run 1 SC11): km when far
            icon: Icons.wrong_location_rounded,
            color: AppColors.error,
            duration: const Duration(seconds: 4),
          );
        }
      }
    } on TimeoutException {
      // Phase 1 (17 Oct audit): no fix in 20 s — say so; nothing was recorded.
      _showStatusSnackBar(
        title: 'Location Unavailable',
        subtitle: 'No GPS fix after 20 seconds. Move to an open spot and tap Start again.',
        icon: Icons.gps_off_rounded,
        color: AppColors.error,
      );
    } catch (e) {
      _showStatusSnackBar(
        title: 'Location Unavailable',
        subtitle: 'Unable to get your current location. Please try again.',
        icon: Icons.gps_off_rounded,
        color: AppColors.error,
      );
    }
  }

  Future<void> _completeVisit(Map<String, dynamic> loc) async {
    final isClockedIn = await _isUserClockedIn();
    if (!isClockedIn) {
      _showStatusSnackBar(
        title: 'Not clocked in',
        subtitle: 'Please clock in first before completing a location.',
        icon: Icons.timer_off_rounded,
        color: AppColors.error,
      );
      return;
    }

    final name = _getLocationTitle(loc);
    final scheduleNo = _getScheduleNo(loc);

    if (scheduleNo.isEmpty) {
      _showStatusSnackBar(
        title: 'Error',
        subtitle: 'Schedule No not found for this location.',
        icon: Icons.error_outline_rounded,
        color: AppColors.error,
      );
      return;
    }

    // v7: the employee gives the visit's result (done / not done / rescheduled,
    // reason, notes, photos); it goes to our server with the completion.
    if (!mounted) return;
    // v10.11 (run 1 SC8): a past visit is reported not done / rescheduled; Done only on its day
    final rel = visitDayRelation(_getRawScheduleDate(loc), _companyToday);
    if (rel > 0) {
      _showVisitRefused(name, 'VISIT_NOT_YET');
      return;
    }
    final result = await showVisitResultSheet(context, name, allowDone: rel == 0);
    if (result == null) return;

    final action = <String, dynamic>{...result};
    // v10.5: stored first (time + position of the tap, photos as files, one result ref and one
    // ref per photo), then sent — a retry never uploads the photos or the result twice
    double? cLat, cLng;
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && DateTime.now().difference(last.timestamp).inMinutes <= 5) {
        cLat = last.latitude;
        cLng = last.longitude;
      }
    } catch (_) {}
    if (!mounted) return;
    // Phase 1 (17 Oct audit): photos are stored and the result sent behind a visible wait.
    final success = await WfWait.run(
        context,
        () => WfVisitActions.record(
            type: 'complete', visitId: scheduleNo, name: name, result: result, lat: cLat, lng: cLng),
        what: WfWait.saving);

    // v10.11 (run 1 SC8): 409 VISIT_NOT_YET / VISIT_DAY_PASSED / VISIT_CANCELLED are final
    if (WfVisitActions.lastRefusedCode.isNotEmpty) {
      _showVisitRefused(name, WfVisitActions.lastRefusedCode);
      await _fetchLocationStatuses();
      return;
    }
    if (success) {
      _showStatusSnackBar(
        title: 'Completed Successfully',
        subtitle: 'You have completed your visit to "$name" at ${AppDateFmt.time(DateTime.now())}.',
        icon: Icons.check_circle_rounded,
        color: AppColors.tealLight,
      );

      _updateLocationStatus(loc, action['outcome'] == null || action['outcome'] == 'done' ? 'Completed' : kVisitOutcomes['${action['outcome']}']!);
      await _fetchLocationStatuses();

      debugPrint('✅ [COMPLETE] Location completed successfully: $scheduleNo');

    } else {
      _showStatusSnackBar(
        title: 'Completed (Offline)',
        subtitle: 'Your completion of "$name" will sync when online.',
        icon: Icons.cloud_off_rounded,
        color: AppColors.warning,
      );
      _updateLocationStatus(loc, action['outcome'] == null || action['outcome'] == 'done' ? 'Completed' : kVisitOutcomes['${action['outcome']}']!);
      if (mounted) {
        setState(() {
          _locations = List.from(_locations);
        });
      }
      debugPrint('💾 [COMPLETE] Saved offline: $scheduleNo');
    }
  }

  /// v10.11 (run 1 SC8): the server refused the visit action for good — in plain words.
  void _showVisitRefused(String name, String code) {
    _showStatusSnackBar(
      title: 'Not saved',
      subtitle: visitRefusalText(code) ?? 'The server did not accept this for "$name" ($code).',
      icon: Icons.event_busy_rounded,
      color: AppColors.error,
      duration: const Duration(seconds: 5),
    );
  }

  void _updateLocationStatus(Map<String, dynamic> loc, String newStatus) {
    final scheduleNo = _getScheduleNo(loc);
    _savedStatus[scheduleNo] = newStatus;
    unawaited(WfVisitActions.setStatus(scheduleNo, newStatus));
    if (!mounted) return;
    setState(() {
      // 26 Oct (stale-data audit): the server's last status no longer hides the tap just made
      if (_statusCache.containsKey(scheduleNo)) _statusCache[scheduleNo] = {'label': newStatus, 'updated_at': ''};
      final index = _locations.indexWhere(
            (item) => _getScheduleNo(item) == scheduleNo,
      );
      if (index != -1) {
        final updatedLoc = Map<String, dynamic>.from(_locations[index]);
        updatedLoc['_local_status'] = newStatus;
        _locations[index] = updatedLoc;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ));

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppColors.surface,
      drawer: const AppDrawer(),   // v10.10: the menu button did nothing on this tab
      appBar: Navbar(
        title: 'Schedule',
        eyebrow: 'Field operations',
        subtitle: 'Your assigned sites and routes',
        userName: _empName,
        userInitials: _empInitials,
        lastSync: 'Just now',
        scaffoldKey: _scaffoldKey,
      ),
      body: Column(
        children: [
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _buildPeriodTabs(),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _buildViewToggle(),
          ),
          const SizedBox(height: 16),
          // v10.11 (run 1 SC2): the calendar scrolls with the route list (header), as on Locations
          Expanded(
            child: _routesActive
                ? ScheduleScreen(
              showAppBar: false,
              header: _listHeader(),
              periodFilter: _selectedPeriod,
              referenceDate: _selectedFilterDate,
              pickedDay: _pickedDay,   // v9.1: a tapped day filters routes too
              onRoutesLoaded: (routes) {
                if (mounted) setState(() => _routesForCalendar = routes);
              },
            )
                : _buildLocationsList(),
          ),
        ],
      ),
      bottomNavigationBar: AppBottomNavBar(
        currentIndex: widget.currentIndex,
        chatBadgeCount: widget.chatBadgeCount,
        // prod ERR-RC9EQR (iPhone, 30 Oct): a second quick tap reached this screen after it closed —
        // Navigator.of on a gone context crashed. Once closing, taps are ignored.
        onTap: (i) {
          if (!mounted) return;
          Navigator.of(context).maybePop();
          widget.onNavTap(i);
        },
      ),
    );
  }

  Widget _buildPeriodTabs() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: Row(
        children: _periodTabs.map((tab) {
          final isActive = tab == _selectedPeriod;
          return Expanded(
            child: GestureDetector(
              onTap: () => setState(() { _selectedPeriod = tab; _pickedDay = null; }),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  gradient: isActive
                      ? const LinearGradient(
                          colors: [AppColors.bannerStart, AppColors.bannerEnd],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        )
                      : null,
                  color: isActive ? null : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                alignment: Alignment.center,
                child: Text(
                  tab,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: isActive ? AppColors.textOnDark : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildViewToggle() {
    return Row(
      children: [
        Expanded(
          child: _ToggleButton(
            icon: Icons.location_on_rounded,
            label: 'Locations',
            active: !_routesActive,
            onTap: () => setState(() => _routesActive = false),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _ToggleButton(
            icon: Icons.alt_route_rounded,
            label: 'Routes',
            active: _routesActive,
            onTap: () => setState(() => _routesActive = true),
          ),
        ),
      ],
    );
  }

  DateTime? _getRawRouteDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ??
        r['ROUTE_DATE'] ?? r['route_date'] ??
        r['DATE'] ?? r['date'];
    if (raw == null || raw.toString().isEmpty) return null;
    return DateTime.tryParse(raw.toString());
  }

  // v10.11 (run 1 SC1): no fixed height — every week of the month is shown (the last
  // row, 25–31 Oct, was cut off by a 260 px box); the calendar scrolls with the list.
  Widget _buildCalendarPicker() {
    final markedDates = <DateTime>{};
    for (final loc in _allRows) {
      final d = _getRawScheduleDate(loc);
      if (d != null) markedDates.add(DateTime(d.year, d.month, d.day));
    }
    for (final r in _routesForCalendar) {
      final d = _getRawRouteDate(r);
      if (d != null) markedDates.add(DateTime(d.year, d.month, d.day));
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: _MiniCalendar(
        reference: _selectedFilterDate,
        pickedDay: _pickedDay,
        weekMode: _selectedPeriod == 'Weekly',   // v10.11 (run 1 SC6): Weekly shows one week
        markedDates: markedDates,
        onDateSelected: (date) => setState(() {
          _selectedFilterDate = date;
          // tapping the picked day again shows the whole week / month again
          _pickedDay = (_pickedDay != null && _isSameDay(_pickedDay!, date)) ? null : date;
          if (_pickedDay != null && !_beatDays.containsKey(WfFieldOps.day(_pickedDay!))) _fetchBeatDay(_pickedDay);
        }),
        // the arrows move the week / month the list shows, not only the grid
        onReferenceChanged: (date) => setState(() {
          _selectedFilterDate = date;
          _pickedDay = null;
        }),
      ),
    );
  }

  /// v7.1: the calendar (weekly / monthly) scrolls with the list, and a chip shows the tapped day.
  Widget _listHeader() {
    if (_selectedPeriod != 'Weekly' && _selectedPeriod != 'Monthly') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 4, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _buildCalendarPicker(),
        if (_pickedDay != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: InputChip(
              label: Text('Showing ${scheduleDayText(_pickedDay!.toIso8601String())} only'),
              onDeleted: () => setState(() => _pickedDay = null),
            ),
          ),
      ]),
    );
  }

  /// v9.2: "GPS View" opens the place on a map; hidden when the visit has no coordinates.
  VoidCallback? _gpsTapOf(Map<String, dynamic> loc) {
    final lat = double.tryParse('${loc['lat_in'] ?? ''}'), lng = double.tryParse('${loc['lng_in'] ?? ''}');
    if (lat == null || lng == null || (lat == 0 && lng == 0)) return null;
    // v10.5: no Google link — a map app (geo:) or OpenStreetMap
    return () async {
      final label = _getLocationTitle(loc);
      if (!await launchUrl(WfGeo.mapLink(lat, lng, label), mode: LaunchMode.externalApplication)) {
        await launchUrl(WfGeo.osmLink(lat, lng), mode: LaunchMode.externalApplication);
      }
    };
  }

  Future<void> _refreshList() async {
    await _fetchLocations();
    await _fetchBeatDay(null);
    if (_pickedDay != null) await _fetchBeatDay(_pickedDay);
    await _fetchLocationStatuses();
  }

  /// Loading / error / empty states under the calendar, pull-to-refresh everywhere.
  Widget _scrollWrap(Widget child) => RefreshIndicator(
        color: _teal,
        onRefresh: _refreshList,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 0, 16, 24),
          children: [_listHeader(), const SizedBox(height: 32), child],
        ),
      );

  Widget _buildLocationsList() {
    if (_isLoadingLocations) {
      return _scrollWrap(Center(
        child: CircularProgressIndicator(
          color: _teal,
          strokeWidth: 3,
        ),
      ));
    }

    // UI (15 Oct): shared AppEmptyState for error / empty.
    // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
    final all = _allRows;   // Owner (21 Oct, Pixel): visits + the beat plan's shops
    if (_locationsNotLoaded && all.isEmpty) {
      return _scrollWrap(AppNoDataYet(what: 'your visits', onRefresh: _loadEmployeeAndFetchLocations));
    }

    if (all.isEmpty) {
      return _scrollWrap(AppEmptyState(icon: Icons.location_off_outlined, title: 'Nothing scheduled', message: _emptyText()));
    }

    // v9.1: Locations shows location visits; route visits are listed under Routes
    final filtered = _applyPeriodFilter(all.where((r) => r['target'] != 'route').toList());

    if (filtered.isEmpty) {
      return _scrollWrap(AppEmptyState(icon: Icons.event_busy_rounded, title: 'Nothing scheduled', message: _emptyText()));
    }

    return RefreshIndicator(
      color: _teal,
      onRefresh: _refreshList,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 0, 16, 24),
        itemCount: filtered.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) return _listHeader();   // v7.1: calendar scrolls with the list
          final index = i - 1;
          if (index == filtered.length) {
            return const Padding(
              padding: EdgeInsets.only(top: 2),
              child: _PageIndicator(),
            );
          }

          final loc = filtered[index];
          final scheduleNo = _getScheduleNo(loc);

          // ✅ Get status from cache using SCHEDULE_NO
          final isBeat = loc['target'] == 'beat';
          String status = 'Pending';
          if (isBeat) {
            status = loc['_beat_visited'] == true ? 'Completed' : 'Pending';   // Owner (21 Oct, Pixel): from the beat plan
          } else if (_statusCache.containsKey(scheduleNo)) {
            status = _statusCache[scheduleNo]!['label'] ?? 'Pending';   // Audit (15 Oct): the server's status
          } else {
            // ✅ Fallback to local status
            status = loc['_local_status'] ?? _savedStatus[_getScheduleNo(loc)] ?? 'Pending';
          }

          // v10.11 (run 1 SC8): still pending on a past day → "Missed"
          status = visitStatusForDisplay(status, _getRawScheduleDate(loc), _companyToday);
          final isStarted = status.toLowerCase() == 'started';
          final isCompleted = status.toLowerCase() == 'completed';
          final isApproved = status.toLowerCase() == 'approved';

          // v10.11 (run 1 SC8): Start / Done only on the visit's day; a past visit not yet
          // reported can still be given a result (Not done / Rescheduled only); a future day: nothing
          final dayRel = visitDayRelation(_getRawScheduleDate(loc), _companyToday);
          final reported = isCompleted || isApproved || kVisitOutcomes.values.contains(status) || status.toLowerCase() == 'cancelled';
          // Owner (21 Oct, Pixel): a beat shop is visited through Field Ops → Log visit, not here
          final showStart = !isBeat && dayRel == 0 && !isStarted && !reported;
          final showComplete = !isBeat && !reported && (dayRel == 0 ? isStarted : dayRel < 0);

          // Approved timeline rail: status node + connector beside each site card
          final Color nodeColor = isCompleted
              ? AppColors.greenDot
              : (isStarted ? AppColors.tealLighter : AppColors.textMuted);
          final bool isLast = index == filtered.length - 1;
          // v9.1: a list item has no height limit, so a Row with "stretch" could not be laid
          // out — in a release build every visit card was drawn as nothing (the bug in the
          // screenshot: dots on the calendar, no list). IntrinsicHeight gives the row the card's height.
          // The rail runs the full row height (card + gap), so the nodes stay joined
          // and each node sits level with its card's date pill.
          return IntrinsicHeight(child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 26,
                  child: Column(
                    children: [
                      const SizedBox(height: 24),
                      Container(
                        width: 16,
                        height: 16,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (isCompleted || isStarted) ? nodeColor : AppColors.cardBg,
                          border: Border.all(color: nodeColor, width: 2.5),
                          boxShadow: [BoxShadow(color: nodeColor.withOpacity(0.25), blurRadius: 6)],
                        ),
                      ),
                      if (!isLast)
                        Expanded(
                          child: Container(
                            width: 2,
                            decoration: BoxDecoration(
                              color: AppColors.border,
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _LocationCard(
              date: _getScheduleDate(loc),
              status: status,
              title: _getLocationTitle(loc),
              time: _getLocationTimeRange(loc),
              scheduleId: (loc['schedule_code'] ?? '').toString(),  // v9.2: the code (SCH-0005), never the internal id
              onGpsTap: _gpsTapOf(loc),
              notes: [ (loc['title'] ?? '').toString().trim(), _getLocationNotes(loc) ].where((t) => t.isNotEmpty).join(' · '), // v7.1: schedule title under the place
              showStart: showStart,
              showComplete: showComplete,
              onStartTap: showStart ? () => _handleStartTap(loc) : null,
              onCompleteTap: showComplete ? () => _handleCompleteTap(loc) : null,
                  ),
                  ),
                ),
              ],
            ));
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Toggle Button
// ─────────────────────────────────────────────────────────────────────────────
class _ToggleButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ToggleButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
          gradient: active
              ? const LinearGradient(
            colors: [AppColors.bannerStart, AppColors.bannerEnd],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          )
              : null,
          color: active ? null : AppColors.cardBg,
          borderRadius: BorderRadius.circular(999),
          border: active ? null : Border.all(color: AppColors.divider),
          boxShadow: active
              ? [
            BoxShadow(
              color: AppColors.bannerEnd.withOpacity(0.30),
              blurRadius: 12,
              spreadRadius: -4,
              offset: const Offset(0, 6),
            ),
          ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 18,
              color: active ? AppColors.textOnDark : AppColors.textSecondary,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: active ? AppColors.textOnDark : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Location Card with Schedule Number, Start and Complete buttons
// ─────────────────────────────────────────────────────────────────────────────
class _LocationCard extends StatelessWidget {
  final String date;
  final String status;
  final String title;
  final String time;
  final String scheduleId;
  final VoidCallback? onGpsTap;   // v9.2: null = no coordinates, the button is hidden
  final String notes; // <- new
  final bool showStart;
  final bool showComplete;
  final VoidCallback? onStartTap;
  final VoidCallback? onCompleteTap;

  const _LocationCard({
    required this.date,
    required this.status,
    required this.title,
    required this.time,
    required this.scheduleId,
    this.onGpsTap,
    required this.notes, // <- new
    required this.showStart,
    required this.showComplete,
    this.onStartTap,
    this.onCompleteTap,
  });


  @override
  Widget build(BuildContext context) {
    final statusLower = status.toLowerCase();

    Color statusBg;
    Color statusFg;
    String statusLabel;

    switch (statusLower) {
      case 'approved':
        statusBg = AppColors.successBg;
        statusFg = AppColors.tealLight;
        statusLabel = 'Approved';
        break;
      case 'started':
        statusBg = AppColors.warningBg;
        statusFg = AppColors.warning;
        statusLabel = 'Started';
        break;
      case 'completed':
        statusBg = AppColors.successBg;
        statusFg = AppColors.tealLight;
        statusLabel = 'Completed';
        break;
      case 'pending':
        statusBg = AppColors.warningBg;
        statusFg = AppColors.warning;
        statusLabel = 'Pending';
        break;
      case 'missed':
        statusBg = AppColors.errorBg;
        statusFg = AppColors.error;
        statusLabel = 'Missed';
        break;
      case 'rejected':
        statusBg = AppColors.errorBg;
        statusFg = AppColors.error;
        statusLabel = 'Rejected';
        break;
      case 'cancelled':
        statusBg = AppColors.errorBg;
        statusFg = AppColors.error;
        statusLabel = 'Cancelled';
        break;
      default:
        statusBg = AppColors.surface;
        statusFg = AppColors.textSecondary;
        statusLabel = status;
    }

    return Container(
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
          // v9.2: date and status share the row without overflowing at 360 dp
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
              // owner (17 Oct): no Spacer — it took half the free room and cut the date ("Fri 16 …")
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: statusBg,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  statusLabel,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: statusFg,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppColors.primary.withOpacity(0.2),
                width: 0.5,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.receipt_long_rounded,
                  size: 14,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 6),
                Flexible(child: Text(
                  scheduleId.isEmpty ? 'Planned visit' : scheduleId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                )),
              ],
            ),
          ),

          const SizedBox(height: 8),

          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),

          // ---------- NEW: display notes if present ----------
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 6),
            // Labelled with an icon so a short value (e.g. "5") doesn't sit alone.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(Icons.notes_rounded, size: 14, color: AppColors.textMuted),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    notes,
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],

          const SizedBox(height: 6),

          Row(
            children: [
              Icon(Icons.access_time_rounded,
                  size: 14, color: AppColors.textMuted),
              const SizedBox(width: 5),
              Expanded(child: Text(
                time,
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
          const SizedBox(height: 12),

          // v9.2: Wrap — the buttons go to a second line on a narrow phone instead of overflowing
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (onGpsTap != null)
                _PillButton(
                  icon: Icons.map_rounded,
                  label: 'GPS View',
                  filled: true,
                  onTap: onGpsTap,
                ),
              if (showStart)
                _PillButton(
                  icon: Icons.play_arrow_rounded,
                  label: 'Start',
                  filled: false,
                  onTap: onStartTap,
                ),
              if (showComplete)
                _PillButton(
                  icon: Icons.check_circle_rounded,
                  label: 'Complete',
                  filled: false,
                  onTap: onCompleteTap,
                  iconColor: AppColors.tealLight,
                  textColor: AppColors.tealLight,
                  bgColor: AppColors.successBg,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Pill Button
// ─────────────────────────────────────────────────────────────────────────────
class _PillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool filled;
  final VoidCallback? onTap;
  final Color? iconColor;
  final Color? textColor;
  final Color? bgColor;

  const _PillButton({
    required this.icon,
    required this.label,
    required this.filled,
    this.onTap,
    this.iconColor,
    this.textColor,
    this.bgColor,
  });

  @override
  Widget build(BuildContext context) {
    final isStart = label == 'Start';
    final isComplete = label == 'Complete';

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          gradient: filled
              ? const LinearGradient(
            colors: [AppColors.bannerStart, AppColors.bannerEnd],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          )
              : null,
          color: filled
              ? null
              : (bgColor ?? (isStart
              ? AppColors.primary.withOpacity(0.10)
              : (isComplete
              ? AppColors.successBg
              : AppColors.primary.withOpacity(0.10)))),
          borderRadius: BorderRadius.circular(999),
          boxShadow: filled
              ? [
            BoxShadow(
              color: AppColors.bannerEnd.withOpacity(0.30),
              blurRadius: 12,
              spreadRadius: -4,
              offset: const Offset(0, 6),
            ),
          ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: filled
                  ? AppColors.textOnDark
                  : (iconColor ?? (isStart
                  ? AppColors.primary
                  : (isComplete
                  ? AppColors.tealLight
                  : AppColors.primary))),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: filled
                    ? AppColors.textOnDark
                    : (textColor ?? (isStart
                    ? AppColors.primary
                    : (isComplete
                    ? AppColors.tealLight
                    : AppColors.primary))),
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
// Page Indicator
// ─────────────────────────────────────────────────────────────────────────────
class _PageIndicator extends StatelessWidget {
  const _PageIndicator();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 24,
            height: 6,
            decoration: BoxDecoration(
              color: AppColors.tealLight,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: AppColors.border,
              shape: BoxShape.circle,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Mini Calendar
// ─────────────────────────────────────────────────────────────────────────────
class _MiniCalendar extends StatelessWidget {
  /// The week (weekMode) or month the list shows.
  final DateTime reference;
  /// The tapped day filtering the list (highlighted); null = whole week / month.
  final DateTime? pickedDay;
  final bool weekMode;
  final Set<DateTime> markedDates;
  final ValueChanged<DateTime> onDateSelected;
  final ValueChanged<DateTime> onReferenceChanged;

  const _MiniCalendar({
    required this.reference,
    required this.pickedDay,
    required this.weekMode,
    required this.markedDates,
    required this.onDateSelected,
    required this.onReferenceChanged,
  });

  static Color get _teal => AppColors.tealLight;
  static const _weekdayLabels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];   // Monday first, like the Weekly filter

  bool _isSameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  bool _hasEvent(DateTime day) => markedDates.any((d) => _isSameDay(d, day));

  void _move(int dir) {
    if (weekMode) {
      onReferenceChanged(DateTime(reference.year, reference.month, reference.day + 7 * dir));
    } else {
      final m = DateTime(reference.year, reference.month + dir, 1);
      final now = WfToday.lastCompanyToday ?? DateTime.now(); // UI (15 Oct): company today
      onReferenceChanged(m.year == now.year && m.month == now.month ? DateTime(now.year, now.month, now.day) : m);
    }
  }

  String get _title {
    if (!weekMode) return DateFormat('MMMM yyyy').format(reference);
    final days = weekDaysOf(reference);
    final a = days.first, b = days.last;
    return a.month == b.month
        ? '${a.day} – ${AppDateFmt.date(b)}'
        : '${DateFormat('dd MMM').format(a)} – ${AppDateFmt.date(b)}';
  }

  @override
  Widget build(BuildContext context) {
    final rows = weekMode ? [weekDaysOf(reference).cast<DateTime?>()] : monthGrid(reference);
    final today = WfToday.lastCompanyToday ?? DateTime.now(); // UI (15 Oct): company today

    Widget cell(DateTime? day) {
      if (day == null) return const Expanded(child: SizedBox(height: 40));
      final isSelected = pickedDay != null && _isSameDay(day, pickedDay!);
      final isToday = _isSameDay(day, today);
      final hasEvent = _hasEvent(day);
      final outside = weekMode && day.month != reference.month;
      return Expanded(
        child: Semantics(
          button: true,
          selected: isSelected,
          label: DateFormat('EEEE dd MMMM').format(day),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onDateSelected(day),
            child: Container(
              height: 40,
              margin: const EdgeInsets.symmetric(vertical: 2, horizontal: 1),
              decoration: BoxDecoration(
                gradient: isSelected
                    ? const LinearGradient(colors: [AppColors.bannerStart, AppColors.bannerEnd], begin: Alignment.topLeft, end: Alignment.bottomRight)
                    : null,
                color: (!isSelected && isToday) ? AppColors.tealDarkLt : null,
                shape: BoxShape.circle,
              ),
              child: Stack(alignment: Alignment.center, children: [
                MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: Text(
                    '${day.day}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                      color: isSelected ? AppColors.textOnDark : (isToday ? _teal : outside ? AppColors.textMuted : AppColors.textPrimary),
                    ),
                  ),
                ),
                if (hasEvent)
                  Positioned(
                    bottom: 3,
                    child: Container(
                      width: 5, height: 5,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: isSelected ? AppColors.textOnDark : _teal),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: () => _move(-1),
                tooltip: weekMode ? 'Previous week' : 'Previous month',
                icon: const Icon(Icons.chevron_left_rounded),
                color: _teal,
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              ),
              Expanded(
                child: Center(
                  child: Text(
                    _title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: AppColors.textPrimary),
                  ),
                ),
              ),
              IconButton(
                onPressed: () => _move(1),
                tooltip: weekMode ? 'Next week' : 'Next month',
                icon: const Icon(Icons.chevron_right_rounded),
                color: _teal,
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: _weekdayLabels
                .map((d) => Expanded(
                      child: Center(
                        child: Text(d, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textMuted)),
                      ),
                    ))
                .toList(),
          ),
          const SizedBox(height: 2),
          for (final row in rows) Row(children: [for (final d in row) cell(d)]),
        ],
      ),
    );
  }
}
