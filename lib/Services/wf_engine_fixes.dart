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

  /// Pure: bucket numbers of the hand-over files that may be deleted (older than the previous one).
  static List<int> stale(Iterable<int> buckets, int currentBucket) =>
      [for (final b in buckets) if (b < currentBucket - 1) b];
}

class WfEngineFixes {
  WfEngineFixes._();

  static const bucketMs = 600000;   // = WfFusedEngine.BUCKET_MS

  static Future<Directory> _dir() async => Directory('${(await getApplicationSupportDirectory()).path}/wf_engine');

  static int? _bucketOf(String path) {
    final m = RegExp(r'fixes-(\d+)\.jsonl$').firstMatch(path);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// The newest fix the native engine recorded within [maxAge]; old buckets are deleted.
  static Future<EngineFix?> latest(Duration maxAge) async {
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
      for (final b in EngineFix.stale(files.keys, current)) {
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
