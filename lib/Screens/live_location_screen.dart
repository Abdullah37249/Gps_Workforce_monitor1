// ═══════════════════════════════════════════════════════════════════════════
// live_location_screen.dart — Live location (24 Oct, owner): the employee sees where they are now
// and the path this shift has recorded (WfShiftTrail). Replaces the old iPhone app's "Live Tracking"
// web page, which read the old server. Nothing here is sent anywhere.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart' show WfMaps, WfMapSession;
import '../Services/wf_location_settings.dart';
import '../Services/wf_shift_trail.dart';
import '../ui/app_ui.dart';

const Color _kDot = Color(0xFF2F80ED);

/// Pure: the path's length in metres.
double trailMetres(List<TrailPoint> t) {
  const d = Distance();
  var m = 0.0;
  for (var i = 1; i < t.length; i++) {
    m += d.as(LengthUnit.Meter, LatLng(t[i - 1].lat, t[i - 1].lng), LatLng(t[i].lat, t[i].lng));
  }
  return m;
}

/// Pure: "850 m" / "12.4 km".
String trailDistanceText(double m) => m < 1000 ? '${m.round()} m' : '${(m / 1000).toStringAsFixed(1)} km';

class LiveLocationScreen extends StatefulWidget {
  const LiveLocationScreen({super.key});

  @override
  State<LiveLocationScreen> createState() => _LiveLocationScreenState();
}

class _LiveLocationScreenState extends State<LiveLocationScreen> {
  final MapController _map = MapController();
  WfMapSession? _session;
  Position? _me;
  List<TrailPoint> _trail = const [];
  StreamSubscription<Position>? _sub;
  Timer? _poll;
  bool _mapReady = false, _fitted = false, _follow = true;

  @override
  void initState() {
    super.initState();
    WfMaps.open().then((s) { if (mounted) setState(() => _session = s); });
    _loadTrail();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _loadTrail());
    _startPosition();
  }

  Future<void> _loadTrail() async {
    final t = await WfShiftTrail.current();
    if (!mounted) return;
    setState(() => _trail = t);
    _fitOnce();
  }

  Future<void> _startPosition() async {
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) setState(() => _me = last);
      Future.delayed(const Duration(seconds: 4), () { if (mounted) _fitOnce(force: true); });
      _sub = Geolocator.getPositionStream(
        locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, distanceFilter: 3),
      ).listen((p) {
        if (!mounted) return;
        setState(() => _me = p);
        if (_fitted && _follow) {
          try { _map.move(LatLng(p.latitude, p.longitude), _map.camera.zoom); } catch (_) {}
        }
        _fitOnce();
      }, onError: (_) {});
    } catch (_) {}
  }

  @override
  void dispose() {
    _sub?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  void _fitOnce({bool force = false}) {
    if (_fitted || !_mapReady || (_me == null && _trail.isEmpty && !force)) return;
    _fitted = true;
    _fit();
  }

  /// The view takes in the path and the dot.
  void _fit() {
    _follow = true;
    final pts = <LatLng>[
      for (final p in _trail) LatLng(p.lat, p.lng),
      if (_me != null) LatLng(_me!.latitude, _me!.longitude),
    ];
    if (pts.isEmpty) return;
    try {
      if (pts.length == 1) {
        _map.move(pts.first, 16);
      } else {
        _map.fitCamera(CameraFit.coordinates(coordinates: pts, padding: const EdgeInsets.all(48), maxZoom: 17));
      }
    } catch (_) {}
  }

  String _time(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  @override
  Widget build(BuildContext context) {
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Location',
        title: 'Live location',
        compact: true,
        leading: BannerBackButton(onTap: () => Navigator.pop(context)),
        action: BannerIconButton(icon: Icons.my_location_rounded, tooltip: 'Show me and my path', onTap: _fit),
      ),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: _summary()),
        Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 12 + MediaQuery.of(context).padding.bottom),
            child: ClipRRect(borderRadius: BorderRadius.circular(20), child: _mapView()),
          ),
        ),
      ]),
    );
  }

  Widget _summary() {
    final String text;
    final IconData icon;
    if (_trail.isEmpty) {
      icon = Icons.info_outline_rounded;
      text = _me == null ? 'Finding your location…' : 'Your path shows here while you’re clocked in';
    } else {
      icon = Icons.route_rounded;
      text = 'Since ${_time(_trail.first.atMs)} · ${trailDistanceText(trailMetres(_trail))} · '
          'last point ${_time(_trail.last.atMs)}';
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Icon(icon, color: AppColors.primary, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary))),
      ]),
    );
  }

  Widget _mapView() {
    final s = _session;
    final me = _me == null ? null : LatLng(_me!.latitude, _me!.longitude);
    final path = [for (final p in _trail) LatLng(p.lat, p.lng)];
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: me ?? (path.isNotEmpty ? path.last : const LatLng(31.5204, 74.3587)),
        initialZoom: 15,
        backgroundColor: AppColors.neutralBg,
        onMapReady: () {
          _mapReady = true;
          WidgetsBinding.instance.addPostFrameCallback((_) => _fitOnce());
        },
        // moving the map by hand stops following the dot until "Show me" is tapped
        onPositionChanged: (_, hasGesture) { if (hasGesture) _follow = false; },
      ),
      children: [
        if (s != null)
          TileLayer(
            urlTemplate: s.tileUrl,
            tileProvider: NetworkTileProvider(headers: s.headers, silenceExceptions: true),
            userAgentPackageName: 'com.metaxperts.gps_workforce',
            maxZoom: 19,
          ),
        if (path.length >= 2)
          PolylineLayer(polylines: [
            Polyline(points: path, strokeWidth: 4, color: AppColors.primary.withValues(alpha: 0.85)),
          ]),
        CircleLayer(circles: [
          if (me != null && _me!.accuracy > 0)
            CircleMarker(
              point: me,
              radius: _me!.accuracy,
              useRadiusInMeter: true,
              color: _kDot.withValues(alpha: 0.12),
              borderColor: _kDot.withValues(alpha: 0.4),
              borderStrokeWidth: 1,
            ),
        ]),
        MarkerLayer(markers: [
          if (path.isNotEmpty)
            Marker(
              point: path.first,
              width: 16, height: 16,
              child: Container(decoration: BoxDecoration(color: AppColors.success, shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2.5))),
            ),
          if (me != null)
            Marker(
              point: me,
              width: 22, height: 22,
              child: Container(
                decoration: BoxDecoration(
                  color: _kDot,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                ),
              ),
            ),
        ]),
        if (s?.note != null)
          Align(
            alignment: Alignment.bottomLeft,
            child: Container(
              margin: const EdgeInsets.all(6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              color: Colors.white70,
              child: Text(s!.note!, style: const TextStyle(fontSize: 10, color: Colors.black87)),
            ),
          ),
      ],
    );
  }
}
