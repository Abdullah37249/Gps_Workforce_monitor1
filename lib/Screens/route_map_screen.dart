

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../Services/wf_api.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';

// UI (15 Oct): map-specific colours kept as named local constants (AppColors is not edited).
const Color _kOnMapSoft = Color(0xB3FFFFFF); // soft white text on the teal map header
const Color _kMapNoteText = Color(0xDD000000); // map-tile attribution note text
const Color _kMapShadow38 = Color(0x61000000); // text shadow over map
const Color _kMapShadow26 = Color(0x42000000); // text shadow over map
const Color _kMapShadow = Color(0xFF000000); // drop shadows over the map

// ── v10.10 (test run 1, SC5) — readable route details ──────────────────────
// The sheet showed the route's raw id ("b3efb74d-…"), the raw mode "DRIVING" and the start /
// destination as raw lat, lng, and drew 2 pins for a route with 3 stops.

/// "driving" / "DRIVING" → "Driving".
String routeModeLabel(String? mode) {
  final m = (mode ?? '').trim().toLowerCase();
  if (m == 'walking' || m == 'walk') return 'Walking';
  if (m == 'cycling' || m == 'cycle' || m == 'bicycling') return 'Cycling';
  if (m == 'two_wheeler' || m == 'motorcycle' || m == 'bike') return 'Motorbike';
  return 'Driving';
}

/// The route's code for people ("RTE-0001"); never the internal id. Empty when there is none.
String routeCodeLabel(Map<String, dynamic> r) {
  final desc = '${r['route_desc'] ?? r['ROUTE_DESC'] ?? r['code'] ?? ''}'.trim();
  return desc == 'null' ? '' : desc;
}

/// A place for people: its address when known, otherwise "lat, lng" with 5 decimals.
String placeLabel(dynamic address, double lat, double lng) {
  final a = '${address ?? ''}'.trim();
  if (a.isNotEmpty && a != 'null') return a;
  return '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}';
}

/// One stop between the start and the destination.
class RouteStop {
  final String name;
  final String address;
  final LatLng point;
  const RouteStop(this.name, this.address, this.point);
}

/// The stops of a route row: `waypoints` is a JSON string (or a list) of
/// {lat, lng, waypoint_name, waypoint_address}. Stops without a position are left out.
List<RouteStop> routeStops(dynamic waypoints) {
  dynamic list = waypoints;
  if (list is String) {
    try {
      list = list.trim().isEmpty ? const [] : jsonDecode(list);
    } catch (_) {
      return const [];
    }
  }
  if (list is! List) return const [];
  final out = <RouteStop>[];
  for (final w in list) {
    if (w is! Map) continue;
    final lat = double.tryParse('${w['lat'] ?? w['LAT'] ?? ''}');
    final lng = double.tryParse('${w['lng'] ?? w['LNG'] ?? ''}');
    if (lat == null || lng == null) continue;
    final name = '${w['waypoint_name'] ?? w['name'] ?? ''}'.trim();
    final address = '${w['waypoint_address'] ?? w['address'] ?? ''}'.trim();
    out.add(RouteStop(name.isEmpty || name == 'null' ? 'Stop ${out.length + 1}' : name,
        address == 'null' ? '' : address, LatLng(lat, lng)));
  }
  return out;
}

class RouteMapScreen extends StatefulWidget {
  /// Full route map from API response.
  /// Expected keys: ROUTE_ID, ROUTE_NAME, ORIGIN_LAT, ORIGIN_LNG,
  ///                DEST_LAT, DEST_LNG, EMP_NAME, ROUTE_COLOR, TRAVEL_MODE
  final Map<String, dynamic> route;

  const RouteMapScreen({super.key, required this.route});

  @override
  State<RouteMapScreen> createState() => _RouteMapScreenState();
}

class _RouteMapScreenState extends State<RouteMapScreen>
    with TickerProviderStateMixin {
  // ── Design tokens ──────────────────────────────────────────────────────
  static Color get _tealDark => AppColors.tealLight;
  static Color get _teal => AppColors.tealLight;

  // ── Controllers ────────────────────────────────────────────────────────
  final MapController _mapController = MapController();

  // ── Parsed route fields ────────────────────────────────────────────────
  late LatLng  _origin;
  late LatLng  _destination;
  late Color   _routeColor;
  late String  _routeName;
  late String  _empName;
  late String  _travelMode;
  late String  _routeCode;
  late String  _originName;
  late String  _destName;
  late List<RouteStop> _stops;

  // ── Routing state ──────────────────────────────────────────────────────
  List<LatLng> _polylinePoints = [];
  bool         _isLoading      = true;
  String?      _warningMsg;
  bool         _panelExpanded  = true;

  // ── Lifecycle ──────────────────────────────────────────────────────────
  /// v7: the opened map (POST /maps/open once per screen open, §12).
  WfMapSession? _mapSession;

  @override
  void initState() {
    super.initState();
    WfMaps.open().then((m) { if (mounted) setState(() => _mapSession = m); });
    _parseRouteData();
    _fetchOsrmRoute();
  }

  // ── Parse API data ─────────────────────────────────────────────────────
  void _parseRouteData() {
    final r = widget.route;
    _origin = LatLng(
      _asDouble(r['ORIGIN_LAT'] ?? r['origin_lat']),
      _asDouble(r['ORIGIN_LNG'] ?? r['origin_lng']),
    );
    _destination = LatLng(
      _asDouble(r['DEST_LAT'] ?? r['dest_lat']),
      _asDouble(r['DEST_LNG'] ?? r['dest_lng']),
    );
    // v10.5 (audit 14): the app's rows use lowercase keys (WfConfig.legacyItems('routes'))
    _routeColor = _parseHexColor(
        (r['ROUTE_COLOR'] ?? r['route_color'])?.toString() ?? '#0C9E8E');
    _routeName  = (r['ROUTE_NAME'] ?? r['route_name'])?.toString()  ?? 'Route';
    _empName    = (r['EMP_NAME'] ?? r['emp_name'])?.toString()    ?? '';
    _travelMode = (r['TRAVEL_MODE'] ?? r['travel_mode'])?.toString() ?? 'DRIVING';
    _routeCode  = routeCodeLabel(r);
    _originName = placeLabel(r['ORIGIN_ADDRESS'] ?? r['origin_address'], _origin.latitude, _origin.longitude);
    _destName   = placeLabel(r['DEST_ADDRESS'] ?? r['dest_address'], _destination.latitude, _destination.longitude);
    _stops      = routeStops(r['WAYPOINTS'] ?? r['waypoints']);
  }

  double _asDouble(dynamic v) =>
      double.tryParse(v?.toString() ?? '') ?? 0.0;

  Color _parseHexColor(String hex) {
    try {
      return Color(
          int.parse('FF${hex.replaceAll('#', '')}', radix: 16));
    } catch (_) {
      return _teal;
    }
  }

  // ── OSRM road routing ──────────────────────────────────────────────────
  Future<void> _fetchOsrmRoute() async {
    if (!mounted) return;
    setState(() {
      _isLoading   = true;
      _warningMsg  = null;
    });

    // Map TRAVEL_MODE → OSRM profile
    final profile = _routeProfile(_travelMode);

    // v10.5 (audit 14): the route's own line from /config (with all its stops), no metered call
    final saved = WfGeo.decodePolyline(widget.route['polyline']?.toString());
    if (saved.length >= 2) {
      _applyPoints([for (final p in saved) LatLng(p[0], p[1])]);
      return;
    }
    // v7: road route through our server (POST /geo/directions), never public OSRM.
    try {
      final route = await WfGeo.directions([
        [_origin.latitude, _origin.longitude],
        for (final s in _stops) [s.point.latitude, s.point.longitude],   // SC5: through every stop
        [_destination.latitude, _destination.longitude],
      ], mode: WfGeo.modeOf(profile));
      if (route.path.length >= 2) {
        _applyPoints([for (final p in route.path) LatLng(p[0], p[1])]);
        return;
      }
      _useStraightLine('Road routing unavailable — showing straight line.');
    } on WfApiError catch (e) {
      debugPrint('⚠️ [RouteMapScreen] directions refused: ${e.code}');
      _useStraightLine(e.code.endsWith('_EXHAUSTED')
          ? 'Your company\'s map actions are used up — showing a straight line.'
          : 'Road routing unavailable — showing straight line.');
    } catch (e) {
      debugPrint('❌ [RouteMapScreen] directions: $e');
      _useStraightLine('Routing service unreachable — showing straight line.');
    }
  }

  String _routeProfile(String mode) {
    final m = mode.toLowerCase();
    if (m == 'walking' || m == 'walk') return 'foot';
    if (m == 'cycling' || m == 'cycle') return 'cycling';
    return 'driving'; // default — most reliable on public OSRM
  }

  void _applyPoints(List<LatLng> pts) {
    if (!mounted) return;
    // Build 94 (prod SM-A075F: LatLng NaN in Crs.checkLatLng): a point without a real position is skipped.
    pts = [for (final p in pts) if (p.latitude.isFinite && p.longitude.isFinite) p];
    setState(() {
      _polylinePoints = pts;
      _isLoading      = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitBounds());
  }

  void _useStraightLine(String warn) {
    if (!mounted) return;
    setState(() {
      _polylinePoints = [_origin, for (final s in _stops) s.point, _destination];
      _isLoading      = false;
      _warningMsg     = warn;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitBounds());
  }

  void _fitBounds() {
    if (_polylinePoints.isEmpty) return;
    try {
      _mapController.fitCamera(
        CameraFit.coordinates(
          coordinates: _polylinePoints,
          padding: const EdgeInsets.fromLTRB(48, 100, 48, 320),
        ),
      );
    } catch (_) {}
  }

  // ── Travel icon ────────────────────────────────────────────────────────
  IconData get _travelIcon {
    final m = _travelMode.toLowerCase();
    if (m == 'walking' || m == 'walk')   return Icons.directions_walk_rounded;
    if (m == 'cycling' || m == 'cycle')  return Icons.directions_bike_rounded;
    return Icons.directions_car_rounded;
  }

  // ══════════════════════════════════════════════════════════════════════
  // BUILD
  // ══════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          // 1. Map (bottom layer)
          _buildMap(),

          // 2. Top gradient app-bar
          _buildTopBar(context),

          // 3. Loading badge
          if (_isLoading) _buildLoadingBadge(context),

          // 4. Warning banner (straight-line fallback notice)
          if (_warningMsg != null && !_isLoading)
            _buildWarningBanner(context),

          // 5. Zoom controls (right side)
          _buildZoomControls(),

          // 6. Bottom route-detail panel
          _buildBottomPanel(context),
        ],
      ),
    );
  }

  // ── 1. Map ─────────────────────────────────────────────────────────────
  Widget _buildMap() {
    return FlutterMap(
      mapController: _mapController,
      options: MapOptions(
        initialCenter: _origin,
        initialZoom: 13.0,
        interactionOptions: const InteractionOptions(
          flags: InteractiveFlag.all,
        ),
      ),
      children: [
        // ── OSM Tile Layer ──────────────────────────────────────────────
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

        // ── Route Polyline (shadow + main) ──────────────────────────────
        if (_polylinePoints.isNotEmpty)
          PolylineLayer(
            polylines: [
              // Shadow
              Polyline(
                points:      _polylinePoints,
                color:       _kMapShadow.withOpacity(0.18),
                strokeWidth: 9.0,
              ),
              // Main route
              Polyline(
                points:      _polylinePoints,
                color:       _routeColor,
                strokeWidth: 5.5,
              ),
            ],
          ),

        // ── Markers ─────────────────────────────────────────────────────
        MarkerLayer(
          markers: [
            // Origin
            Marker(
              point:     _origin,
              width:     46,
              height:    46,
              alignment: Alignment.center,
              child:     _OriginPin(),
            ),
            // SC5: every stop, numbered in order
            for (var i = 0; i < _stops.length; i++)
              Marker(
                point:     _stops[i].point,
                width:     30,
                height:    30,
                alignment: Alignment.center,
                child:     _StopPin(number: i + 1, color: _routeColor),
              ),
            // Destination
            Marker(
              point:     _destination,
              width:     46,
              height:    58,
              alignment: Alignment.bottomCenter,
              child:     _DestinationPin(),
            ),
          ],
        ),
      ],
    );
  }

  // ── 2. Top gradient bar ────────────────────────────────────────────────
  Widget _buildTopBar(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Positioned(
      top: 0, left: 0, right: 0,
      child: Container(
        padding: EdgeInsets.only(
            top: top + 4, bottom: 14, left: 4, right: 4),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end:   Alignment.bottomCenter,
            colors: [
              _tealDark.withOpacity(0.96),
              _tealDark.withOpacity(0.0),
            ],
            stops: const [0.55, 1.0],
          ),
        ),
        child: Row(
          children: [
            // Back button
            // UI (15 Oct): the app-wide banner back button.
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: BannerBackButton(),
            ),

            // Title block
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _routeName,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.textOnDark,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      shadows: [
                        Shadow(color: _kMapShadow38, blurRadius: 6)
                      ],
                    ),
                  ),
                  if (_empName.isNotEmpty)
                    Text(
                      _empName,
                      style: const TextStyle(
                        color: _kOnMapSoft,
                        fontSize: 12,
                        shadows: [
                          Shadow(color: _kMapShadow26, blurRadius: 4)
                        ],
                      ),
                    ),
                ],
              ),
            ),

            // Fit route button
            IconButton(
              icon: const Icon(Icons.fit_screen_rounded,
                  color: AppColors.textOnDark, size: 22),
              onPressed: _fitBounds,
              tooltip: 'Fit route',
            ),
          ],
        ),
      ),
    );
  }

  // ── 3. Loading badge ───────────────────────────────────────────────────
  Widget _buildLoadingBadge(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Positioned(
      top: top + 72, left: 0, right: 0,
      child: Center(
        child: Container(
          padding:
          const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
          decoration: BoxDecoration(
            color: AppColors.cardBg,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                  color: _kMapShadow.withOpacity(0.14),
                  blurRadius: 12,
                  offset: const Offset(0, 3)),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 15, height: 15,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: _teal),
              ),
              const SizedBox(width: 10),
              const Text(
                'Calculating road route…',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── 4. Warning banner ──────────────────────────────────────────────────
  Widget _buildWarningBanner(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Positioned(
      top: top + 72, left: 16, right: 16,
      child: Container(
        padding:
        const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.warning),
          boxShadow: [
            BoxShadow(
                color: _kMapShadow.withOpacity(0.08),
                blurRadius: 8,
                offset: const Offset(0, 2)),
          ],
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded,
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

  // ── 5. Zoom controls ───────────────────────────────────────────────────
  Widget _buildZoomControls() {
    return Positioned(
      right: 14,
      // Float above the bottom panel
      bottom: _panelExpanded ? 310 : 88,
      child: AnimatedSlide(
        offset: Offset.zero,
        duration: const Duration(milliseconds: 260),
        child: Column(
          children: [
            _ZoomBtn(
              icon: Icons.add_rounded,
              onTap: () => _mapController.move(
                  _mapController.camera.center,
                  _mapController.camera.zoom + 1),
            ),
            const SizedBox(height: 6),
            _ZoomBtn(
              icon: Icons.remove_rounded,
              onTap: () => _mapController.move(
                  _mapController.camera.center,
                  _mapController.camera.zoom - 1),
            ),
          ],
        ),
      ),
    );
  }

  // ── 6. Bottom detail panel ─────────────────────────────────────────────
  Widget _buildBottomPanel(BuildContext context) {
    return Positioned(
      bottom: 0, left: 0, right: 0,
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius:
          const BorderRadius.vertical(top: Radius.circular(28)),
          boxShadow: const [
            BoxShadow(
                color: _kMapShadow26,
                blurRadius: 24,
                offset: Offset(0, -4)),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Drag handle ───────────────────────────────────────────
            GestureDetector(
              onTap: () =>
                  setState(() => _panelExpanded = !_panelExpanded),
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  children: [
                    Container(
                      width: 42, height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(height: 4),
                    AnimatedRotation(
                      turns:    _panelExpanded ? 0.0 : 0.5,
                      duration: const Duration(milliseconds: 220),
                      child: Icon(Icons.keyboard_arrow_up_rounded,
                          size: 20, color: AppColors.textMuted),
                    ),
                  ],
                ),
              ),
            ),

            // ── Expandable content ────────────────────────────────────
            AnimatedCrossFade(
              duration: const Duration(milliseconds: 260),
              crossFadeState: _panelExpanded
                  ? CrossFadeState.showFirst
                  : CrossFadeState.showSecond,
              firstChild:  _buildPanelContent(context),
              secondChild: const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPanelContent(BuildContext context) {
    final bottomPad = MediaQuery.of(context).padding.bottom;
    return Padding(
      padding: EdgeInsets.only(
          left: 20, right: 20, bottom: bottomPad + 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Route name + color accent ─────────────────────────────
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 5, height: 24,
                decoration: BoxDecoration(
                  color: _routeColor,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _routeName,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // ── Info chips ────────────────────────────────────────────
          Wrap(
            spacing: 8, runSpacing: 6,
            children: [
              if (_empName.isNotEmpty)
                _Chip(
                    icon: Icons.person_rounded,
                    label: _empName,
                    color: _teal),
              _Chip(
                  icon: _travelIcon,
                  label: routeModeLabel(_travelMode),
                  color: AppColors.tealMid),
              if (_routeCode.isNotEmpty)
                _Chip(
                    icon: Icons.confirmation_number_outlined,
                    label: _routeCode,
                    color: AppColors.textSecondary),
              if (_stops.isNotEmpty)
                _Chip(
                    icon: Icons.place_rounded,
                    label: '${_stops.length} stop${_stops.length == 1 ? '' : 's'}',
                    color: AppColors.textSecondary),
            ],
          ),

          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Divider(height: 1, color: AppColors.divider),
          ),

          // ── Origin ────────────────────────────────────────────────
          _LocationRow(
            icon:   Icons.my_location_rounded,
            color:  AppColors.success,
            title:  'Start Point',
            coords: _originName,
          ),

          // SC5: the stops between, in order (scrolls when there are many)
          if (_stops.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 132),
              child: ListView.separated(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: _stops.length,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (_, i) => _LocationRow(
                  icon: Icons.place_rounded,
                  color: _routeColor,
                  title: _stops[i].name,
                  coords: placeLabel(_stops[i].address, _stops[i].point.latitude, _stops[i].point.longitude),
                ),
              ),
            ),
          ],

          // Dashed connector line
          Padding(
            padding: const EdgeInsets.only(left: 11, top: 5, bottom: 5),
            child: Column(
              children: List.generate(4, (_) => Container(
                width: 2, height: 5,
                margin: const EdgeInsets.only(bottom: 3),
                color: AppColors.border,
              )),
            ),
          ),

          // ── Destination ───────────────────────────────────────────
          _LocationRow(
            icon:   Icons.flag_rounded,
            color:  AppColors.error,
            title:  'Destination',
            coords: _destName,
          ),

          const SizedBox(height: 16),

          // ── Recalculate button ─────────────────────────────────────
          SizedBox(
            width: double.infinity,
            height: 46,
            child: ElevatedButton.icon(
              onPressed: _isLoading ? null : _fetchOsrmRoute,
              icon: _isLoading
                  ? const SizedBox(
                width: 16, height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.textOnDark),
              )
                  : const Icon(Icons.route_rounded, size: 18),
              label: Text(
                  _isLoading ? 'Loading…' : 'Recalculate Route'),
              style: ElevatedButton.styleFrom(
                backgroundColor: _teal,
                foregroundColor: AppColors.textOnDark,
                disabledBackgroundColor: AppColors.border,
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Origin Pin
// ═════════════════════════════════════════════════════════════════════════════
class _OriginPin extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.success,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.textOnDark, width: 2.5),
        boxShadow: [
          BoxShadow(
              color: AppColors.success.withOpacity(0.45),
              blurRadius: 10,
              spreadRadius: 2),
        ],
      ),
      child: const Icon(Icons.my_location_rounded,
          color: AppColors.textOnDark, size: 22),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Destination Pin  (circle + stem)
// ═════════════════════════════════════════════════════════════════════════════
class _DestinationPin extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 38, height: 38,
          decoration: BoxDecoration(
            color: AppColors.error,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.textOnDark, width: 2.5),
            boxShadow: [
              BoxShadow(
                  color: AppColors.error.withOpacity(0.45),
                  blurRadius: 10,
                  spreadRadius: 2),
            ],
          ),
          child: const Icon(Icons.flag_rounded,
              color: AppColors.textOnDark, size: 20),
        ),
        Container(
          width: 2.5, height: 14,
          decoration: BoxDecoration(
            color: AppColors.error,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Zoom Button
// ═════════════════════════════════════════════════════════════════════════════
class _ZoomBtn extends StatelessWidget {
  final IconData    icon;
  final VoidCallback onTap;
  const _ZoomBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 42, height: 42,
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
                color: _kMapShadow.withOpacity(0.20),
                blurRadius: 8,
                offset: const Offset(0, 2)),
          ],
        ),
        child: Icon(icon, size: 22, color: AppColors.tealLight),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Info Chip
// ═════════════════════════════════════════════════════════════════════════════
class _Chip extends StatelessWidget {
  final IconData icon;
  final String   label;
  final Color    color;
  const _Chip({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Location Row
// ═════════════════════════════════════════════════════════════════════════════
class _LocationRow extends StatelessWidget {
  final IconData icon;
  final Color    color;
  final String   title;
  final String   coords;
  const _LocationRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.coords,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24, height: 24,
          decoration: BoxDecoration(
              color: color.withOpacity(0.12),
              shape: BoxShape.circle),
          child: Icon(icon, size: 13, color: color),
        ),
        const SizedBox(width: 10),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary,
                letterSpacing: 0.5,
              ),
            ),
            Text(
              coords,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        )),
      ],
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Stop Pin (numbered, in the route's colour)
// ═════════════════════════════════════════════════════════════════════════════
class _StopPin extends StatelessWidget {
  final int number;
  final Color color;
  const _StopPin({required this.number, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.textOnDark, width: 2),
        boxShadow: [BoxShadow(color: _kMapShadow.withValues(alpha: 0.25), blurRadius: 6)],
      ),
      child: Text('$number', style: const TextStyle(color: AppColors.textOnDark, fontSize: 12, fontWeight: FontWeight.w800)),
    );
  }
}



