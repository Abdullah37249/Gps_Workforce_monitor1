import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Audit 23 Oct (F4-04): documents the user opens (task / chat / comment files, self-service
/// documents) are written decrypted for the viewer app. They go in ONE temp subfolder and are
/// removed again: everything at app start ([clearAll]) and copies older than [maxAge] on every
/// open ([fileFor]). OpenFile returns before the viewer closes, so the newest copy is kept.
class WfOpenTemp {
  WfOpenTemp._();

  static const String folderName = 'wf_open';
  static const Duration maxAge = Duration(minutes: 10);

  /// Pure: is a file last written at [modified] old enough to delete at [now]?
  static bool isStale(DateTime modified, DateTime now, {Duration age = maxAge}) =>
      now.difference(modified) > age;

  static Future<Directory> _dir([Directory? base]) async {
    final b = base ?? await getTemporaryDirectory();
    final d = Directory('${b.path}/$folderName');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// A file in the open-folder for [safeName] (already reduced with WfTasks.safeFileName).
  /// Old copies are pruned first; never throws on pruning.
  static Future<File> fileFor(String safeName, {Directory? base}) async {
    await clearOld(base: base);
    final d = await _dir(base);
    return File('${d.path}/$safeName');
  }

  /// Deletes copies older than [maxAge] (or all with [all]). Quiet: never throws.
  static Future<void> clearOld({Directory? base, bool all = false, DateTime? now}) async {
    try {
      final b = base ?? await getTemporaryDirectory();
      final d = Directory('${b.path}/$folderName');
      if (!await d.exists()) return;
      final t = now ?? DateTime.now();
      await for (final e in d.list()) {
        try {
          if (e is File && (all || isStale(await e.lastModified(), t))) await e.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// App start: no viewer can still need a copy from the last run.
  static Future<void> clearAll({Directory? base}) => clearOld(base: base, all: true);
}
