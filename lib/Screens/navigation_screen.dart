// ═══════════════════════════════════════════════════════════════════════════
// navigation_screen.dart
//
// turn-by-turn style real-time navigation screen.
// Called from ScheduleScreen when user taps "Start Route".
//
// Features:
//   • Full-screen OSM map with road polyline (OSRM)
//   • Waypoint stops shown as numbered pins on map
//   • Live location tracking via Geolocator
//   • Bottom sheet: step-by-step stops list (collapsible)
//   • Top instruction banner: next stop name
//   • Recenter, zoom controls
//   • ETA / distance chips that update as route progresses
//
// ── pubspec.yaml dependencies ──────────────────────────────────────────────
//   flutter_map:        ^7.0.2
//   latlong2:           ^0.9.0
//   http:               ^1.2.0
//   geolocator:         ^12.0.0
//   shared_preferences: ^2.2.0
//
// ── AndroidManifest.xml permissions ───────────────────────────────────────
//   <uses-permission android:name="android.permission.INTERNET"/>
//   <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
//   <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
//   <uses-permission android:name="android.permission.ACCESS_BACKGROUND_LOCATION"/>
// ═══════════════════════════════════════════════════════════════════════════

import '../Services/wf_api.dart';
import 'dart:async';
import 'dart:convert';
import '../Services/wf_location_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'WidgetDesignes/route_status_helper.dart';
import '../Services/wf_server.dart';


import '../AppColors.dart';
import '../ui/app_toast.dart';
import '../ui/app_date_fmt.dart';
import '../Services/wf_today.dart';

// UI (15 Oct): map-specific colours kept as named local constants (AppColors is not edited).
const Color _kUserDotBlue = Color(0xFF1A73E8); // the 'you are here' dot (map convention)
const Color _kOnMapSoft = Color(0xB3FFFFFF); // soft white text on the teal map header
const Color _kMapNoteText = Color(0xDD000000); // map-tile attribution note text
const Color _kMapShadow = Color(0xFF000000); // drop shadows over the map

/// v10.11 (run 1 SC3): a second tap within [gap] of the last accepted one is ignored
/// (a double tap toggled Start then Stop).
bool acceptNavTap(DateTime? lastAccepted, DateTime now, {Duration gap = const Duration(milliseconds: 1200)}) =>
    lastAccepted == null || now.difference(lastAccepted) >= gap || now.isBefore(lastAccepted);

/// v10.11 (run 1 SC10): the stop line — its name, else its address, else its position;
/// never the "Stop 1" label repeated.
String stopLineText({required String name, required String address, required double lat, required double lng}) {
  if (name.trim().isNotEmpty) return name.trim();
  if (address.trim().isNotEmpty) return address.trim();
  return '${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}';
}
// ─────────────────────────────────────────────────────────────────────────────
// Waypoint model
// ─────────────────────────────────────────────────────────────────────────────
// Audit 23 Oct (F7-02): a place without real coordinates (missing → 0,0) is not a place.
bool navHasCoords(LatLng p) =>
    p.latitude.isFinite && p.longitude.isFinite && !(p.latitude == 0 && p.longitude == 0) &&
    p.latitude.abs() <= 90 && p.longitude.abs() <= 180;

/// // Audit 23 Oct (F7-02): the route counts as complete when every real stop and the real destination were reached;
/// stops / a destination without coordinates are skipped and never block it.
bool navRouteCompleted({required bool hasDest, required bool destReached, required int stopsVisited, required int totalStops}) =>
    (hasDest || totalStops > 0) && (!hasDest || destReached) && stopsVisited == totalStops;

class _Waypoint {
  final int    index;
  final LatLng position;
  final String name;
  final String address;
  bool         visited = false;

  _Waypoint({
    required this.index,
    required this.position,
    required this.name,
    required this.address,
  });

  factory _Waypoint.fromJson(Map<String, dynamic> j, int idx) {
    final lat = double.tryParse(
        (j['LAT'] ?? j['lat'] ?? j['LATITUDE'] ?? j['latitude'] ?? '').toString()) ??
        0.0;
    final lng = double.tryParse(
        (j['LNG'] ?? j['lng'] ?? j['LON'] ?? j['lon'] ??
            j['LONGITUDE'] ?? j['longitude'] ?? '').toString()) ??
        0.0;
    return _Waypoint(
      index:    idx,
      position: LatLng(lat, lng),
      name:     (j['NAME']    ?? j['name']    ?? j['WAYPOINT_NAME'] ??
          j['waypoint_name'] ?? '').toString(),   // v10.11 (run 1 SC10): no "Stop 1" under the "Stop 1" label
      address:  (j['ADDRESS'] ?? j['address'] ?? j['WAYPOINT_ADDRESS'] ??
          j['waypoint_address'] ?? '').toString(),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Turn step model (from OSRM steps)
// ─────────────────────────────────────────────────────────────────────────────
class _TurnStep {
  final LatLng   location;   // intersection point
  final String   type;       // "turn", "depart", "arrive", "continue", etc.
  final String   modifier;   // "left", "right", "straight", "slight left", etc.
  final String   streetName; // road name to show
  final double   distanceM;  // distance of this step in metres

  const _TurnStep({
    required this.location,
    required this.type,
    required this.modifier,
    required this.streetName,
    required this.distanceM,
  });

  /// Flutter icon that matches the maneuver
  IconData get icon {
    final t = type.toLowerCase();
    final m = modifier.toLowerCase();

    if (t == 'depart')  return Icons.navigation_rounded;
    if (t == 'arrive')  return Icons.flag_rounded;

    if (m.contains('uturn'))        return Icons.u_turn_left_rounded;
    if (m == 'sharp left')          return Icons.turn_sharp_left_rounded;
    if (m == 'left')                return Icons.turn_left_rounded;
    if (m == 'slight left')         return Icons.turn_slight_left_rounded;
    if (m == 'sharp right')         return Icons.turn_sharp_right_rounded;
    if (m == 'right')               return Icons.turn_right_rounded;
    if (m == 'slight right')        return Icons.turn_slight_right_rounded;
    if (t == 'roundabout' || t == 'rotary') return Icons.roundabout_left_rounded;
    return Icons.straight_rounded;  // straight / continue
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// NavigationScreen
// ─────────────────────────────────────────────────────────────────────────────
class NavigationScreen extends StatefulWidget {
  final Map<String, dynamic> route;
  const NavigationScreen({super.key, required this.route});

  @override
  State<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends State<NavigationScreen>
    with TickerProviderStateMixin {

  // ── Tokens ────────────────────────────────────────────────────────────────
  static Color get _teal => AppColors.tealLight;
  static Color get _navBlue => AppColors.tealLight; // brand teal (was Google blue)

  // ── Controllers ───────────────────────────────────────────────────────────
  final MapController        _mapCtrl      = MapController();
  late AnimationController   _pulseCtrl;
  late Animation<double>     _pulseAnim;

  // ── Route data ────────────────────────────────────────────────────────────
  late LatLng  _origin;
  late LatLng  _destination;
  late String  _routeName;
  late String  _routeId;
  late String  _travelMode;
  late String  _totalDistance;
  late String  _totalDuration;
  late String  _originAddress;
  late String  _destAddress;
  bool _hasOrigin = false, _hasDest = false;   // Audit 23 Oct (F7-02)
  bool _summarySent = false;   // Audit 23 Oct (F7-01): one summary per navigation session

  // ── Waypoints ─────────────────────────────────────────────────────────────
  List<_Waypoint> _waypoints = [];

  // ── Polyline / routing ────────────────────────────────────────────────────
  List<LatLng>    _polylinePoints  = [];
  bool            _isLoadingRoute  = true;
  String?         _warningMsg;

  // ── Turn-by-turn steps ────────────────────────────────────────────────────
  List<_TurnStep> _turnSteps       = [];
  int             _currentStepIdx  = 0;   // which step we are on
  double          _distToNextStep  = 0;   // metres to next maneuver

  // ── On-route / off-route status ───────────────────────────────────────────
  RouteStatus? _routeStatus;

  // ── On-route / off-route time tracking (for API post) ─────────────────────
  String  _empId       = '';
  String  _empName     = '';
  String  _companyCode = '';
  Duration _onRouteDuration  = Duration.zero;
  Duration _offRouteDuration = Duration.zero;
  bool?     _lastOnRouteFlag;    // last known on-route state (for accumulation)

  // ── Route completion tracking ─────────────────────────────────────────────
  bool _destinationReached = false; // true when user comes within 30 m of destination

  // ── User location ─────────────────────────────────────────────────────────
  LatLng? _userLocation;
  StreamSubscription<Position>? _locationSub;
  Timer?                         _routeStatusTimer; // accumulates on/off-route duration every second
  bool    _locationGranted   = false;
  bool    _followUser        = true;

  // ── UI state ──────────────────────────────────────────────────────────────
  bool    _sheetExpanded     = true;
  bool    _navigationStarted = false;
  double  _currentZoom       = 15.0;

  // ─────────────────────────────────────────────────────────────────────────
  /// v7: the opened map (POST /maps/open once per screen open, §12).
  WfMapSession? _mapSession;

  @override
  void initState() {
    super.initState();
    WfMaps.open().then((m) { if (mounted) setState(() => _mapSession = m); });
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ));

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.85, end: 1.15).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );

    _parseRoute();
    _loadEmployeeInfo();
    _requestLocationAndListen();
    _fetchOsrmRoute();
  }

  // ── Load employee info (same keys as ScheduleScreen / LeaveViewModel) ────
  Future<void> _loadEmployeeInfo() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    _empId = prefs.getString('userId')      ??
        prefs.getString('user_id')     ??
        prefs.getString('emp_id')      ??
        prefs.getString('empId')       ??
        prefs.getString('employee_id') ??
        prefs.getString('employeeId')  ?? '';

    _empName = prefs.getString('empName')      ??
        prefs.getString('emp_name')     ??
        prefs.getString('userName')     ??
        prefs.getString('user_name')    ??
        prefs.getString('name')         ?? '';

    _companyCode = prefs.getString('companyCode')   ??
        prefs.getString('company_code')  ??
        prefs.getString('COMPANY_CODE')  ?? '';

    debugPrint('🧭 [Nav] empId      : "$_empId"');
    debugPrint('🧭 [Nav] empName    : "$_empName"');
    debugPrint('🧭 [Nav] companyCode: "$_companyCode"');
  }

  @override
  void dispose() {
    // Audit 23 Oct (F7-01): system Back / any other exit still sends the summary (once)
    if (_navigationStarted) _postRouteStatusSummary();
    _locationSub?.cancel();
    _routeStatusTimer?.cancel();
    _pulseCtrl.dispose();
    super.dispose();
  }

  // ── Parse route fields ───────────────────────────────────────────────────
  void _parseRoute() {
    final r = widget.route;
    _origin = LatLng(
      _asDouble(r['ORIGIN_LAT'] ?? r['origin_lat']),
      _asDouble(r['ORIGIN_LNG'] ?? r['origin_lng']),
    );
    _destination = LatLng(
      _asDouble(r['DEST_LAT'] ?? r['dest_lat']),
      _asDouble(r['DEST_LNG'] ?? r['dest_lng']),
    );
    _hasOrigin = navHasCoords(_origin);       // Audit 23 Oct (F7-02)
    _hasDest   = navHasCoords(_destination);
    _routeName      = (r['ROUTE_NAME']     ?? r['route_name']     ?? 'Navigation').toString();
    _routeId        = (r['ROUTE_ID']       ?? r['route_id']       ?? '').toString();
    _travelMode     = (r['TRAVEL_MODE']    ?? r['travel_mode']    ?? 'DRIVING').toString();
    _totalDistance  = (r['TOTAL_DISTANCE'] ?? r['total_distance'] ?? '').toString().trim();
    _totalDuration  = (r['TOTAL_DURATION'] ?? r['total_duration'] ?? '').toString().trim();
    _originAddress  = (r['ORIGIN_ADDRESS'] ?? r['origin_address'] ?? '').toString().trim();
    _destAddress    = (r['DEST_ADDRESS']   ?? r['dest_address']   ?? '').toString().trim();

    // ── Parse WAYPOINTS ──────────────────────────────────────────────────
    final wpRaw = r['WAYPOINTS'] ?? r['waypoints'] ?? '';
    if (wpRaw != null && wpRaw.toString().isNotEmpty) {
      try {
        final parsed = jsonDecode(wpRaw.toString());
        if (parsed is List) {
          _waypoints = parsed
              .asMap()
              .entries
              .map((e) => _Waypoint.fromJson(
            Map<String, dynamic>.from(e.value as Map),
            e.key,
          ))
              .toList();
          // Audit 23 Oct (F7-02): stops without coordinates are skipped (numbered 1..n again)
          final real = _waypoints.where((w) => navHasCoords(w.position)).toList();
          _waypoints = [
            for (var i = 0; i < real.length; i++)
              _Waypoint(index: i, position: real[i].position, name: real[i].name, address: real[i].address),
          ];
        }
      } catch (e) {
        debugPrint('⚠️ [Nav] Waypoints parse error: $e');
      }
    }
  }

  double _asDouble(dynamic v) =>
      double.tryParse(v?.toString() ?? '') ?? 0.0;

  // ── Location permission + stream ─────────────────────────────────────────
  Future<void> _requestLocationAndListen() async {
    try {
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.deniedForever ||
          perm == LocationPermission.denied) {
        debugPrint('⚠️ [Nav] Location permission denied');
        return;
      }
      if (!mounted) return;  // v10.10 (audit M13)
      setState(() => _locationGranted = true);

      // Get initial position
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high),
      );
      _onPositionUpdate(pos);
      if (!mounted) return;  // v10.10 (audit M13): don't open a stream after dispose

      // Stream updates
      _locationSub = Geolocator.getPositionStream(
        locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, distanceFilter: 5),
      ).listen(_onPositionUpdate);
    } catch (e) {
      debugPrint('❌ [Nav] Location error: $e');
    }
  }

  void _onPositionUpdate(Position pos) {
    if (!mounted) return;
    final newLoc = LatLng(pos.latitude, pos.longitude);
    setState(() => _userLocation = newLoc);

    if (_followUser && _navigationStarted) {
      _mapCtrl.move(newLoc, _currentZoom);
    }

    // ── Auto-advance turn steps ────────────────────────────────────────────
    if (_navigationStarted && _turnSteps.isNotEmpty) {
      _advanceTurnStep(newLoc);
    }

    // ── On-route / off-route check (20 m threshold) ────────────────────────
    if (_polylinePoints.length >= 2) {
      final status = RouteStatusHelper.getStatus(
        userLocation: newLoc,
        polyline:     _polylinePoints,
        thresholdMeters: 20,
      );
      setState(() => _routeStatus = status);

      // Keep the latest on-route flag in sync; actual duration accumulation
      // happens every second via _routeStatusTimer (so it works even if
      // GPS updates are infrequent / device is stationary).
      _lastOnRouteFlag = status.isOnRoute;
    }

    // Auto-mark waypoints as visited when within 30 m
    if (_navigationStarted) {
      for (final wp in _waypoints) {
        if (!wp.visited) {
          final dist = const Distance().as(
            LengthUnit.Meter, newLoc, wp.position,
          );
          if (dist < 30) {
            setState(() => wp.visited = true);
          }
        }
      }

      // Auto-mark destination as reached when within 30 m
      if (!_destinationReached && _hasDest) {   // Audit 23 Oct (F7-02)
        final destDist = const Distance().as(
          LengthUnit.Meter, newLoc, _destination,
        );
        if (destDist < 30) {
          setState(() => _destinationReached = true);
        }
      }
    }
  }

  /// Advance to next turn step when user is within 20 m of the step location
  void _advanceTurnStep(LatLng userLoc) {
    if (_currentStepIdx >= _turnSteps.length) return;
    final step = _turnSteps[_currentStepIdx];
    final dist = const Distance().as(
      LengthUnit.Meter, userLoc, step.location,
    );
    setState(() => _distToNextStep = dist);

    // Auto-advance when within 20 m of the maneuver point
    if (dist < 20 && _currentStepIdx < _turnSteps.length - 1) {
      setState(() => _currentStepIdx++);
    }
  }

  /// Called every 1 second while navigation is active.
  /// Adds 1 second to on-route or off-route duration based on the
  /// most recently known route status (_lastOnRouteFlag).
  void _tickRouteStatusDuration() {
    if (!mounted || !_navigationStarted) return;
    if (_lastOnRouteFlag == null) return;

    if (_lastOnRouteFlag == true) {
      _onRouteDuration  += const Duration(seconds: 1);
    } else {
      _offRouteDuration += const Duration(seconds: 1);
    }
  }

  // ── OSRM routing (origin → waypoints → destination) ─────────────────────
  Future<void> _fetchOsrmRoute() async {
    if (!mounted) return;
    setState(() {
      _isLoadingRoute = true;
      _warningMsg     = null;
      _turnSteps      = [];
      _currentStepIdx = 0;
      _distToNextStep = 0;
    });

    final profile = _routeProfile(_travelMode);

    // v7: road route through our server (POST /geo/directions), never public OSRM.
    // Our server returns the road path (no turn-by-turn maneuvers): guidance is
    // stop by stop — each stop and the destination are the "next step".
    final pts = <List<double>>[
      if (_hasOrigin) [_origin.latitude, _origin.longitude],   // Audit 23 Oct (F7-02)
      for (final wp in _waypoints) [wp.position.latitude, wp.position.longitude],
      if (_hasDest) [_destination.latitude, _destination.longitude],
    ];
    try {
      // v10.5 (audit 14): the route's own line from /config first (no metered directions call)
      final saved = WfGeo.decodePolyline(widget.route['polyline']?.toString());
      final route = saved.length >= 2
          ? (path: saved)
          : pts.length < 2 ? (path: const <List<double>>[])   // Audit 23 Oct (F7-02): not enough real places
          : (path: (await WfGeo.directions(pts, mode: WfGeo.modeOf(profile))).path);
      if (route.path.length >= 2) {
        final line = [for (final p in route.path) LatLng(p[0], p[1])];
        final steps = <_TurnStep>[
          for (var i = 0; i < _waypoints.length; i++)
            _TurnStep(location: _waypoints[i].position, type: 'arrive', modifier: 'straight',
                streetName: 'Stop ${i + 1}', distanceM: 0),
          if (_hasDest) _TurnStep(location: _destination, type: 'arrive', modifier: 'straight', streetName: 'Destination', distanceM: 0),
        ];
        _applyPolylineAndSteps(line, steps);
        return;
      }
      _useStraightLine('Road routing unavailable — showing straight line.');
    } on WfApiError catch (e) {
      debugPrint('⚠️ [Nav] directions refused: ${e.code}');
      _useStraightLine(e.code.endsWith('_EXHAUSTED')
          ? 'Your company\'s map actions are used up — showing a straight line.'
          : 'Road routing unavailable — showing straight line.');
    } catch (e) {
      debugPrint('❌ [Nav] directions: $e');
      _useStraightLine('Routing service unreachable — showing straight line.');
    }
  }

  String _routeProfile(String mode) {
    final m = mode.toLowerCase();
    if (m == 'walking' || m == 'walk')   return 'foot';
    if (m == 'cycling' || m == 'cycle')  return 'cycling';
    return 'driving';
  }

  // ── Format Duration as "HH:MM:SS" ─────────────────────────────────────────
  String _formatDuration(Duration d) {
    final h = d.inHours.toString().padLeft(2, '0');
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  // ── Post on-route / off-route summary to API (called when nav stops) ────
  Future<void> _postRouteStatusSummary() async {
    if (_summarySent) return;   // Audit 23 Oct (F7-01): X, Stop, Back and close send it once
    _summarySent = true;
    try {
      final uri = Uri.parse(
        '${WfServer.mobile}/events',
      );

      // Stops visited count
      final stopsVisited = _waypoints.where((w) => w.visited).length;
      final totalStops   = _waypoints.length;

      // Route considered complete only if destination reached AND
      // every intermediate stop was visited
      // Audit 23 Oct (F7-02): a destination without coordinates does not block completion
      final routeCompleted = navRouteCompleted(
          hasDest: _hasDest, destReached: _destinationReached, stopsVisited: stopsVisited, totalStops: totalStops);

      // Navigation date — current date as YYYY-MM-DD
      // UI (15 Oct): the company's today (server clock + shift), not the phone date.
      final now = await WfToday.companyToday();
      final navigationDate =
          '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')}';

      final payload = {
        'emp_id':          _empId,
        'emp_name':        _empName,
        'company_code':    _companyCode,
        'route_id':        _routeId,
        'on_route_time':   _formatDuration(_onRouteDuration),
        'off_route_time':  _formatDuration(_offRouteDuration),
        'on_route_seconds':  _onRouteDuration.inSeconds,
        'off_route_seconds': _offRouteDuration.inSeconds,
        // Phase 0 (17 Oct audit B5): the PLANNED route's length and time — sent as total_distance it
        // read as distance travelled
        'planned_distance': _totalDistance,
        'planned_duration': _totalDuration,
        'travel_mode':     _travelMode,
        'stops_reached':     stopsVisited,
        'total_stops':       totalStops,
        'destination_reached': _destinationReached ? 'Y' : 'N',
        'route_completed':     routeCompleted ? 'Y' : 'N',
        'navigation_date':     navigationDate,
      };

      debugPrint('📤 [Nav] POST → $uri');
      debugPrint('📤 [Nav] Body : ${jsonEncode(payload)}');

      // Audit (15 Oct): queued — kept on the phone and sent later when offline
      await WfApi.eventPostQueued('NAVIGATION_SUMMARY', payload);
    } catch (e) {
      debugPrint('❌ [Nav] Route status POST error: $e');
    }
  }

  void _applyPolylineAndSteps(List<LatLng> pts, List<_TurnStep> steps) {
    if (!mounted) return;
    setState(() {
      _polylinePoints  = pts;
      _turnSteps       = steps;
      _currentStepIdx  = 0;
      _distToNextStep  = steps.isNotEmpty ? steps[0].distanceM : 0;
      _isLoadingRoute  = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitAll());
  }

  void _useStraightLine(String warn) {
    if (!mounted) return;
    final all = [if (_hasOrigin) _origin, ..._waypoints.map((w) => w.position), if (_hasDest) _destination];   // Audit 23 Oct (F7-02)
    setState(() {
      _polylinePoints = all;
      _isLoadingRoute = false;
      _warningMsg     = warn;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitAll());
  }

  void _fitAll() {
    final all = [
      if (_hasOrigin) _origin,   // Audit 23 Oct (F7-02)
      ..._waypoints.map((w) => w.position),
      if (_hasDest) _destination,
      if (_userLocation != null) _userLocation!,
    ];
    if (all.isEmpty) return;
    try {
      _mapCtrl.fitCamera(
        CameraFit.coordinates(
          coordinates: all,
          padding: const EdgeInsets.fromLTRB(48, 130, 48, 360),
        ),
      );
    } catch (_) {}
  }

  void _centerOnUser() {
    if (_userLocation != null) {
      setState(() => _followUser = true);
      _mapCtrl.move(_userLocation!, _currentZoom);
    }
  }

  // ── Current turn step helpers ─────────────────────────────────────────────
  _TurnStep? get _currentStep =>
      _turnSteps.isNotEmpty && _currentStepIdx < _turnSteps.length
          ? _turnSteps[_currentStepIdx]
          : null;

  /// Icon to show in green banner
  IconData get _bannerIcon {
    if (!_navigationStarted) return _travelIcon;
    return _currentStep?.icon ?? Icons.straight_rounded;
  }

  /// Top line in banner (small subtitle)
  String get _bannerSubtitle {
    if (!_navigationStarted) return 'Tap Start to begin navigation';
    final dist = _distToNextStep;
    if (dist <= 0) return '';
    if (dist < 1000) return '${dist.round()} m';
    return '${(dist / 1000).toStringAsFixed(1)} km';
  }

  /// Main street name shown in banner
  String get _bannerStreetName {
    if (!_navigationStarted) return _routeName;
    final step = _currentStep;
    if (step == null) return _destAddress.isNotEmpty ? _destAddress : 'Destination';
    if (step.streetName.isNotEmpty) return step.streetName;
    // fallback to next waypoint name
    final remaining = _waypoints.where((w) => !w.visited).toList();
    if (remaining.isNotEmpty) {
      final w = remaining.first;
      return stopLineText(name: w.name, address: w.address, lat: w.position.latitude, lng: w.position.longitude);
    }
    return _destAddress.isNotEmpty ? _destAddress : 'Destination';
  }

  IconData get _travelIcon {
    final m = _travelMode.toLowerCase();
    if (m == 'walking' || m == 'walk')  return Icons.directions_walk_rounded;
    if (m == 'cycling' || m == 'cycle') return Icons.directions_bike_rounded;
    return Icons.directions_car_rounded;
  }

  // ════════════════════════════════════════════════════════════════════════════
  // BUILD
  // ════════════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kMapShadow,
      body: Stack(
        children: [
          // 1 — Map
          _buildMap(),

          // 2 — Top nav bar (instruction)
          _buildTopBar(context),

          // 2b — On-route / off-route status badge
          if (_navigationStarted && _routeStatus != null)
            _buildRouteStatusBadge(context),

          // 3 — Loading overlay
          if (_isLoadingRoute) _buildLoadingOverlay(),

          // 4 — Warning banner
          if (_warningMsg != null && !_isLoadingRoute)
            _buildWarningBanner(context),

          // 5 — Right-side controls
          _buildSideControls(context),

          // 6 — Bottom sheet
          _buildBottomSheet(context),
        ],
      ),
    );
  }

  // ── 1. Map ────────────────────────────────────────────────────────────────
  Widget _buildMap() {
    return FlutterMap(
      mapController: _mapCtrl,
      options: MapOptions(
        initialCenter: _origin,
        initialZoom:   _currentZoom,
        onMapEvent: (e) {
          if (e is MapEventMoveStart && e.source != MapEventSource.mapController) {
            setState(() => _followUser = false);
          }
          if (e is MapEventMove) {
            _currentZoom = e.camera.zoom;
          }
        },
        interactionOptions: const InteractionOptions(
          flags: InteractiveFlag.all,
        ),
      ),
      children: [
        // Tile layer
        // v7: tiles only from our server (with the sign-in token); cached on the phone
        if (_mapSession != null)
          TileLayer(
            urlTemplate: _mapSession!.tileUrl,
            tileProvider: NetworkTileProvider(headers: _mapSession!.headers, silenceExceptions: true),
            userAgentPackageName: 'com.metaxperts.gps_workforce',
            maxZoom: 19,
          ),
        if (_mapSession?.note != null)
          Align(
            alignment: Alignment.bottomLeft,
            child: Container(
              margin: const EdgeInsets.all(8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(color: AppColors.textOnDark.withOpacity(0.92), borderRadius: BorderRadius.circular(6)),
              child: Text(_mapSession!.note!, style: const TextStyle(fontSize: 11, color: _kMapNoteText)),
            ),
          ),

        // Polyline — shadow + main
        if (_polylinePoints.isNotEmpty)
          PolylineLayer(
            polylines: [
              Polyline(
                points:      _polylinePoints,
                color:       _kMapShadow.withOpacity(0.22),
                strokeWidth: 11.0,
              ),
              Polyline(
                points:      _polylinePoints,
                color:       _navBlue,
                strokeWidth: 7.0,
              ),
              Polyline(
                points:      _polylinePoints,
                color:       AppColors.textOnDark.withOpacity(0.30),
                strokeWidth: 2.5,
              ),
            ],
          ),

        // Markers
        MarkerLayer(
          markers: [
            // Origin pin
            if (_hasOrigin) Marker(   // Audit 23 Oct (F7-02)
              point:     _origin,
              width:     44,
              height:    44,
              alignment: Alignment.center,
              child:     _OriginMarker(),
            ),

            // Waypoint stops
            ..._waypoints.map((wp) => Marker(
              point:     wp.position,
              width:     44,
              height:    56,
              alignment: Alignment.bottomCenter,
              child:     _WaypointMarker(
                index:   wp.index + 1,
                visited: wp.visited,
              ),
            )),

            // Destination pin
            if (_hasDest) Marker(
              point:     _destination,
              width:     44,
              height:    56,
              alignment: Alignment.bottomCenter,
              child:     _DestinationMarker(),
            ),

            // User location (pulsing)
            if (_userLocation != null)
              Marker(
                point:     _userLocation!,
                width:     56,
                height:    56,
                alignment: Alignment.center,
                child:     _UserLocationMarker(pulse: _pulseAnim),
              ),
          ],
        ),
      ],
    );
  }

  // ── 2. Top instruction bar — map-app style ───────────────────────────
  Widget _buildTopBar(BuildContext context) {
    return Positioned(
      top: 0, left: 0, right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Green instruction banner
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppColors.tealLight,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: _kMapShadow.withOpacity(0.30),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      // Real turn-direction icon
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppColors.textOnDark.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          _bannerIcon,
                          color: AppColors.textOnDark,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Street name + distance
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Distance to next maneuver (subtitle)
                            if (_bannerSubtitle.isNotEmpty)
                              Text(
                                _bannerSubtitle,
                                style: const TextStyle(
                                  color: _kOnMapSoft,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            // Street / road name (main)
                            Text(
                              _bannerStreetName,
                              style: const TextStyle(
                                color: AppColors.textOnDark,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.3,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // v10.10 (audit H13): removed dead Mic button (onTap was a no-op).
            ],
          ),
        ),
      ),
    );
  }

  // ── 2b. On-route / off-route badge ────────────────────────────────────────
  Widget _buildRouteStatusBadge(BuildContext context) {
    return Positioned(
      top: 0, left: 0, right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.only(top: 78, left: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: RouteStatusBadge(status: _routeStatus!),
          ),
        ),
      ),
    );
  }

  // ── 3. Loading overlay ────────────────────────────────────────────────────
  Widget _buildLoadingOverlay() {
    return Positioned.fill(
      child: IgnorePointer(
        child: Container(
          color: _kMapShadow.withOpacity(0.30),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 22, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.cardBg,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: _kMapShadow.withOpacity(0.15),
                    blurRadius: 20,
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 18, height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5, color: _navBlue),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'Building your route…',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── 4. Warning banner ─────────────────────────────────────────────────────
  Widget _buildWarningBanner(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Positioned(
      top: top + 80, left: 16, right: 16,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.warning),
          boxShadow: [
            BoxShadow(
              color: _kMapShadow.withOpacity(0.10),
              blurRadius: 8,
            ),
          ],
        ),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded,
                size: 16, color: AppColors.warning),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _warningMsg!,
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.warning,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            GestureDetector(
              onTap: () => setState(() => _warningMsg = null),
              child: Icon(Icons.close_rounded,
                  size: 16, color: AppColors.warning),
            ),
          ],
        ),
      ),
    );
  }

  // ── 5. Side controls — map-app style ─────────────────────────────────
  Widget _buildSideControls(BuildContext context) {
    final bottomOffset = _sheetExpanded ? 310.0 : 120.0;
    return Positioned(
      right: 14,
      bottom: bottomOffset,
      child: Column(
        children: [
          // v10.10 (audit H13): removed dead Search and Volume buttons (onTap was a no-op).
          // Recenter — only when not following user
          if (!_followUser && _locationGranted) ...[
            _GmapsCircleBtn(
              icon:  Icons.my_location_rounded,
              iconColor: _navBlue,
              onTap: _centerOnUser,
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  // ── 6. Bottom sheet — map-app style ──────────────────────────────────
  Widget _buildBottomSheet(BuildContext context) {
    final bottomPad = MediaQuery.of(context).padding.bottom;
    return Positioned(
      bottom: 0, left: 0, right: 0,
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          boxShadow: [
            BoxShadow(
              color: _kMapShadow.withOpacity(0.20),
              blurRadius: 24,
              offset: const Offset(0, -2),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Drag handle pill
            GestureDetector(
              onTap: () => setState(() => _sheetExpanded = !_sheetExpanded),
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Container(
                  width: 36, height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),

            // map-app style ETA row — always visible
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // X (close) button
                  GestureDetector(
                    onTap: () {
                      if (_navigationStarted) {
                        _postRouteStatusSummary();
                      }
                      Navigator.of(context).pop();
                    },
                    child: Container(
                      width: 46, height: 46,
                      decoration: BoxDecoration(
                        color: AppColors.neutralBg,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.divider, width: 1),
                      ),
                      child: Icon(Icons.close_rounded,
                          color: AppColors.textSecondary, size: 22),
                    ),
                  ),
                  const SizedBox(width: 12),

                  // ETA info (center)
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setState(
                              () => _sheetExpanded = !_sheetExpanded),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Duration — bold orange like a map app
                          // v10.11 (run 1 SC10): no "—" / made-up ETA when the route has no duration
                          Text(
                            _totalDuration.isNotEmpty
                                ? _totalDuration
                                : _waypoints.isEmpty ? 'Route' : '${_waypoints.length} ${_waypoints.length == 1 ? 'stop' : 'stops'}',
                            style: TextStyle(
                              color: AppColors.warning,
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
                              height: 1.1,
                            ),
                          ),
                          const SizedBox(height: 2),
                          // Distance · ETA time
                          Text(
                            [
                              if (_totalDistance.isNotEmpty) _totalDistance,
                              if (_totalDuration.isNotEmpty) 'arrive ${_etaString()}',
                            ].join(' · '),
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(width: 12),
                  // Route options button
                  // v10.11 (run 1 SC9): spinner while recalculating, then a toast
                  Tooltip(
                    message: 'Recalculate route',
                    child: GestureDetector(
                      onTap: _isLoadingRoute ? null : _recalculate,
                      child: Container(
                        width: 46, height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: AppColors.neutralBg,
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.divider, width: 1),
                        ),
                        child: _isLoadingRoute
                            ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: AppColors.textSecondary))
                            : Icon(Icons.alt_route_rounded, color: AppColors.textSecondary, size: 22),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Collapsible expanded content
            AnimatedCrossFade(
              duration: const Duration(milliseconds: 220),
              crossFadeState: _sheetExpanded
                  ? CrossFadeState.showFirst
                  : CrossFadeState.showSecond,
              firstChild:  _buildSheetContent(bottomPad),
              secondChild: SizedBox(
                width: double.infinity,
                height: bottomPad + 4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // v10.11 (run 1 SC3/SC4): one accepted tap per 1.2 s, no start while not clocked in,
  // and Stop asks first (it ends the on-route record).
  DateTime? _lastNavTap;
  bool _navTapBusy = false;

  Future<void> _onActionTap() async {
    final now = DateTime.now();
    if (_navTapBusy || !acceptNavTap(_lastNavTap, now)) return;
    _lastNavTap = now;
    _navTapBusy = true;
    try {
      if (!_navigationStarted) {
        var clockedIn = false;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          clockedIn = prefs.getBool('isClockedIn') ?? false;
        } catch (_) {}
        if (!mounted) return;
        if (!clockedIn) {
          AppToast.show('Clock in on Home first, then start the route.', title: 'Not clocked in', tone: ToastTone.warning);
          return;
        }
      } else {
        final stop = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Stop navigation?'),
            content: const Text('Your time on and off the route is saved when you stop.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep going')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.error, foregroundColor: AppColors.textOnDark),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Stop'),
              ),
            ],
          ),
        );
        if (stop != true || !mounted) return;
      }
      _toggleNavigation();
    } finally {
      _navTapBusy = false;
      _lastNavTap = DateTime.now();
    }
  }

  void _toggleNavigation() {
    final wasStarted = _navigationStarted;
    setState(() {
      _navigationStarted = !_navigationStarted;
      if (_navigationStarted) {
        _followUser  = true;
        _currentZoom = 16.0;
        if (_userLocation != null) {
          _mapCtrl.move(_userLocation!, 16.0);
        } else {
          _mapCtrl.move(_origin, 16.0);
        }
        // Reset on/off-route tracking for a fresh session
        _summarySent = false;   // Audit 23 Oct (F7-01)
        _onRouteDuration  = Duration.zero;
        _offRouteDuration = Duration.zero;
        _lastOnRouteFlag  = _routeStatus?.isOnRoute;
        _destinationReached = false;
        for (final wp in _waypoints) {
          wp.visited = false;
        }

        // Start ticking on/off-route durations every second
        _routeStatusTimer?.cancel();
        _routeStatusTimer = Timer.periodic(
          const Duration(seconds: 1),
              (_) => _tickRouteStatusDuration(),
        );
      } else {
        _fitAll();
        _routeStatusTimer?.cancel();
        _routeStatusTimer = null;
      }
    });

    // Navigation just stopped → post on-route/off-route summary
    if (wasStarted && !_navigationStarted) {
      _postRouteStatusSummary();
    }
  }

  Future<void> _recalculate() async {
    await _fetchOsrmRoute();
    if (!mounted) return;
    if (_warningMsg != null) {
      AppToast.show(_warningMsg!, title: 'Route not recalculated', tone: ToastTone.warning);
    } else {
      AppToast.show('The route was recalculated.', tone: ToastTone.success);
    }
  }

  // ETA arrival time string
  String _etaString() {
    final now = DateTime.now();
    // Try to parse duration from _totalDuration (e.g. "25 mins", "1 hr 10 mins")
    int minutes = 0;
    final durStr = _totalDuration.toLowerCase();
    final hrMatch  = RegExp(r'(\d+)\s*h').firstMatch(durStr);
    final minMatch = RegExp(r'(\d+)\s*m').firstMatch(durStr);
    if (hrMatch  != null) minutes += int.parse(hrMatch.group(1)!)  * 60;
    if (minMatch != null) minutes += int.parse(minMatch.group(1)!);
    final eta = now.add(Duration(minutes: minutes));
    return AppDateFmt.time(eta); // UI (15 Oct): AppDateFmt
  }

  Widget _buildSheetContent(double bottomPad) {
    final visitedCount = _waypoints.where((w) => w.visited).length;
    final totalStops   = _waypoints.length;

    return Padding(
      padding: EdgeInsets.only(
          left: 18, right: 18, bottom: bottomPad + 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [

          // ── Route header ─────────────────────────────────────────────
          Row(
            children: [
              Container(
                width: 4, height: 22,
                decoration: BoxDecoration(
                  color: _navBlue,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _routeName,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // Stop progress badge
              if (totalStops > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.tealDarkLt,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: _navBlue.withOpacity(0.3), width: 1),
                  ),
                  child: Text(
                    '$visitedCount / $totalStops stops',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _navBlue,
                    ),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 12),

          // ── Stats row ────────────────────────────────────────────────
          Row(
            children: [
              if (_totalDistance.isNotEmpty)
                _StatPill(
                  icon:  Icons.straighten_rounded,
                  label: _totalDistance,
                  color: _teal,
                ),
              if (_totalDistance.isNotEmpty && _totalDuration.isNotEmpty)
                const SizedBox(width: 8),
              if (_totalDuration.isNotEmpty)
                _StatPill(
                  icon:  Icons.schedule_rounded,
                  label: _totalDuration,
                  color: AppColors.tealMid,
                ),
              if (_totalDuration.isNotEmpty)
                const SizedBox(width: 8),
              _StatPill(
                icon:  _travelIcon,
                label: _travelMode[0].toUpperCase() +
                    _travelMode.substring(1).toLowerCase(),
                color: AppColors.warning,
              ),
            ],
          ),

          const SizedBox(height: 14),

          // ── Stops list ───────────────────────────────────────────────
          if (_waypoints.isNotEmpty || true) ...[
            Container(
              constraints: const BoxConstraints(maxHeight: 200),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    // Origin
                    _StopRow(
                      label:   'Start',
                      address: _originAddress.isNotEmpty
                          ? _originAddress
                          : '${_origin.latitude.toStringAsFixed(4)}, '
                          '${_origin.longitude.toStringAsFixed(4)}',
                      icon:    Icons.my_location_rounded,
                      iconBg:  AppColors.successBg,
                      iconColor: AppColors.success,
                      isFirst: true,
                      isDone:  _navigationStarted,
                    ),

                    // Intermediate waypoints
                    ..._waypoints.map((wp) => _StopRow(
                      label:     'Stop ${wp.index + 1}',
                      address:   stopLineText(name: wp.name, address: wp.address, lat: wp.position.latitude, lng: wp.position.longitude),
                      subLabel:  wp.address.isNotEmpty && wp.name.isNotEmpty
                          ? wp.address
                          : null,
                      icon:      Icons.location_on_rounded,
                      iconBg:    wp.visited
                          ? AppColors.successBg
                          : AppColors.tealDarkLt,
                      iconColor: wp.visited
                          ? AppColors.greenDot
                          : _navBlue,
                      isDone:    wp.visited,
                      stopNumber: wp.index + 1,
                    )),

                    // Destination
                    _StopRow(
                      label:   'Destination',
                      address: _destAddress.isNotEmpty
                          ? _destAddress
                          : '${_destination.latitude.toStringAsFixed(4)}, '
                          '${_destination.longitude.toStringAsFixed(4)}',
                      icon:    Icons.flag_rounded,
                      iconBg:  AppColors.errorBg,
                      iconColor: AppColors.error,
                      isLast:  true,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],

          // ── Action button ────────────────────────────────────────────
          _ActionButton(
            label: _navigationStarted ? 'Stop Navigation' : 'Start Navigation',
            icon:  _navigationStarted
                ? Icons.stop_circle_outlined
                : Icons.navigation_rounded,
            color: _navigationStarted
                ? AppColors.error
                : _navBlue,
            onTap: _onActionTap,

          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Map Marker Widgets
// ═════════════════════════════════════════════════════════════════════════════

class _OriginMarker extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40, height: 40,
      decoration: BoxDecoration(
        color: AppColors.success,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.textOnDark, width: 3),
        boxShadow: [
          BoxShadow(
            color: AppColors.success.withOpacity(0.5),
            blurRadius: 12,
            spreadRadius: 2,
          ),
        ],
      ),
      child: const Icon(Icons.my_location_rounded,
          color: AppColors.textOnDark, size: 20),
    );
  }
}

class _DestinationMarker extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 40, height: 40,
          decoration: BoxDecoration(
            color: AppColors.error,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.textOnDark, width: 3),
            boxShadow: [
              BoxShadow(
                color: AppColors.error.withOpacity(0.50),
                blurRadius: 12,
                spreadRadius: 2,
              ),
            ],
          ),
          child: const Icon(Icons.flag_rounded,
              color: AppColors.textOnDark, size: 20),
        ),
        Container(
          width: 3, height: 12,
          decoration: BoxDecoration(
            color: AppColors.error,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    );
  }
}

class _WaypointMarker extends StatelessWidget {
  final int  index;
  final bool visited;
  const _WaypointMarker({required this.index, required this.visited});

  @override
  Widget build(BuildContext context) {
    final bg    = visited ? AppColors.greenDot : AppColors.tealLight;
    final label = index.toString();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 34, height: 34,
          decoration: BoxDecoration(
            color: bg,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.textOnDark, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: bg.withOpacity(0.45),
                blurRadius: 8,
                spreadRadius: 1,
              ),
            ],
          ),
          child: visited
              ? const Icon(Icons.check_rounded,
              color: AppColors.textOnDark, size: 16)
              : Center(
            child: Text(
              label,
              style: const TextStyle(
                color: AppColors.textOnDark,
                fontSize: 13,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
        Container(
          width: 2.5, height: 10,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    );
  }
}

class _UserLocationMarker extends StatelessWidget {
  final Animation<double> pulse;
  const _UserLocationMarker({required this.pulse});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: pulse,
      builder: (_, __) => Stack(
        alignment: Alignment.center,
        children: [
          // Pulse ring
          Container(
            width:  48 * pulse.value,
            height: 48 * pulse.value,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _kUserDotBlue.withOpacity(0.15),
              border: Border.all(
                color: _kUserDotBlue.withOpacity(0.35),
                width: 1.5,
              ),
            ),
          ),
          // Dot
          Container(
            width: 20, height: 20,
            decoration: BoxDecoration(
              color: _kUserDotBlue,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.textOnDark, width: 3),
              boxShadow: [
                BoxShadow(
                  color: _kUserDotBlue.withOpacity(0.50),
                  blurRadius: 8,
                  spreadRadius: 2,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// UI Components
// ═════════════════════════════════════════════════════════════════════════════

// map-app style white circular button
class _GmapsCircleBtn extends StatelessWidget {
  final IconData     icon;
  final Color        iconColor;
  final VoidCallback onTap;
  const _GmapsCircleBtn({
    required this.icon,
    required this.iconColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 48, height: 48,
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: _kMapShadow.withOpacity(0.20),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Icon(icon, color: iconColor, size: 22),
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  final IconData icon;
  final String   label;
  final Color    color;
  const _StatPill({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.28), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _StopRow extends StatelessWidget {
  final String   label;
  final String   address;
  final String?  subLabel;
  final IconData icon;
  final Color    iconBg;
  final Color    iconColor;
  final bool     isFirst;
  final bool     isLast;
  final bool     isDone;
  final int?     stopNumber;

  const _StopRow({
    required this.label,
    required this.address,
    required this.icon,
    required this.iconBg,
    required this.iconColor,
    this.subLabel,
    this.isFirst  = false,
    this.isLast   = false,
    this.isDone   = false,
    this.stopNumber,
  });

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Left: icon + connector line
          SizedBox(
            width: 40,
            child: Column(
              children: [
                Container(
                  width: 30, height: 30,
                  decoration: BoxDecoration(
                    color: iconBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: isDone && !isLast && !isFirst
                      ? const Icon(Icons.check_rounded,
                      size: 14, color: AppColors.greenDot)
                      : Icon(icon, size: 14, color: iconColor),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      decoration: BoxDecoration(
                        color: isDone
                            ? AppColors.greenDot.withOpacity(0.4)
                            : AppColors.divider,
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Right: text
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(
                  left: 8, bottom: 10, top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textMuted,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    address,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isDone && !isFirst
                          ? AppColors.textMuted
                          : AppColors.textPrimary,
                      decoration: isDone && !isFirst && !isLast
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                  if (subLabel != null && subLabel!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subLabel!,
                      style: TextStyle(
                        fontSize: 10,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String       label;
  final IconData     icon;
  final Color        color;
  final VoidCallback onTap;
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 50,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [color, Color.lerp(color, _kMapShadow, 0.35)!],
            begin: Alignment.topLeft,
            end:   Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(999),
          boxShadow: [
            BoxShadow(
              color: color.withOpacity(0.35),
              blurRadius: 18,
              spreadRadius: -6,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: AppColors.textOnDark, size: 18),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                color: AppColors.textOnDark,
                fontSize: 14,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

