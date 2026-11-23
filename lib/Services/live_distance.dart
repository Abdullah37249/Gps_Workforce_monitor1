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
  // Build 94 (prod Samsung indoor shifts: phone 13.7 km vs server 1.1 km): accuracy is a ~68%
  // radius, so indoor fixes often stray past it. A step must beat 2 × the larger accuracy. Distance
  // is measured from the last counted point, so real travel is only counted a little later, never lost.
  static const double accuracyFactor = 2;
  static const double maxSpeedMps = 70;      // faster = a jump
  static const double speedFactor = 3;       // or faster than 3 × reported speed + 15 m/s
  static const double speedSlackMps = 15;
  static const int gapMs = 5 * 60 * 1000;    // gaps over 5 min = uncertain distance
}

/// Phase 0 (17 Oct audit B3): geolocator reports an UNKNOWN speed as 0.0 (and its accuracy as
/// 0.0). A speed counts only with a speed accuracy; otherwise it is unknown (−1). Before, the
/// unknown 0.0 made the jump limit 15 m/s and real driving above 54 km/h was thrown away.
double knownSpeedMps(double speed, double speedAccuracy) => (speedAccuracy > 0 && speed >= 0) ? speed : -1;

/// Same for the bearing: null (unknown) unless the phone gave its accuracy.
double? knownBearing(double heading, double headingAccuracy) =>
    (headingAccuracy > 0 && heading >= 0) ? heading : null;

/// Running totals plus the anchor (last counted point), the last good fix seen and a pending
/// jump candidate.
class LiveDistanceState {
  double countedM;
  double uncertainM;
  int jumpsExcluded;
  int driftSkipped;
  DistanceFix? anchor;
  DistanceFix? pending;
  /// Phase 0 (17 Oct audit B2): the last GOOD fix seen (counted or drift). Gaps and speeds are
  /// measured from it, not from the anchor — standing still never moves the anchor, so every
  /// 5 min of standing still counted as a "gap" and its GPS jitter went into uncertain km (and a
  /// real departure step could land there instead of in the total).
  DistanceFix? lastSeen;
  LiveDistanceState({this.countedM = 0, this.uncertainM = 0, this.jumpsExcluded = 0, this.driftSkipped = 0,
    this.anchor, this.pending, this.lastSeen});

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
    'drift': driftSkipped, 'anchor': _fix(anchor), 'pending': _fix(pending), 'seen': _fix(lastSeen)};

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
      lastSeen: _readFix(j['seen']),
    );
  }
}

/// Phase 0 (17 Oct audit B4): when the employee last moved (the anchor = last counted fix) in a
/// saved `wf_session_distance` [j] of the session that started at [clockIn]; null = unknown /
/// another session. The "no movement" presence check read a top-level `atMs` that no longer
/// exists, so it always counted from clock-in.
int? lastMovementAtMs(Map j, {required String clockIn}) {
  if (clockIn.isNotEmpty && j['clockIn'] != null && '${j['clockIn']}' != clockIn) return null;
  final a = j['anchor'];
  final v = a is Map ? a['atMs'] : j['atMs'];
  return v is num ? v.toInt() : null;
}

double haversineM(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
  final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
}

/// [sinceMs]: the time the step is measured from (default: [from]'s time).
bool _impossible(DistanceFix from, DistanceFix to, double d, {int? sinceMs}) {
  final secs = (to.atMs - (sinceMs ?? from.atMs)) / 1000;
  if (secs <= 0) return true;
  final v = d / secs;
  if (v > LiveDistanceRules.maxSpeedMps) return true;
  if (to.speedMps >= 0 && v > LiveDistanceRules.speedFactor * to.speedMps + LiveDistanceRules.speedSlackMps) return true;
  return false;
}

/// Adds [p] to [s] (mutates and returns it). Rules, in order:
/// 1. mock fixes and fixes with accuracy over 50 m (or 0) are not counted;
/// 2. the first good fix becomes the anchor;
/// 3. no good fix for over 5 min (a real gap — not standing still): straight line goes to
///    uncertain, re-anchor;
/// 4. a step not longer than max(both accuracies, 10 m) is drift: skipped, anchor stays;
/// 5. an impossible speed (> 70 m/s, or > 3 × reported speed + 15 m/s), timed from the last good
///    fix seen, is a jump: not added, anchor stays, the fix is kept as a candidate. If the next fix
///    confirms the candidate (a possible step from it), the app re-anchors there and the
///    anchor→fix line goes to uncertain;
/// 6. otherwise the step is counted and the fix becomes the anchor.
LiveDistanceState addFix(LiveDistanceState s, DistanceFix p) {
  if (p.mock) return s;
  if (p.accuracyM <= 0 || p.accuracyM > LiveDistanceRules.maxAccuracyM) return s;
  final a = s.anchor;
  if (a == null) {
    s.anchor = p;
    s.lastSeen = p;
    return s;
  }
  final seen = s.lastSeen != null && s.lastSeen!.atMs > a.atMs ? s.lastSeen! : a;
  if (p.atMs <= seen.atMs) return s; // out of order / duplicate
  final d = haversineM(a.lat, a.lng, p.lat, p.lng);
  if (p.atMs - seen.atMs > LiveDistanceRules.gapMs) {
    s.uncertainM += d;
    s.anchor = p;
    s.lastSeen = p;
    s.pending = null;
    return s;
  }
  if (d <= math.max(LiveDistanceRules.accuracyFactor * math.max(a.accuracyM, p.accuracyM), LiveDistanceRules.minStepM)) {
    s.driftSkipped++;
    s.lastSeen = p;
    return s;
  }
  if (_impossible(a, p, d, sinceMs: seen.atMs)) {
    final c = s.pending;
    if (c != null && p.atMs > c.atMs) {
      final dc = haversineM(c.lat, c.lng, p.lat, p.lng);
      if (!_impossible(c, p, dc)) {
        s.uncertainM += d; // re-anchor across the gap
        s.anchor = p;
        s.lastSeen = p;
        s.pending = null;
        return s;
      }
    }
    s.jumpsExcluded++;
    s.pending = p;
    return s;
  }
  s.pending = null;
  // Build 94: a move counts only when the fix before it was also outside the drift circle in about
  // the same direction (the server's same-direction rule). One stray indoor fix waits and is dropped.
  final thr = math.max(LiveDistanceRules.accuracyFactor * math.max(a.accuracyM, p.accuracyM), LiveDistanceRules.minStepM);
  final dSeen = identical(seen, a) ? 0.0 : haversineM(a.lat, a.lng, seen.lat, seen.lng);
  final maxAcc = math.max(a.accuracyM, p.accuracyM);
  final needsConfirm = maxAcc > 15 && d < 4 * maxAcc && p.speedMps < 1;   // poor fix, small step, no real speed
  if (needsConfirm && (dSeen <= thr || _turnDeg(bearingDeg(a, seen), bearingDeg(a, p)) > 60)) {
    s.lastSeen = p;
    return s;
  }
  s.countedM += d;
  s.anchor = p;
  s.lastSeen = p;
  return s;
}

/// Initial bearing from [a] to [b], degrees 0–360.
double bearingDeg(DistanceFix a, DistanceFix b) {
  final f1 = a.lat * math.pi / 180, f2 = b.lat * math.pi / 180, dl = (b.lng - a.lng) * math.pi / 180;
  final y = math.sin(dl) * math.cos(f2);
  final x = math.cos(f1) * math.sin(f2) - math.sin(f1) * math.cos(f2) * math.cos(dl);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

double _turnDeg(double b1, double b2) {
  final d = (b1 - b2).abs() % 360;
  return d > 180 ? 360 - d : d;
}

/// D-127 (17 Oct, live): Work-Force's OFFICIAL distance of a session (clock-out reply) or a day
/// (/me/day). The phone's own figure is only a "phone estimate" until this arrives.
class ServerDistance {
  final double distanceKm, measuredKm, estimatedKm, driftRemovedKm;
  final int? gpsMinutes, dutyMinutes, accuracyPct;
  final String band, method;   // green|amber|red · measured|measured+estimated|none
  const ServerDistance({required this.distanceKm, required this.measuredKm, required this.estimatedKm,
      required this.driftRemovedKm, this.gpsMinutes, this.dutyMinutes, this.accuracyPct, this.band = '', this.method = ''});

  /// Pure: from the server's `distance` block (null when absent / not worked out yet).
  static ServerDistance? fromJson(Object? j) {
    if (j is! Map) return null;
    double d(Object? v) => v is num ? v.toDouble() : 0;
    int? i(Object? v) => v is num ? v.round() : null;
    return ServerDistance(distanceKm: d(j['distanceKm']), measuredKm: d(j['measuredKm']), estimatedKm: d(j['estimatedKm']),
        driftRemovedKm: d(j['driftRemovedKm']), gpsMinutes: i(j['gpsMinutes']), dutyMinutes: i(j['dutyMinutes']),
        accuracyPct: i(j['accuracyPct']), band: '${j['band'] ?? ''}', method: '${j['method'] ?? ''}');
  }

  Map<String, dynamic> toJson() => {'distanceKm': distanceKm, 'measuredKm': measuredKm, 'estimatedKm': estimatedKm,
        'driftRemovedKm': driftRemovedKm, 'gpsMinutes': gpsMinutes, 'dutyMinutes': dutyMinutes, 'accuracyPct': accuracyPct,
        'band': band, 'method': method};

  /// Pure: "42.3 km · 88% accurate · 3.1 km estimated" (no GPS → "No distance: no GPS points").
  String line() {
    if (method == 'none') return 'No distance: no GPS points';
    final parts = <String>['${distanceKm.toStringAsFixed(1)} km'];
    if (accuracyPct != null) parts.add('$accuracyPct% accurate');
    if (estimatedKm >= 0.05) parts.add('${estimatedKm.toStringAsFixed(1)} km estimated');
    return parts.join(' · ');
  }

  /// Pure: how the accuracy is worked out, in plain words.
  String explain() {
    final parts = <String>['Measured ${measuredKm.toStringAsFixed(1)} km'];
    if (estimatedKm >= 0.05) parts.add('estimated across gaps ${estimatedKm.toStringAsFixed(1)} km');
    if (driftRemovedKm >= 0.05) parts.add('GPS drift removed ${driftRemovedKm.toStringAsFixed(1)} km');
    if (gpsMinutes != null && dutyMinutes != null) parts.add('GPS working $gpsMinutes of $dutyMinutes min');
    return '${parts.join(' · ')}. Accuracy = the lower of (measured ÷ distance) and (GPS-working minutes ÷ duty minutes).';
  }
}

/// Plain-English reliability line, e.g. "Estimated from GPS · 2 jumps excluded · 0.4 km uncertain".
String distanceReliabilityLine({required int jumpsExcluded, required double uncertainM}) {
  final parts = <String>['Estimated from GPS'];
  if (jumpsExcluded > 0) parts.add('$jumpsExcluded ${jumpsExcluded == 1 ? 'jump' : 'jumps'} excluded');
  if (uncertainM >= 50) parts.add('${(uncertainM / 1000).toStringAsFixed(1)} km uncertain');
  return parts.join(' · ');
}
