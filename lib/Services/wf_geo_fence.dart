import 'dart:convert';
import 'dart:math' as math;

/// A point in degrees.
typedef GeoPt = ({double lat, double lng});

/// The app's ONE "inside the work area" check. Pure functions only — no GPS, no prefs, no UI.
///
/// Reads every shape format the app meets:
///  * the /config location shapes: {type: circle, center{lat,lng}, radiusM}
///    | {type: polygon, coordinates[{lat,lng}]} | {type: rectangle, ne{lat,lng}, sw{lat,lng}};
///  * the legacy location rows: SHAPE_TYPE / shape_type + SHAPE_COORDS / shape_coords (a JSON
///    string or a map, with `coordinates` or `ne`/`sw`), and LAT_IN/lat_in/lat, LNG_IN/lng_in/lng,
///    RADIUS/radius for a circle;
///  * the flat {lat, lng, radiusM | radius_m | radius}.
///
/// Circles use haversine metres, polygons ray casting, rectangles bounds. Each caller keeps its own
/// tolerance: [edgeBufferM] widens rectangles / polygons by that many metres; circles are never
/// widened here (a caller adds accuracy to the radius itself if it wants to).
abstract final class WfGeoFence {
  static const double _earthM = 6371000.0;
  static const double _mPerDegLat = 111320.0;

  /// Haversine distance in metres.
  static double metres(double lat1, double lng1, double lat2, double lng2) {
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.sin(dLng / 2) * math.sin(dLng / 2);
    return 2 * _earthM * math.asin(math.min(1.0, math.sqrt(a)));
  }

  /// A number from a num or a numeric string; null otherwise (NaN / infinity too).
  static double? number(dynamic v) {
    if (v == null) return null;
    final d = v is num ? v.toDouble() : double.tryParse(v.toString().trim());
    return d == null || !d.isFinite ? null : d;
  }

  /// {lat, lng} → a point; null when either is missing or not a number.
  static GeoPt? point(dynamic p) {
    if (p is! Map) return null;
    final a = number(p['lat']), b = number(p['lng']);
    return a == null || b == null ? null : (lat: a, lng: b);
  }

  /// A list of {lat,lng} → points; null when it is not a list or any point is broken.
  static List<GeoPt>? points(dynamic list) {
    if (list is! List) return null;
    final out = <GeoPt>[];
    for (final p in list) {
      final q = point(p);
      if (q == null) return null;
      out.add(q);
    }
    return out;
  }

  /// shape_coords as stored: a JSON string or a map. null when empty or unreadable.
  static Map<String, dynamic>? decodeCoords(dynamic raw) {
    try {
      if (raw is Map) return Map<String, dynamic>.from(raw);
      if (raw is String && raw.trim().isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is Map) return Map<String, dynamic>.from(d);
      }
    } catch (_) {}
    return null;
  }

  /// Inside a circle of [radiusM] round ([cLat], [cLng])? (haversine, edge counts as inside)
  static bool inCircle(double lat, double lng, double cLat, double cLng, double radiusM) =>
      metres(lat, lng, cLat, cLng) <= radiusM;

  /// Inside the rectangle {ne, sw}? null when the corners are missing or broken.
  /// [orderCorners]: take min/max of the corners (so swapped corners still work); off keeps the
  /// strict sw ≤ point ≤ ne test. [edgeBufferM] widens every side by that many metres.
  static bool? inRectangle(double lat, double lng, Map coords, {double edgeBufferM = 0, bool orderCorners = true}) {
    final ne = point(coords['ne']), sw = point(coords['sw']);
    if (ne == null || sw == null) return null;
    var minLat = sw.lat, maxLat = ne.lat, minLng = sw.lng, maxLng = ne.lng;
    if (orderCorners) {
      minLat = math.min(sw.lat, ne.lat);
      maxLat = math.max(sw.lat, ne.lat);
      minLng = math.min(sw.lng, ne.lng);
      maxLng = math.max(sw.lng, ne.lng);
    }
    var bLat = 0.0, bLng = 0.0;
    if (edgeBufferM > 0) {
      final centerLat = (minLat + maxLat) / 2;
      bLat = edgeBufferM / _mPerDegLat;
      bLng = edgeBufferM / (_mPerDegLat * math.cos(centerLat * math.pi / 180.0));
    }
    return lat >= minLat - bLat && lat <= maxLat + bLat && lng >= minLng - bLng && lng <= maxLng + bLng;
  }

  /// Ray casting only: is the point strictly inside [poly]? (fewer than 3 points → false)
  static bool rayCast(double lat, double lng, List<GeoPt> poly) {
    if (poly.length < 3) return false;
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final yi = poly[i].lat, xi = poly[i].lng, yj = poly[j].lat, xj = poly[j].lng;
      if ((yi > lat) != (yj > lat) && lng < (xj - xi) * (lat - yi) / (yj - yi) + xi) inside = !inside;
    }
    return inside;
  }

  /// Metres from the point to the nearest edge of [poly] (flat-plane approximation, fine at
  /// geofence scale). Infinity for an empty list.
  static double edgeMetres(double lat, double lng, List<GeoPt> poly) {
    if (poly.isEmpty) return double.infinity;
    final refLat = poly[0].lat;
    final mLng = _mPerDegLat * math.cos(refLat * math.pi / 180.0);
    var best = double.infinity;
    for (var i = 0, k = poly.length - 1; i < poly.length; k = i++) {
      final a = poly[k], b = poly[i];
      final px = (lng - a.lng) * mLng, py = (lat - a.lat) * _mPerDegLat;
      final dx = (b.lng - a.lng) * mLng, dy = (b.lat - a.lat) * _mPerDegLat;
      final lenSq = dx * dx + dy * dy;
      final t = (lenSq == 0 ? 0.0 : (px * dx + py * dy) / lenSq).clamp(0.0, 1.0);
      final ex = px - dx * t, ey = py - dy * t;
      final d = math.sqrt(ex * ex + ey * ey);
      if (d < best) best = d;
    }
    return best;
  }

  /// Inside the polygon [coordinates] (a list of {lat,lng})? null when the list is broken or has
  /// fewer than 3 points. [edgeBufferM]: a point just outside, within that many metres of an
  /// edge, counts as inside.
  static bool? inPolygon(double lat, double lng, dynamic coordinates, {double edgeBufferM = 0}) {
    final poly = points(coordinates);
    if (poly == null || poly.length < 3) return null;
    if (rayCast(lat, lng, poly)) return true;
    return edgeBufferM > 0 && edgeMetres(lat, lng, poly) <= edgeBufferM;
  }

  static dynamic _first(Map m, List<String> keys) {
    for (final k in keys) {
      if (m[k] != null) return m[k];
    }
    return null;
  }

  /// Any supported format → the /config shape {type, ...}; null when unreadable.
  static Map<String, dynamic>? normalise(Map src) {
    final type = src['type'];
    if (type is String && const {'circle', 'polygon', 'rectangle'}.contains(type.trim().toLowerCase())) {
      final t = type.trim().toLowerCase();
      if (t != 'circle') return {...Map<String, dynamic>.from(src), 'type': t};
      final c = point(src['center']) ?? point(src);
      final r = number(_first(src, const ['radiusM', 'radius_m', 'radius']));
      if (c == null || r == null) return null;
      return {'type': 'circle', 'center': {'lat': c.lat, 'lng': c.lng}, 'radiusM': r};
    }
    final legacyType = _first(src, const ['SHAPE_TYPE', 'shape_type'])?.toString().trim().toLowerCase();
    if (legacyType == 'polygon' || legacyType == 'rectangle') {
      final coords = decodeCoords(_first(src, const ['SHAPE_COORDS', 'shape_coords']));
      if (coords != null) return {...coords, 'type': legacyType};
    }
    // a legacy circle (or a legacy row without usable coords) / the flat {lat, lng, radius}
    final lat = number(_first(src, const ['LAT_IN', 'lat_in', 'lat']));
    final lng = number(_first(src, const ['LNG_IN', 'lng_in', 'lng']));
    final r = number(_first(src, const ['radiusM', 'radius_m', 'RADIUS', 'radius']));
    if (lat == null || lng == null || r == null) return null;
    return {'type': 'circle', 'center': {'lat': lat, 'lng': lng}, 'radiusM': r};
  }

  /// Is ([lat], [lng]) inside [shape] (any supported format)? null for an unknown or broken shape.
  static bool? inside(Map shape, double lat, double lng, {double edgeBufferM = 0, bool orderCorners = true}) {
    final s = normalise(shape);
    if (s == null) return null;
    switch (s['type']) {
      case 'circle':
        final c = point(s['center'])!;
        return inCircle(lat, lng, c.lat, c.lng, s['radiusM'] as double);
      case 'rectangle':
        return inRectangle(lat, lng, s, edgeBufferM: edgeBufferM, orderCorners: orderCorners);
      case 'polygon':
        return inPolygon(lat, lng, s['coordinates'], edgeBufferM: edgeBufferM);
    }
    return null;
  }

  /// Pure: is a crew row's site_check on? ("refuse" / "flag", or true from older servers.)
  static bool siteCheckOn(dynamic v) => v == true || (v is String && const {'refuse', 'flag'}.contains(v.trim().toLowerCase()));

  /// Is ([lat], [lng]) outside a timekeeper crew [row]'s `site_fence`? The fence is
  /// {locationId, versionNo, shape} (shape = a /config location shape) or the flat
  /// {lat, lng, radiusM}. null when the row has no site_check, no position, or a fence the phone
  /// cannot read. A hint only — the server decides.
  static bool? outsideSiteFence(Map row, double? lat, double? lng) {
    // 17 Oct (Work-Force): site_check is a word on crew rows — "refuse" | "flag" | "off" (true on older servers)
    if (!siteCheckOn(row['site_check']) || lat == null || lng == null) return null;
    final f = row['site_fence'];
    if (f is! Map) return null;
    final shape = f['shape'] is Map
        ? f['shape'] as Map
        : {'type': 'circle', 'center': f, 'radiusM': _first(f, const ['radiusM', 'radius_m', 'radius'])};
    final r = inside(shape, lat, lng, orderCorners: false);
    return r == null ? null : !r;
  }
}
