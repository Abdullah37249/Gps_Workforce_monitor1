// ═════════════════════════════════════════════════════════════════════════════
// site_map_screen.dart — owner (17 Oct): "show them their location and the locations assigned to
// them, so they can see they are inside or outside" — employees for their own sites, timekeepers
// for a wager's sites (measured from the timekeeper's own position, who marks on their behalf).
//
// The phone's live position (blue dot + its accuracy circle), each site in its real shape (green
// when inside), a dashed line to the nearest site when outside, and per site: status, distance and
// Directions (the Google Maps app — a plain link, free). Opening the map is one map view on our
// server (WfMaps.open); without tiles the shapes and distances still show.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart' show WfMaps, WfMapSession;
import '../Services/wf_sites.dart';
import '../ui/app_ui.dart';

class SiteMapScreen extends StatefulWidget {
  final List<Site> sites;
  final String title;
  /// Whose position the dot is ("You"; a timekeeper sees a wager's sites from their own position).
  final String subtitle;
  /// A timekeeper looking at a crew person's sites: the wording names them ("Danny can be marked here").
  final String? personName;
  const SiteMapScreen({super.key, required this.sites, this.title = 'My work sites', this.subtitle = 'Your position and your sites', this.personName});

  @override
  State<SiteMapScreen> createState() => _SiteMapScreenState();
}

class _SiteMapScreenState extends State<SiteMapScreen> {
  final MapController _map = MapController();
  WfMapSession? _session;
  Position? _me;
  StreamSubscription<Position>? _sub;
  bool _mapReady = false, _fitted = false;
  Site? _focus;   // the site tapped in the list (null = the one that matters)

  @override
  void initState() {
    super.initState();
    WfMaps.open().then((s) { if (mounted) setState(() => _session = s); });
    _startPosition();
  }

  Future<void> _startPosition() async {
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) {
        setState(() => _me = last);
        _fitOnce();
      }
      // no position after 4 s: show the sites anyway (the dot joins when it comes)
      Future.delayed(const Duration(seconds: 4), () { if (mounted) _fitOnce(force: true); });
      _sub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 3),
      ).listen((p) {
        if (!mounted) return;
        setState(() => _me = p);
        _fitOnce();
      }, onError: (_) {});
    } catch (_) {}
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  List<SiteCheck> get _checks => [
        for (final s in widget.sites) WfSites.check(s, _me?.latitude, _me?.longitude, accuracyM: _me?.accuracy),
      ];

  /// The sites a clock-in is judged against today (Work-Force: eventsToday).
  List<SiteCheck> get _todayChecks => [for (final c in _checks) if (c.site.forToday('clock_in')) c];

  LatLng _ll(({double lat, double lng}) p) => LatLng(p.lat, p.lng);

  /// Once: the view takes in every site and the dot.
  /// Once, when there is a position (the site that matters depends on it) — or [force]d.
  void _fitOnce({bool force = false}) {
    if (_fitted || !_mapReady || (_me == null && !force)) return;
    _fitted = true;
    _fit();
  }

  /// The view: the dot and the site that matters (inside, else the nearest) — not every site,
  /// one far away made the shapes too small to see. [site] focuses one site from the list.
  void _fit([Site? site]) {
    _focus = site;
    final focus = site ?? WfSites.best(_todayChecks)?.site ?? WfSites.best(_checks)?.site;
    final focusCheck = focus == null ? null : WfSites.check(focus, _me?.latitude, _me?.longitude, accuracyM: _me?.accuracy);
    final pts = <LatLng>[
      if (focus != null) ...[
        _ll(focus.center),
        for (final p in focus.outline) _ll(p),
        if (focus.type == 'circle') ..._circleBox(focus),
      ],
      // the dot stays in view unless the tapped site is one you're inside
      if (_me != null && (site == null || focusCheck?.state != SiteState.inside)) LatLng(_me!.latitude, _me!.longitude),
    ];
    if (mounted) setState(() {});
    if (pts.isEmpty) return;
    try {
      if (pts.length == 1) {
        _map.move(pts.first, 16);
      } else {
        _map.fitCamera(CameraFit.coordinates(coordinates: pts, padding: const EdgeInsets.all(56), maxZoom: 17));
      }
    } catch (_) {}
  }

  /// Two corners around a circle site, so the whole circle is in view.
  List<LatLng> _circleBox(Site s) {
    final dLat = s.radiusM / 111320.0;
    return [LatLng(s.center.lat - dLat, s.center.lng - dLat), LatLng(s.center.lat + dLat, s.center.lng + dLat)];
  }

  Future<void> _directions(Site s) async {
    try {
      await launchUrl(s.directions, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Color _tone(SiteState st) => switch (st) {
        SiteState.inside || SiteState.atEdge => AppColors.success,
        SiteState.outside => AppColors.warning,
        _ => AppColors.textMuted,
      };

  @override
  Widget build(BuildContext context) {
    final checks = _checks;
    final best = WfSites.best(_todayChecks) ?? WfSites.best(checks);
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Location',
        title: widget.title,
        compact: true,
        leading: BannerBackButton(onTap: () => Navigator.pop(context)),
        action: BannerIconButton(icon: Icons.my_location_rounded, tooltip: 'Me and my site', onTap: () => _fit()),
      ),
      body: Column(children: [
        if (best != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: _statusBanner(best),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ClipRRect(borderRadius: BorderRadius.circular(20), child: _mapView(checks)),
          ),
        ),
        if (_session?.note != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
            child: Text(_session!.note!, style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
          ),
        _siteList(checks),
      ]),
    );
  }

  Widget _statusBanner(SiteCheck c) {
    final tone = _tone(c.state);
    final p = widget.personName;
    final text = switch (c.state) {
      SiteState.inside => p == null ? 'You’re inside ${c.site.name}' : 'You’re at $p’s site ${c.site.name} — $p can be marked here',
      SiteState.atEdge => p == null
          ? 'You’re at the edge of ${c.site.name} (${distanceText(c.outsideM ?? 0)}) — clock-in allowed'
          : 'You’re at the edge of $p’s site ${c.site.name} — $p can be marked here',
      SiteState.outside => p == null
          ? 'You’re ${distanceText(c.outsideM ?? 0)} outside ${c.site.name}'
          : 'You’re ${distanceText(c.outsideM ?? 0)} from $p’s nearest site ${c.site.name} — move closer to mark $p',
      SiteState.notPrecise => 'GPS too weak (±${(c.accuracyM ?? 0).round()} m) — step outside or wait a moment',
      SiteState.unknown => 'Finding your position…',
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Icon(WfSites.allowed(c) ? Icons.check_circle_rounded : Icons.near_me_rounded, color: tone, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary))),
      ]),
    );
  }

  Widget _mapView(List<SiteCheck> checks) {
    final s = _session;
    final me = _me == null ? null : LatLng(_me!.latitude, _me!.longitude);
    final focused = _focus == null ? null : checks.where((c) => c.site == _focus).firstOrNull;
    final nearest = focused ?? WfSites.best(_todayChecks) ?? WfSites.best(checks);
    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: widget.sites.isNotEmpty ? _ll(widget.sites.first.center) : const LatLng(31.5204, 74.3587),
        initialZoom: 15,
        backgroundColor: AppColors.neutralBg,
        onMapReady: () {
          _mapReady = true;
          WidgetsBinding.instance.addPostFrameCallback((_) => _fitOnce());
        },
      ),
      children: [
        if (s != null)
          TileLayer(
            urlTemplate: s.tileUrl,
            tileProvider: NetworkTileProvider(headers: s.headers, silenceExceptions: true),
            userAgentPackageName: 'com.metaxperts.gps_workforce',
            maxZoom: 19,
          ),
        PolygonLayer(polygons: [
          for (final c in checks)
            if (c.site.outline.length >= 3)
              Polygon(
                points: [for (final p in c.site.outline) _ll(p)],
                color: _tone(c.state).withValues(alpha: 0.18),
                borderColor: _tone(c.state),
                borderStrokeWidth: 2.5,
              ),
        ]),
        CircleLayer(circles: [
          for (final c in checks)
            if (c.site.type == 'circle')
              CircleMarker(
                point: _ll(c.site.center),
                radius: c.site.radiusM,
                useRadiusInMeter: true,
                color: _tone(c.state).withValues(alpha: 0.18),
                borderColor: _tone(c.state),
                borderStrokeWidth: 2.5,
              ),
          if (me != null && (_me!.accuracy) > 0)
            CircleMarker(
              point: me,
              radius: _me!.accuracy,
              useRadiusInMeter: true,
              color: const Color(0xFF2F80ED).withValues(alpha: 0.12),
              borderColor: const Color(0xFF2F80ED).withValues(alpha: 0.4),
              borderStrokeWidth: 1,
            ),
        ]),
        if (me != null && nearest != null && nearest.state == SiteState.outside)
          PolylineLayer(polylines: [
            Polyline(
              points: [me, _ll(nearest.site.center)],
              strokeWidth: 3,
              color: AppColors.warning,
              pattern: StrokePattern.dashed(segments: const [10, 8]),
            ),
          ]),
        MarkerLayer(markers: [
          for (final c in checks)
            Marker(
              point: _ll(c.site.center),
              width: 160, height: 34,
              alignment: const Alignment(0, -2.2),   // the name sits above the site, never over the dot
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _tone(c.state))),
                  child: Text(c.site.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                ),
              ),
            ),
          if (me != null)
            Marker(
              point: me,
              width: 22, height: 22,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF2F80ED),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                ),
              ),
            ),
        ]),
      ],
    );
  }

  Widget _siteList(List<SiteCheck> checks) {
    final sorted = [...checks]..sort((a, b) {
        int rank(SiteCheck c) => !c.site.forToday('clock_in') ? 2 : (WfSites.allowed(c) ? 0 : 1);
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : (a.outsideM ?? 0).compareTo(b.outsideM ?? 0);
      });
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.3),
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(16, 10, 16, 12 + MediaQuery.of(context).padding.bottom),
        children: [
          for (final c in sorted)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _fit(c.site),   // fly to this site
              child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              decoration: BoxDecoration(
                color: AppColors.cardBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.divider),
              ),
              child: Row(children: [
                Icon(Icons.place_outlined, color: _tone(c.state), size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c.site.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
                    const SizedBox(height: 2),
                    Text(c.site.forToday('clock_in') ? c.line() : '${c.line()} · not for clock-in today',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600,
                            color: c.site.forToday('clock_in') ? _tone(c.state) : AppColors.textMuted)),
                  ]),
                ),
                TextButton.icon(
                  onPressed: () => _directions(c.site),
                  icon: const Icon(Icons.directions_rounded, size: 18),
                  label: const Text('Directions'),
                ),
              ]),
            ),
            ),
        ],
      ),
    );
  }
}
