import 'dart:async';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
// schedule_hub_screen.dart
import '../Services/wf_api.dart';
import '../Services/wf_visit_actions.dart';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
import '../AppColors.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'HomeScreenComponents/navbar.dart';
import 'schedule_screen.dart';
import 'SelfService/visit_result_sheet.dart';
import 'schedule_filter.dart';
import '../Services/wf_server.dart';

import '../ui/app_toast.dart';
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

class _ScheduleHubScreenState extends State<ScheduleHubScreen> {
  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;
  static Color get _pillBg => AppColors.warningBg;

  // ✅ GPS-accuracy tolerance for rectangle/polygon geofence checks (meters)
  static const double _geofenceBufferMeters = 10.0;

  static const _periodTabs = ['Daily', 'Weekly', 'Monthly'];
  String _selectedPeriod = 'Daily';
  DateTime? _pickedDay;   // v7.1: the day tapped on the calendar (null = whole week / month)
  DateTime _selectedFilterDate = DateTime.now();

  List<Map<String, dynamic>> _routesForCalendar = [];
  bool _routesActive = false;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  String _empName = 'Employee';
  String _empInitials = '??';

  List<Map<String, dynamic>> _locations = [];
  bool _isLoadingLocations = true;
  String? _locationsError;

  String _empId = '';
  String _companyCode = '';


  static const String _STATUS_GET_API =
      '${WfServer.mobile}/config';

  // Cache for location statuses - key is SCHEDULE_NO (e.g., "SCH-000021")
  final Map<String, Map<String, String>> _statusCache = {};

  /// v10.5 (audit 13/14): today's statuses kept on the phone per visit id (WfVisitActions) —
  /// a refresh no longer puts a started / completed visit back to "Pending".
  Map<String, String> _savedStatus = {};

  @override
  void initState() {
    super.initState();
    _loadEmployeeAndFetchLocations();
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
    setState(() {
      _empName = name;
      _empInitials = _getInitials(name);
    });

    debugPrint('📍 [ScheduleHubScreen] empId: "$_empId"');
    debugPrint('📍 [ScheduleHubScreen] companyCode: "$_companyCode"');

    _savedStatus = await WfVisitActions.statuses();
    await _fetchLocations();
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

  Future<void> _fetchLocationStatuses() async {
    try {
      final uri = Uri.parse(_STATUS_GET_API).replace(queryParameters: {
        'emp_id': _empId,
        'company_code': _companyCode,
      });

      debugPrint('📊 [STATUS] Fetching: $uri');

      final response = await WfApi.legacyGet('visit_status', 
        uri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));

      debugPrint('📊 [STATUS] Status: ${response.statusCode}');
      debugPrint('📊 [STATUS] Body: ${response.body}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);

        List<dynamic> items = [];
        if (decoded is List) {
          items = decoded;
        } else if (decoded is Map && decoded.containsKey('items')) {
          items = decoded['items'] as List<dynamic>;
        }

        _statusCache.clear();

        for (final item in items) {
          // ✅ Use SCHEDULE_NO from STATUS API
          final scheduleNo = item['schedule_no']?.toString() ?? '';
          if (scheduleNo.isEmpty) continue;

          final completeAction = item['complete_action']?.toString() ?? '';
          final startAction = item['start_action']?.toString() ?? '';

          if (completeAction == 'COMPLETED' || completeAction == 'Y') {
            _statusCache[scheduleNo] = {
              'start_action': startAction,
              'start_action_time': item['start_action_time']?.toString() ?? '',
              'complete_action': 'COMPLETED',
              'complete_action_time': item['complete_action_time']?.toString() ?? '',
            };
            debugPrint('📊 [STATUS] ✅ COMPLETED for SCHEDULE_NO: $scheduleNo');
          } else if (!_statusCache.containsKey(scheduleNo)) {
            _statusCache[scheduleNo] = {
              'start_action': startAction,
              'start_action_time': item['start_action_time']?.toString() ?? '',
              'complete_action': completeAction,
              'complete_action_time': item['complete_action_time']?.toString() ?? '',
            };
            debugPrint('📊 [STATUS] ⏳ Status for SCHEDULE_NO: $scheduleNo');
          }
        }

        debugPrint('📊 [STATUS] Loaded ${_statusCache.length} status records');

        if (mounted) {
          setState(() {});
        }
      }
    } catch (e) {
      debugPrint('❌ [STATUS] Fetch error: $e');
    }
  }

  Future<void> _fetchLocations() async {
    setState(() {
      _isLoadingLocations = true;
      _locationsError = null;
    });

    // v7.1: always a fresh /config when the list loads (screen open, pull-to-refresh,
    // calendar refresh) so a visit planned in the portal shows at once; the cached
    // copy is used only when offline. No emp_id gate (the token identifies the employee).
    await WfConfig.load(force: true);

    try {
      final uri = Uri.parse(
        '${WfServer.mobile}/config',
      ).replace(queryParameters: {
        'emp_id': _empId,
        'company_code': _companyCode,
      });

      debugPrint('📍 [ScheduleHubScreen] Fetching: $uri');

      final response = await WfApi.legacyGet('visits', 
        uri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));

      debugPrint('📍 [ScheduleHubScreen] Status: ${response.statusCode}');
      debugPrint('📍 [ScheduleHubScreen] Body: ${response.body}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);

        List<dynamic> items = [];
        if (decoded is List) {
          items = decoded;
        } else if (decoded is Map && decoded.containsKey('items')) {
          items = decoded['items'] as List<dynamic>;
        }

        setState(() {
          _locations = items.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          _isLoadingLocations = false;
        });

        debugPrint('📍 [ScheduleHubScreen] Loaded ${_locations.length} locations');
      } else {
        setState(() {
          _locationsError = 'Server error: ${response.statusCode}';
          _isLoadingLocations = false;
        });
      }
    } catch (e) {
      debugPrint('❌ [ScheduleHubScreen] Fetch error: $e');
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _locationsError = 'Failed to load locations.\nCheck your connection and try again.';
        _isLoadingLocations = false;
      });
    }
  }

  String _getScheduleDate(Map<String, dynamic> r) {
    final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ?? '';
    if (raw.toString().isEmpty) return '—';
    final s = raw.toString();
    if (s.contains('T')) {
      return s.substring(0, 10);
    }
    return s.length >= 10 ? s.substring(0, 10) : s;
  }

  String _getLocationTimeRange(Map<String, dynamic> r) {
    final start = r['START_TIME'] ?? r['start_time'] ?? '';
    final end = r['END_TIME'] ?? r['end_time'] ?? '';
    if (start.toString().isEmpty && end.toString().isEmpty) return '';
    return '${start.toString()} - ${end.toString()}';
  }

  String _getLocationTitle(Map<String, dynamic> r) =>
      (r['LOCATION_NAME'] ?? r['location_name'] ??
          r['BUILDING_OFFICE'] ?? r['building_office'] ?? 'Location').toString();

  String _getLocationStatus(Map<String, dynamic> r) {
    final scheduleNo = _getScheduleNo(r);

    // ✅ Check cache using SCHEDULE_NO
    if (_statusCache.containsKey(scheduleNo)) {
      final statusData = _statusCache[scheduleNo]!;
      final completeAction = statusData['complete_action'] ?? '';
      final startAction = statusData['start_action'] ?? '';

      if (completeAction == 'COMPLETED' || completeAction == 'Y') {
        return 'Completed';
      } else if (startAction == 'STARTED' || startAction == 'Y') {
        return 'Started';
      }
    }

    // Fallback: check local status
    final actionStatus = r['_local_status'] ?? _savedStatus[_getScheduleNo(r)];
    if (actionStatus != null) {
      return actionStatus.toString();
    }

    return 'Pending';
  }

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

  Map<String, dynamic>? _getShapeCoords(Map<String, dynamic> r) {
    final raw = r['SHAPE_COORDS'] ?? r['shape_coords'];
    if (raw == null) return null;
    try {
      if (raw is String) {
        if (raw.trim().isEmpty) return null;
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
        return null;
      } else if (raw is Map) {
        return Map<String, dynamic>.from(raw);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  bool _isPointInRectangle(double lat, double lng, Map<String, dynamic> coords) {
    try {
      final ne = coords['ne'] as Map;
      final sw = coords['sw'] as Map;
      final neLat = _toDouble(ne['lat']);
      final neLng = _toDouble(ne['lng']);
      final swLat = _toDouble(sw['lat']);
      final swLng = _toDouble(sw['lng']);
      if (neLat == null || neLng == null || swLat == null || swLng == null) {
        return false;
      }
      final minLat = swLat < neLat ? swLat : neLat;
      final maxLat = swLat < neLat ? neLat : swLat;
      final minLng = swLng < neLng ? swLng : neLng;
      final maxLng = swLng < neLng ? neLng : swLng;

      // ✅ Expand bounds slightly to tolerate normal GPS accuracy noise
      final centerLat = (minLat + maxLat) / 2;
      final latBufferDeg = _geofenceBufferMeters / 111320.0;
      final lngBufferDeg = _geofenceBufferMeters /
          (111320.0 * math.cos(centerLat * math.pi / 180.0));

      return lat >= (minLat - latBufferDeg) &&
          lat <= (maxLat + latBufferDeg) &&
          lng >= (minLng - lngBufferDeg) &&
          lng <= (maxLng + lngBufferDeg);
    } catch (_) {
      return false;
    }
  }

  /// Distance in meters from point to a line segment, using a flat-plane
  /// approximation (accurate enough for short geofence-scale distances).
  double _pointToSegmentDistanceMeters(
      double lat,
      double lng,
      double lat1,
      double lng1,
      double lat2,
      double lng2,
      double refLat,
      ) {
    final mLat = 111320.0;
    final mLng = 111320.0 * math.cos(refLat * math.pi / 180.0);

    final px = (lng - lng1) * mLng;
    final py = (lat - lat1) * mLat;
    final dx = (lng2 - lng1) * mLng;
    final dy = (lat2 - lat1) * mLat;

    final lenSq = dx * dx + dy * dy;
    double t = lenSq == 0 ? 0 : ((px * dx + py * dy) / lenSq);
    t = t.clamp(0.0, 1.0);

    final ddx = px - (dx * t);
    final ddy = py - (dy * t);
    return math.sqrt(ddx * ddx + ddy * ddy);
  }

  bool _isPointInPolygon(double lat, double lng, Map<String, dynamic> coords) {
    try {
      final List pts = coords['coordinates'] as List;
      final List<List<double>> poly = [];
      for (final p in pts) {
        final m = p as Map;
        final plat = _toDouble(m['lat']);
        final plng = _toDouble(m['lng']);
        if (plat == null || plng == null) return false;
        poly.add([plat, plng]);
      }
      if (poly.length < 3) return false;

      bool inside = false;
      int j = poly.length - 1;
      for (int i = 0; i < poly.length; i++) {
        final yi = poly[i][0]; // lat
        final xi = poly[i][1]; // lng
        final yj = poly[j][0];
        final xj = poly[j][1];
        final intersect = ((yi > lat) != (yj > lat)) &&
            (lng < (xj - xi) * (lat - yi) / (yj - yi) + xi);
        if (intersect) inside = !inside;
        j = i;
      }

      if (inside) {
        debugPrint('🔷 [Polygon Check] userLat=$lat userLng=$lng result=true (inside)');
        return true;
      }

      // ✅ Just outside? Check distance to nearest polygon edge — if within
      // the GPS-accuracy buffer, still treat as inside.
      final refLat = poly[0][0];
      double minEdgeDist = double.infinity;
      int k = poly.length - 1;
      for (int i = 0; i < poly.length; i++) {
        final d = _pointToSegmentDistanceMeters(
          lat, lng, poly[k][0], poly[k][1], poly[i][0], poly[i][1], refLat,
        );
        if (d < minEdgeDist) minEdgeDist = d;
        k = i;
      }

      final withinBuffer = minEdgeDist <= _geofenceBufferMeters;
      debugPrint('🔷 [Polygon Check] userLat=$lat userLng=$lng nearestEdgeDist=${minEdgeDist.toStringAsFixed(1)}m buffer=${_geofenceBufferMeters}m result=$withinBuffer');
      return withinBuffer;
    } catch (e) {
      debugPrint('❌ [Polygon Check] Parse error: $e | coords=$coords');
      return false;
    }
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
    final shapeCoords = _getShapeCoords(loc);

    // 🐛 DEBUG (temporary): log raw shape info to diagnose geofence mismatches
    debugPrint('🧭 [Geofence Check] shapeType=$shapeType userLat=$userLat userLng=$userLng raw_shape_coords=${loc['SHAPE_COORDS'] ?? loc['shape_coords']}');

    if (shapeType == 'rectangle' && shapeCoords != null) {
      return _isPointInRectangle(userLat, userLng, shapeCoords);
    } else if (shapeType == 'polygon' && shapeCoords != null) {
      return _isPointInPolygon(userLat, userLng, shapeCoords);
    }

    final distanceM = Geolocator.distanceBetween(userLat, userLng, geoLat, geoLng);
    return distanceM <= geoRadius;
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
    String d(DateTime x) => DateFormat('EEE d MMM').format(x);
    if (_pickedDay != null && _selectedPeriod != 'Daily') return 'No visits on ${d(_pickedDay!)}';
    return switch (_selectedPeriod) {
      'Weekly' => 'No visits in the week of ${d(_selectedFilterDate.subtract(Duration(days: _selectedFilterDate.weekday - 1)))}',
      'Monthly' => 'No visits in ${DateFormat('MMMM yyyy').format(_selectedFilterDate)}',
      _ => 'No visits today (${d(DateTime.now())})',
    };
  }

  List<Map<String, dynamic>> _applyPeriodFilter(List<Map<String, dynamic>> items) =>
      filterSchedule(items, period: _selectedPeriod, reference: _selectedFilterDate, pickedDay: _pickedDay, today: DateTime.now());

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

  Future<void> _handleStartTap(Map<String, dynamic> loc) async {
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

    _showStatusSnackBar(
      title: 'Verifying Your Location',
      subtitle: 'Please wait while we confirm you are at "$name"...',
      icon: Icons.my_location_rounded,
      color: _tealDark,
      duration: const Duration(seconds: 2),
    );

    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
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
        final success = await WfVisitActions.record(
            type: 'start', visitId: scheduleNo, name: name, lat: pos.latitude, lng: pos.longitude);

        if (success) {
          _showStatusSnackBar(
            title: 'Started Successfully',
            subtitle: 'You have checked in at "$name" on ${DateTime.now().toString().substring(0, 19)}.',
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
          final distanceM = Geolocator.distanceBetween(
            pos.latitude, pos.longitude, geoLat, geoLng,
          );
          _showStatusSnackBar(
            title: 'Outside Location Range',
            subtitle: 'You must be within ${geoRadius.toStringAsFixed(0)} m of "$name" to start. '
                'You are currently ${distanceM.toStringAsFixed(0)} m away.',
            icon: Icons.wrong_location_rounded,
            color: AppColors.error,
            duration: const Duration(seconds: 4),
          );
        }
      }
    } catch (e) {
      _showStatusSnackBar(
        title: 'Location Unavailable',
        subtitle: 'Unable to get your current location. Please try again.',
        icon: Icons.gps_off_rounded,
        color: AppColors.error,
      );
    }
  }

  Future<void> _handleCompleteTap(Map<String, dynamic> loc) async {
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
    final result = await showVisitResultSheet(context, name);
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
    final success = await WfVisitActions.record(
        type: 'complete', visitId: scheduleNo, name: name, result: result, lat: cLat, lng: cLng);

    if (success) {
      _showStatusSnackBar(
        title: 'Completed Successfully',
        subtitle: 'You have completed your visit to "$name" on ${DateTime.now().toString().substring(0, 19)}.',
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

  void _updateLocationStatus(Map<String, dynamic> loc, String newStatus) {
    final scheduleNo = _getScheduleNo(loc);
    _savedStatus[scheduleNo] = newStatus;
    unawaited(WfVisitActions.setStatus(scheduleNo, newStatus));
    setState(() {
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
          if (_routesActive && (_selectedPeriod == 'Weekly' || _selectedPeriod == 'Monthly')) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _buildCalendarPicker(),
            ),
            const SizedBox(height: 16),
          ],
          Expanded(
            child: _routesActive
                ? ScheduleScreen(
              showAppBar: false,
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
        onTap: (i) {
          Navigator.pop(context);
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
                          colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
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
                    color: isActive ? Colors.white : AppColors.textSecondary,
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

  // ---------- Modified: constrain calendar height so it doesn't push content ----------
  Widget _buildCalendarPicker() {
    final markedDates = <DateTime>{};
    for (final loc in _locations) {
      final d = _getRawScheduleDate(loc);
      if (d != null) markedDates.add(DateTime(d.year, d.month, d.day));
    }
    for (final r in _routesForCalendar) {
      final d = _getRawRouteDate(r);
      if (d != null) markedDates.add(DateTime(d.year, d.month, d.day));
    }

    // Constrain calendar height so it doesn't push the list content out of view
    return SizedBox(
      height: 260, // tuned to be compact but usable; adjust if desired
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.divider),
          boxShadow: AppColors.cardShadow,
        ),
        child: _MiniCalendar(
          selectedDate: _selectedFilterDate,
          markedDates: markedDates,
          onDateSelected: (date) => setState(() {
            _selectedFilterDate = date;
            // tapping the picked day again shows the whole week / month again
            _pickedDay = (_pickedDay != null && _isSameDay(_pickedDay!, date)) ? null : date;
          }),
        ),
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
              label: Text('Showing ${_pickedDay!.day}/${_pickedDay!.month}/${_pickedDay!.year} only'),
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
      if (!await launchUrl(WfGeo.mapLink(lat, lng), mode: LaunchMode.externalApplication)) {
        await launchUrl(WfGeo.osmLink(lat, lng), mode: LaunchMode.externalApplication);
      }
    };
  }

  Future<void> _refreshList() async {
    await _fetchLocations();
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

    if (_locationsError != null) {
      return _scrollWrap(Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 48),
              const SizedBox(height: 16),
              Text(
                _locationsError!,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: _loadEmployeeAndFetchLocations,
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
      ));
    }

    if (_locations.isEmpty) {
      return _scrollWrap(_ScheduleEmpty(icon: Icons.location_off_outlined, title: 'Nothing scheduled', message: _emptyText()));
    }

    // v9.1: Locations shows location visits; route visits are listed under Routes
    final filtered = _applyPeriodFilter(_locations.where((r) => r['target'] != 'route').toList());

    if (filtered.isEmpty) {
      return _scrollWrap(_ScheduleEmpty(icon: Icons.event_busy_rounded, title: 'Nothing scheduled', message: _emptyText()));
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
            return Padding(
              padding: const EdgeInsets.only(top: 2),
              child: const _PageIndicator(),
            );
          }

          final loc = filtered[index];
          final scheduleNo = _getScheduleNo(loc);

          // ✅ Get status from cache using SCHEDULE_NO
          String status = 'Pending';
          if (_statusCache.containsKey(scheduleNo)) {
            final statusData = _statusCache[scheduleNo]!;
            final completeAction = statusData['complete_action'] ?? '';
            final startAction = statusData['start_action'] ?? '';

            if (completeAction == 'COMPLETED' || completeAction == 'Y') {
              status = 'Completed';
            } else if (startAction == 'STARTED' || startAction == 'Y') {
              status = 'Started';
            }
          } else {
            // ✅ Fallback to local status
            status = loc['_local_status'] ?? _savedStatus[_getScheduleNo(loc)] ?? 'Pending';
          }

          final isStarted = status.toLowerCase() == 'started';
          final isCompleted = status.toLowerCase() == 'completed';
          final isApproved = status.toLowerCase() == 'approved';

          final showStart = !isStarted && !isCompleted && !isApproved;
          final showComplete = isStarted && !isCompleted && !isApproved;

          // Approved timeline rail: status node + connector beside each site card
          final Color nodeColor = isCompleted
              ? const Color(0xFF1F9D78)
              : (isStarted ? const Color(0xFF3DAF93) : AppColors.textMuted);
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
            colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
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
              color: const Color(0xFF083C32).withOpacity(0.30),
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
              color: active ? Colors.white : AppColors.textSecondary,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: active ? Colors.white : AppColors.textSecondary,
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

  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;

  @override
  Widget build(BuildContext context) {
    final statusLower = status.toLowerCase();
    final isApproved = statusLower == 'approved';
    final isStarted = statusLower == 'started';
    final isCompleted = statusLower == 'completed';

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
            children: [
              Flexible(child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
              const SizedBox(width: 8),
              const Spacer(),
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
                  padding: EdgeInsets.only(top: 1),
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
            colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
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
              color: const Color(0xFF083C32).withOpacity(0.30),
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
                  ? Colors.white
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
                    ? Colors.white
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
class _MiniCalendar extends StatefulWidget {
  final DateTime selectedDate;
  final Set<DateTime> markedDates;
  final ValueChanged<DateTime> onDateSelected;

  const _MiniCalendar({
    required this.selectedDate,
    required this.markedDates,
    required this.onDateSelected,
  });

  @override
  State<_MiniCalendar> createState() => _MiniCalendarState();
}

class _MiniCalendarState extends State<_MiniCalendar> {
  static Color get _teal => AppColors.tealLight;
  static Color get _tealDark => AppColors.tealLight;

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];
  static const _weekdayLabels = ['S', 'M', 'T', 'W', 'T', 'F', 'S'];

  late DateTime _visibleMonth;

  @override
  void initState() {
    super.initState();
    _visibleMonth =
        DateTime(widget.selectedDate.year, widget.selectedDate.month, 1);
  }

  @override
  void didUpdateWidget(covariant _MiniCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedDate.year != widget.selectedDate.year ||
        oldWidget.selectedDate.month != widget.selectedDate.month) {
      _visibleMonth =
          DateTime(widget.selectedDate.year, widget.selectedDate.month, 1);
    }
  }

  void _goToPrevMonth() => setState(() {
    _visibleMonth = DateTime(_visibleMonth.year, _visibleMonth.month - 1, 1);
  });

  void _goToNextMonth() => setState(() {
    _visibleMonth = DateTime(_visibleMonth.year, _visibleMonth.month + 1, 1);
  });

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  bool _hasEvent(DateTime day) {
    for (final d in widget.markedDates) {
      if (_isSameDay(d, day)) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final firstOfMonth = DateTime(_visibleMonth.year, _visibleMonth.month, 1);
    final daysInMonth =
        DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0).day;
    final leadingBlanks = firstOfMonth.weekday % 7;
    final totalCells = leadingBlanks + daysInMonth;
    final rows = (totalCells / 7).ceil();
    final today = DateTime.now();

    // Use Flexible + SingleChildScrollView for the day grid to avoid RenderFlex overflow
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
      child: Column(
        // allow Column to take available height inside the fixed SizedBox parent
        mainAxisSize: MainAxisSize.max,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: _goToPrevMonth,
                icon: const Icon(Icons.chevron_left_rounded),
                color: _tealDark,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
              Expanded(
                child: Center(
                  child: Text(
                    '${_monthNames[_visibleMonth.month - 1]} ${_visibleMonth.year}',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ),
              IconButton(
                onPressed: _goToNextMonth,
                icon: const Icon(Icons.chevron_right_rounded),
                color: _tealDark,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: _weekdayLabels
                .map((d) => Expanded(
              child: Center(
                child: Text(
                  d,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ))
                .toList(),
          ),
          const SizedBox(height: 2),

          // Make the grid flexible and scrollable if needed to avoid overflow on small heights
          Flexible(
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                children: List.generate(rows, (row) {
                  return Row(
                    children: List.generate(7, (col) {
                      final cellIndex = row * 7 + col;
                      final dayNumber = cellIndex - leadingBlanks + 1;

                      if (dayNumber < 1 || dayNumber > daysInMonth) {
                        return const Expanded(child: SizedBox(height: 36));
                      }

                      final cellDate = DateTime(
                          _visibleMonth.year, _visibleMonth.month, dayNumber);
                      final isSelected =
                      _isSameDay(cellDate, widget.selectedDate);
                      final isToday = _isSameDay(cellDate, today);
                      final hasEvent = _hasEvent(cellDate);

                      return Expanded(
                        child: GestureDetector(
                          onTap: () => widget.onDateSelected(cellDate),
                          child: Container(
                            height: 36,
                            margin: const EdgeInsets.symmetric(
                                vertical: 2, horizontal: 1),
                            decoration: BoxDecoration(
                              gradient: isSelected
                                  ? const LinearGradient(
                                colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              )
                                  : null,
                              color: (!isSelected && isToday) ? AppColors.tealDarkLt : null,
                              shape: BoxShape.circle,
                            ),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Text(
                                  '$dayNumber',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: isSelected
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: isSelected
                                        ? Colors.white
                                        : (isToday
                                        ? _tealDark
                                        : AppColors.textPrimary),
                                  ),
                                ),
                                if (hasEvent)
                                  Positioned(
                                    bottom: 3,
                                    child: Container(
                                      width: 5,
                                      height: 5,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color:
                                        isSelected ? Colors.white : _teal,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Polished empty state: mint icon tile, title and one line, in a white card.
class _ScheduleEmpty extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  const _ScheduleEmpty({required this.icon, required this.title, required this.message});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(24, 30, 24, 30),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.divider),
          boxShadow: AppColors.cardShadow,
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(color: AppColors.tealDarkLt, shape: BoxShape.circle),
            child: Icon(icon, size: 32, color: AppColors.mintText),
          ),
          const SizedBox(height: 14),
          Text(title,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
          const SizedBox(height: 6),
          Text(message,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.textSecondary)),
        ]),
      ),
    );
  }
}
