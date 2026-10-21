// ═══════════════════════════════════════════════════════════════════════════
// wf_ios_points.dart — iOS only: the fixes the native shift tracker (ios/Runner/WfShiftTracker.swift)
// wrote while the Dart loop was not looking (background, relaunch after the app was swiped away).
// Dart drains them into the SAME points queue as Android (LocationBulkTracker → DBHelper.insertPoint
// → upload with seq / clientRef). Android never calls this.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:geolocator/geolocator.dart';

class WfIosPoints {
  WfIosPoints._();

  /// Pure: one native JSON line → a Position (null when unusable).
  static Position? parse(String line) {
    try {
      final m = jsonDecode(line);
      if (m is! Map) return null;
      double? d(String k) => m[k] is num ? (m[k] as num).toDouble() : null;
      final lat = d('lat'), lng = d('lng'), at = d('atMs');
      if (lat == null || lng == null || at == null) return null;
      if (lat.abs() > 90 || lng.abs() > 180 || (lat.abs() < 0.001 && lng.abs() < 0.001)) return null;
      return Position(
        latitude: lat,
        longitude: lng,
        timestamp: DateTime.fromMillisecondsSinceEpoch(at.toInt(), isUtc: true),
        accuracy: d('acc') ?? 0,
        altitude: d('alt') ?? 0,
        altitudeAccuracy: 0,
        heading: d('course') ?? -1,
        headingAccuracy: d('courseAcc') ?? -1,
        speed: d('speed') ?? -1,
        speedAccuracy: d('speedAcc') ?? -1,
        isMocked: false,
      );
    } catch (_) {
      return null;
    }
  }

  /// Pure: the usable fixes of [lines], oldest first, at most [max] (newest kept), only those
  /// newer than [afterMs] (the last saved point) — a fix already covered is never saved twice.
  static List<Position> parseAll(List<String> lines, {int? afterMs, int max = 500}) {
    final out = <Position>[
      for (final l in lines)
        if (parse(l) case final p?)
          if (afterMs == null || p.timestamp.millisecondsSinceEpoch > afterMs) p,
    ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return out.length > max ? out.sublist(out.length - max) : out;
  }

  /// Pure: the native tracker must stop (clocked out, or the server ended recording).
  static bool shouldStopNative({required bool clockedIn, required bool serverStopped}) =>
      !clockedIn || serverStopped;
}
