// ═════════════════════════════════════════════════════════════════════════════
// wf_sites.dart — owner (17 Oct): employees (and timekeepers for their crew) see their allocated
// work sites on a map, and whether they are inside or how far outside, BEFORE clocking in.
//
// A site is a /config location {id, name, address, shape, eventsToday} (circle / polygon /
// rectangle). The rule is the server's own (MOBILE_API.md "Inside or outside before clocking in",
// Work-Force 17 Oct): accuracy above gpsRules.maxAccuracyM → GPS too weak (no distance); inside the
// shape → inside; else the shortest distance to the shape, allowed when it is at most
// min(gpsRules.edgeToleranceM, accuracyM) ("at the edge"); otherwise outside by that distance.
// Pure apart from [WfSites.mine]. Directions open the Google Maps app (a plain link — free).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:math' as math;

import 'wf_api.dart';
import 'wf_geo_fence.dart';

class Site {
  final String id, name, address;
  final Map<String, dynamic> shape;   // normalised (WfGeoFence.normalise)
  /// The events this site is allocated for today (null = not said: every event counts).
  final List<String>? eventsToday;
  const Site({required this.id, required this.name, this.address = '', required this.shape, this.eventsToday});

  /// May [event] (clock_in, clock_out …) be judged against this site today?
  bool forToday(String event) => eventsToday == null || eventsToday!.contains(event);

  /// From a /config location (or a crew row fence {locationId, name, shape}); null when unreadable.
  static Site? from(Map m) {
    final raw = m['shape'] is Map ? m['shape'] as Map : m;
    final shape = WfGeoFence.normalise(raw);
    if (shape == null) return null;
    return Site(
      id: '${m['id'] ?? m['locationId'] ?? ''}',
      name: '${m['name'] ?? m['locationName'] ?? 'Work site'}'.trim(),
      address: '${m['address'] ?? ''}'.trim(),
      shape: shape,
      eventsToday: (m['eventsToday'] ?? m['events']) is List
          ? [for (final e in (m['eventsToday'] ?? m['events']) as List) '$e']
          : null,
    );
  }

  String get type => '${shape['type']}';

  /// The outline as points (circle: none — use [center] + [radiusM]).
  List<GeoPt> get outline {
    switch (type) {
      case 'polygon':
        return WfGeoFence.points(shape['coordinates']) ?? const [];
      case 'rectangle':
        final ne = WfGeoFence.point(shape['ne']), sw = WfGeoFence.point(shape['sw']);
        if (ne == null || sw == null) return const [];
        return [(lat: ne.lat, lng: sw.lng), ne, (lat: sw.lat, lng: ne.lng), sw];
    }
    return const [];
  }

  /// The middle of the site (circle centre, else the average of the outline).
  GeoPt get center {
    if (type == 'circle') return WfGeoFence.point(shape['center'])!;
    final o = outline;
    if (o.isEmpty) return (lat: 0, lng: 0);
    return (lat: o.map((p) => p.lat).reduce((a, b) => a + b) / o.length, lng: o.map((p) => p.lng).reduce((a, b) => a + b) / o.length);
  }

  double get radiusM => type == 'circle' ? (shape['radiusM'] as num).toDouble() : 0;

  /// Google Maps directions to the site (free: opens the Maps app, or the browser without it).
  Uri get directions => Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${center.lat},${center.lng}');
}

enum SiteState { inside, atEdge, outside, notPrecise, unknown }

class SiteCheck {
  final Site site;
  final SiteState state;
  final double? outsideM;    // metres to the edge when outside
  final double? accuracyM;
  const SiteCheck(this.site, this.state, {this.outsideM, this.accuracyM});

  /// "You're inside" · "120 m outside" · "Position not precise yet (±80 m)" · "Finding your position…"
  String line({String who = 'You'}) => switch (state) {
        // owner (17 Oct): plain words — the edge allowance is simply "here"
        SiteState.inside || SiteState.atEdge => who == 'You' ? 'You’re here' : '$who here',
        SiteState.outside => '${distanceText(outsideM ?? 0)} away',
        SiteState.notPrecise => 'Waiting for better GPS (±${(accuracyM ?? 0).round()} m)',
        SiteState.unknown => 'Finding your location…',
      };
}

/// "350 m" / "1.2 km".
String distanceText(double m) => m >= 1000 ? '${(m / 1000).toStringAsFixed(1)} km' : '${m.round()} m';

abstract final class WfSites {
  /// /config.gpsRules (defaults as the server's): above maxAccuracyM the GPS is too weak to judge;
  /// up to min(edgeToleranceM, accuracy) outside the shape is still allowed.
  static double maxAccuracyM = 100, edgeToleranceM = 30;

  /// Pure: where ([lat], [lng], ±[accuracyM]) stands against [site] — the server's rule.
  static SiteCheck check(Site site, double? lat, double? lng, {double? accuracyM, double? maxAccuracy, double? edgeTolerance}) {
    if (lat == null || lng == null) return SiteCheck(site, SiteState.unknown);
    final maxAcc = maxAccuracy ?? maxAccuracyM, edge = edgeTolerance ?? edgeToleranceM;
    if (accuracyM != null && accuracyM > maxAcc) return SiteCheck(site, SiteState.notPrecise, accuracyM: accuracyM);
    final inside = WfGeoFence.inside(site.shape, lat, lng, orderCorners: false);
    if (inside == true) return SiteCheck(site, SiteState.inside, outsideM: 0, accuracyM: accuracyM);
    if (inside == null) return SiteCheck(site, SiteState.unknown, accuracyM: accuracyM);
    final d = distanceToEdge(site, lat, lng);
    final allowed = d <= math.min(edge, accuracyM ?? edge);
    return SiteCheck(site, allowed ? SiteState.atEdge : SiteState.outside, outsideM: d, accuracyM: accuracyM);
  }

  /// Pure: inside or at the edge — the server would accept the clock-in here.
  static bool allowed(SiteCheck c) => c.state == SiteState.inside || c.state == SiteState.atEdge;

  /// Pure: metres from a point outside [site] to its edge (0 inside).
  static double distanceToEdge(Site site, double lat, double lng) {
    if (site.type == 'circle') {
      final c = site.center;
      return math.max(0, WfGeoFence.metres(lat, lng, c.lat, c.lng) - site.radiusM);
    }
    final o = site.outline;
    if (o.length < 2) return WfGeoFence.metres(lat, lng, site.center.lat, site.center.lng);
    var best = double.infinity;
    for (var i = 0; i < o.length; i++) {
      best = math.min(best, _toSegment(lat, lng, o[i], o[(i + 1) % o.length]));
    }
    return best;
  }

  /// Metres from a point to a segment (local flat projection — fine for site sizes).
  static double _toSegment(double lat, double lng, GeoPt a, GeoPt b) {
    const mLat = 111320.0;
    final mLng = 111320.0 * math.cos(lat * math.pi / 180);
    final ax = (a.lng - lng) * mLng, ay = (a.lat - lat) * mLat;
    final bx = (b.lng - lng) * mLng, by = (b.lat - lat) * mLat;
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    final t = len2 == 0 ? 0.0 : (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0);
    final px = ax + t * dx, py = ay + t * dy;
    return math.sqrt(px * px + py * py);
  }

  /// Pure: the check that matters most — inside any, else the nearest outside, else the first.
  static SiteCheck? best(List<SiteCheck> checks) {
    if (checks.isEmpty) return null;
    final inside = checks.where((c) => c.state == SiteState.inside);
    if (inside.isNotEmpty) return inside.first;
    final edge = checks.where((c) => c.state == SiteState.atEdge);
    if (edge.isNotEmpty) return edge.first;
    final outside = checks.where((c) => c.state == SiteState.outside).toList()
      ..sort((a, b) => (a.outsideM ?? 0).compareTo(b.outsideM ?? 0));
    return outside.isNotEmpty ? outside.first : checks.first;
  }

  /// prod test (19 Oct): Home says "Leaving your work location?" only when the fix is good and
  /// the employee is outside EVERY allocated site by more than the edge tolerance (state outside);
  /// inside / at the edge / weak GPS / no sites → false (the map's "You're at …" agrees).
  static bool suggestLeaving(List<SiteCheck> checks) =>
      checks.isNotEmpty && checks.every((c) => c.state == SiteState.outside);

  // ── Timekeeper (Work-Force 17 Oct): a crew person is judged with the TIMEKEEPER's position ──

  /// Pure: the sites a crew [row] person is judged against for [event] — geofencing: true → the
  /// fences[] holding the event (inside any one is enough); else site_check → the site fence.
  static List<Site> personSites(Map row, {String event = 'clock_in'}) {
    if (row['geofencing'] == true) {
      return [
        for (final f in (row['fences'] as List? ?? const []))
          if (f is Map) if (Site.from(f) case final s?) if (s.forToday(event)) s,
      ];
    }
    final f = row['site_fence'];
    if (!WfGeoFence.siteCheckOn(row['site_check']) || f is! Map) return const [];
    // the site's real name (the fence itself carries none): check_site_name / site_name
    final named = {...f, 'name': f['name'] ?? row['check_site_name'] ?? row['site_name'] ?? 'Work site'};
    final s = Site.from(f['shape'] is Map ? named : {...named, 'shape': {'type': 'circle', 'center': f, 'radiusM': f['radiusM'] ?? f['radius_m'] ?? f['radius']}});
    return s == null ? const [] : [s];
  }

  /// Pure: the person's location rule in words — "Geofence on · 2 allowed sites",
  /// "Site check · MetaXperts" (refuse) / "Site check (flag only) · …", or "No geofence".
  static String personRule(Map row) {
    if (row['geofencing'] == true) {
      final n = personSites(row).length;
      return 'Geofence on · $n allowed site${n == 1 ? '' : 's'}';
    }
    if (WfGeoFence.siteCheckOn(row['site_check'])) {
      final name = '${row['check_site_name'] ?? row['site_name'] ?? (row['site_fence'] is Map ? (row['site_fence'] as Map)['name'] : null) ?? 'their site'}';
      return '${'${row['site_check']}'.toLowerCase() == 'flag' ? 'Site check (flag only)' : 'Site check'} · $name';
    }
    return 'No geofence';
  }

  /// Pure: geofence / site check / none — for the counts above the crew list.
  static String personKind(Map row) =>
      row['geofencing'] == true ? 'geofence' : (WfGeoFence.siteCheckOn(row['site_check']) ? 'site' : 'none');

  /// Pure: where the timekeeper stands for this person — geofenced: the employee rule; site
  /// check: within min(accuracy, 100) m of the shape, never "GPS too weak".
  static SiteCheck? personCheck(Map row, double? lat, double? lng, {double? accuracyM, String event = 'clock_in'}) {
    final sites = personSites(row, event: event);
    if (sites.isEmpty) return null;
    final geo = row['geofencing'] == true;
    return best([
      for (final s in sites)
        geo
            ? check(s, lat, lng, accuracyM: accuracyM)
            : check(s, lat, lng, accuracyM: accuracyM, maxAccuracy: double.infinity, edgeTolerance: 100),
    ]);
  }

  /// The employee's own sites from the cached /config (Work-Force: /config.locations holds only
  /// the employee's allocated / planned-visit sites); also reads gpsRules.
  static Future<List<Site>> mine() async {
    final cfg = await WfConfig.cached();
    final rules = cfg?['gpsRules'];
    if (rules is Map) {
      maxAccuracyM = WfGeoFence.number(rules['maxAccuracyM']) ?? maxAccuracyM;
      edgeToleranceM = WfGeoFence.number(rules['edgeToleranceM']) ?? edgeToleranceM;
    }
    return [
      for (final l in (cfg?['locations'] as List? ?? const []))
        if (l is Map) if (Site.from(l) case final s?) s,
    ];
  }
}
