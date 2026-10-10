// v10.12 (P2 distance): the app's LIVE distance estimate, as a pure function.
// Work-Force calculates the official mileage; this only shows the employee an estimate.
// It never decides which GPS points are saved or sent; it only adds up distance.
import 'dart:math' as math;

/// One fix as the distance counter sees it.
class DistanceFix {
  final double lat, lng;
  final double accuracyM;
  final double speedMps; // < 0 when unknown
  final int atMs;
  final bool mock;
  const DistanceFix({required this.lat, required this.lng, required this.accuracyM, required this.atMs,
    this.speedMps = -1, this.mock = false});
}

class LiveDistanceRules {
  static const double maxAccuracyM = 50;     // worse fixes are not counted
  static const double minStepM = 10;         // a step must beat max(acc A, acc B, 10 m)
  static const double maxSpeedMps = 70;      // faster = a jump
  static const double speedFactor = 3;       // or faster than 3 × reported speed + 15 m/s
  static const double speedSlackMps = 15;
  static const int gapMs = 5 * 60 * 1000;    // gaps over 5 min = uncertain distance
}

/// Running totals plus the anchor (last good point) and a pending jump candidate.
class LiveDistanceState {
  double countedM;
  double uncertainM;
  int jumpsExcluded;
  int driftSkipped;
  DistanceFix? anchor;
  DistanceFix? pending;
  LiveDistanceState({this.countedM = 0, this.uncertainM = 0, this.jumpsExcluded = 0, this.driftSkipped = 0,
    this.anchor, this.pending});

  static Map<String, dynamic>? _fix(DistanceFix? f) => f == null ? null
      : {'lat': f.lat, 'lng': f.lng, 'acc': f.accuracyM, 'spd': f.speedMps, 'atMs': f.atMs};
  static DistanceFix? _readFix(Object? o) {
    if (o is! Map) return null;
    final lat = (o['lat'] as num?)?.toDouble(), lng = (o['lng'] as num?)?.toDouble(), at = (o['atMs'] as num?)?.toInt();
    if (lat == null || lng == null || at == null) return null;
    return DistanceFix(lat: lat, lng: lng, atMs: at, accuracyM: (o['acc'] as num?)?.toDouble() ?? 0,
        speedMps: (o['spd'] as num?)?.toDouble() ?? -1);
  }

  /// `m` stays the counted metres (read by sessionDistanceKm and the clock-out value).
  Map<String, dynamic> toJson() => {'m': countedM, 'uncertainM': uncertainM, 'jumps': jumpsExcluded,
    'drift': driftSkipped, 'anchor': _fix(anchor), 'pending': _fix(pending)};

  factory LiveDistanceState.fromJson(Map<String, dynamic> j) {
    // the pre-P2 shape kept the anchor as top-level lat/lng/atMs
    final legacy = j['anchor'] == null ? _readFix(j) : null;
    return LiveDistanceState(
      countedM: (j['m'] as num?)?.toDouble() ?? 0,
      uncertainM: (j['uncertainM'] as num?)?.toDouble() ?? 0,
      jumpsExcluded: (j['jumps'] as num?)?.toInt() ?? 0,
      driftSkipped: (j['drift'] as num?)?.toInt() ?? 0,
      anchor: _readFix(j['anchor']) ?? legacy,
      pending: _readFix(j['pending']),
    );
  }
}

double haversineM(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
  final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
}

bool _impossible(DistanceFix from, DistanceFix to, double d) {
  final secs = (to.atMs - from.atMs) / 1000;
  if (secs <= 0) return true;
  final v = d / secs;
  if (v > LiveDistanceRules.maxSpeedMps) return true;
  if (to.speedMps >= 0 && v > LiveDistanceRules.speedFactor * to.speedMps + LiveDistanceRules.speedSlackMps) return true;
  return false;
}

/// Adds [p] to [s] (mutates and returns it). Rules, in order:
/// 1. mock fixes and fixes with accuracy over 50 m (or 0) are not counted;
/// 2. the first good fix becomes the anchor;
/// 3. a gap over 5 min: straight line goes to uncertain, re-anchor;
/// 4. a step not longer than max(both accuracies, 10 m) is drift: skipped, anchor stays;
/// 5. an impossible speed (> 70 m/s, or > 3 × reported speed + 15 m/s) is a jump: not added,
///    anchor stays, the fix is kept as a candidate. If the next fix confirms the candidate
///    (a possible step from it), the app re-anchors there and the anchor→fix line goes to uncertain;
/// 6. otherwise the step is counted and the fix becomes the anchor.
LiveDistanceState addFix(LiveDistanceState s, DistanceFix p) {
  if (p.mock) return s;
  if (p.accuracyM <= 0 || p.accuracyM > LiveDistanceRules.maxAccuracyM) return s;
  final a = s.anchor;
  if (a == null) {
    s.anchor = p;
    return s;
  }
  if (p.atMs <= a.atMs) return s; // out of order / duplicate
  final d = haversineM(a.lat, a.lng, p.lat, p.lng);
  if (p.atMs - a.atMs > LiveDistanceRules.gapMs) {
    s.uncertainM += d;
    s.anchor = p;
    s.pending = null;
    return s;
  }
  if (d <= math.max(math.max(a.accuracyM, p.accuracyM), LiveDistanceRules.minStepM)) {
    s.driftSkipped++;
    return s;
  }
  if (_impossible(a, p, d)) {
    final c = s.pending;
    if (c != null && p.atMs > c.atMs) {
      final dc = haversineM(c.lat, c.lng, p.lat, p.lng);
      if (!_impossible(c, p, dc)) {
        s.uncertainM += d; // re-anchor across the gap
        s.anchor = p;
        s.pending = null;
        return s;
      }
    }
    s.jumpsExcluded++;
    s.pending = p;
    return s;
  }
  s.pending = null;
  s.countedM += d;
  s.anchor = p;
  return s;
}

/// Plain-English reliability line, e.g. "Estimated from GPS · 2 jumps excluded · 0.4 km uncertain".
String distanceReliabilityLine({required int jumpsExcluded, required double uncertainM}) {
  final parts = <String>['Estimated from GPS'];
  if (jumpsExcluded > 0) parts.add('$jumpsExcluded ${jumpsExcluded == 1 ? 'jump' : 'jumps'} excluded');
  if (uncertainM >= 50) parts.add('${(uncertainM / 1000).toStringAsFixed(1)} km uncertain');
  return parts.join(' · ');
}
