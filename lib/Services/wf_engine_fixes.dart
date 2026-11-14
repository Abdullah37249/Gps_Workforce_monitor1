// wf_engine_fixes.dart — engine Stage 1: the Dart side of the new engine's hand-over.
//
// The native Fused engine (WfFusedEngine.kt) appends every fix to filesDir/wf_engine/
// fixes-<10-min bucket>.jsonl. The tracker tick takes the NEWEST fix from there instead of asking the
// GPS again (one location loop for the app). Buckets older than the previous one are deleted after
// each read, so raw positions never pile up outside the encrypted database.
import 'dart:convert';
import 'dart:io';

import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart' show getApplicationSupportDirectory;

/// One fix from the native engine, as written by WfFusedEngine.line().
class EngineFix {
  final Position position;
  final bool still;
  final String? activity, bootId, engine, engineVersion;
  final int? elapsedMs;
  const EngineFix(this.position,
      {this.still = false, this.activity, this.bootId, this.elapsedMs, this.engine, this.engineVersion});

  /// Pure: a hand-over line → fix (null for a broken / partial line).
  static EngineFix? parse(String line) {
    try {
      final j = jsonDecode(line);
      if (j is! Map) return null;
      final lat = (j['lat'] as num?)?.toDouble(), lng = (j['lng'] as num?)?.toDouble();
      final fixMs = (j['fixMs'] as num?)?.toInt();
      if (lat == null || lng == null || fixMs == null) return null;
      double d(String k, [double z = 0]) => (j[k] as num?)?.toDouble() ?? z;
      final p = Position(
        latitude: lat,
        longitude: lng,
        timestamp: DateTime.fromMillisecondsSinceEpoch(fixMs, isUtc: true),
        accuracy: d('acc'),
        altitude: d('alt'),
        altitudeAccuracy: 0,
        heading: j['bearing'] == null ? -1 : d('bearing'),
        headingAccuracy: 0,
        speed: d('speed'),
        speedAccuracy: d('speedAcc'),
        isMocked: j['mock'] == true,
      );
      return EngineFix(p,
          still: j['still'] == true,
          activity: j['activity']?.toString(),
          bootId: j['bootId']?.toString(),
          elapsedMs: (j['elapsedMs'] as num?)?.toInt(),
          engine: j['engine']?.toString(),
          engineVersion: j['engineVersion']?.toString());
    } catch (_) {
      return null;
    }
  }

  /// Pure: the newest fix of [lines] not older than [maxAge] at [now] (null = none fresh enough).
  static EngineFix? newest(Iterable<String> lines, DateTime now, Duration maxAge) {
    EngineFix? best;
    for (final l in lines) {
      final f = parse(l);
      if (f == null) continue;
      if (best == null || f.position.timestamp.isAfter(best.position.timestamp)) best = f;
    }
    if (best == null) return null;
    final age = now.toUtc().difference(best.position.timestamp);
    return age > maxAge ? null : best;
  }

  /// Pure: bucket files that may be deleted — every fix in them is older than [usedUpToMs] (already
  /// a point or passed over), or the file is over a day old. A gap the tracker has not filled yet
  /// keeps its files (owner pass mark: no gap over 3 min while moving).
  static List<int> stale(Iterable<int> buckets, int currentBucket, {int? usedUpToMs, int bucketMs = 600000}) => [
        for (final b in buckets)
          if (b < currentBucket - 1 &&
              ((usedUpToMs != null && (b + 1) * bucketMs <= usedUpToMs) || b < currentBucket - 144)) b
      ];

  /// Pure (engine Stage 1, gap backfill): the fixes recorded while the tracker was not running that
  /// become points, with the same spacing as live tracking — a fix [minDistM] or more from the last
  /// point (moving), or [heartbeatS] after it (still). Fixes inside the stationary anchor never
  /// count as movement. Mocked, weak and out-of-order fixes are left out (the live tick reports
  /// those). [upToMs] is excluded (the tick's own newest fix).
  static List<EngineFix> backfill(List<EngineFix> fixes,
      {required int afterMs, required int upToMs, double? lastLat, double? lastLng,
      required double minDistM, required int heartbeatS, required double maxAccM, int max = 500}) {
    final sorted = [...fixes]..sort((a, b) => a.position.timestamp.compareTo(b.position.timestamp));
    final out = <EngineFix>[];
    var lat = lastLat, lng = lastLng;
    var lastMs = afterMs;
    for (final f in sorted) {
      final p = f.position;
      final ms = p.timestamp.millisecondsSinceEpoch;
      if (ms <= afterMs || ms >= upToMs) continue;
      if (p.isMocked || p.accuracy <= 0 || p.accuracy > maxAccM) continue;
      final moved = (lat == null || lng == null) ? double.infinity : Geolocator.distanceBetween(lat, lng, p.latitude, p.longitude);
      final moving = !f.still && moved >= minDistM;
      final heartbeatDue = ms - lastMs >= heartbeatS * 1000;
      if (!moving && !heartbeatDue) continue;
      out.add(f);
      lat = p.latitude; lng = p.longitude; lastMs = ms;
      if (out.length >= max) break;
    }
    return out;
  }
}

class WfEngineFixes {
  WfEngineFixes._();

  static const bucketMs = 600000;   // = WfFusedEngine.BUCKET_MS

  static Future<Directory> _dir() async => Directory('${(await getApplicationSupportDirectory()).path}/wf_engine');

  static int? _bucketOf(String path) {
    final m = RegExp(r'fixes-(\d+)\.jsonl$').firstMatch(path);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// Every fix still in the hand-over files (oldest first); used ones are deleted first.
  static Future<List<EngineFix>> all({int? usedUpToMs}) async {
    final out = <EngineFix>[];
    try {
      final dir = await _dir();
      if (!await dir.exists()) return out;
      final current = DateTime.now().millisecondsSinceEpoch ~/ bucketMs;
      final files = <int, File>{};
      await for (final e in dir.list()) {
        if (e is File) {
          final b = _bucketOf(e.path);
          if (b != null) files[b] = e;
        }
      }
      for (final b in EngineFix.stale(files.keys, current, usedUpToMs: usedUpToMs)) {
        try { await files[b]!.delete(); } catch (_) {}
        files.remove(b);
      }
      for (final b in (files.keys.toList()..sort())) {
        try {
          for (final l in await files[b]!.readAsLines()) {
            final f = EngineFix.parse(l);
            if (f != null) out.add(f);
          }
        } catch (_) {}
      }
    } catch (_) {}
    return out;
  }

  /// The newest fix the native engine recorded within [maxAge]; used buckets are deleted.
  static Future<EngineFix?> latest(Duration maxAge, {int? usedUpToMs}) async {
    try {
      final dir = await _dir();
      if (!await dir.exists()) return null;
      final now = DateTime.now();
      final current = now.millisecondsSinceEpoch ~/ bucketMs;
      final files = <int, File>{};
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final b = _bucketOf(e.path);
        if (b != null) files[b] = e;
      }
      for (final b in EngineFix.stale(files.keys, current, usedUpToMs: usedUpToMs)) {
        try { await files[b]!.delete(); } catch (_) {}
        files.remove(b);
      }
      final lines = <String>[];
      for (final b in [current - 1, current]) {
        final f = files[b];
        if (f == null) continue;
        try { lines.addAll(await f.readAsLines()); } catch (_) {}
      }
      return EngineFix.newest(lines, now, maxAge);
    } catch (_) {
      return null;
    }
  }

  /// At clock-out: nothing of the shift stays in a hand-over file.
  static Future<void> clear() async {
    try {
      final dir = await _dir();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
