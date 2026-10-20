// ═══════════════════════════════════════════════════════════════════════════
// wf_queue_lock.dart — sync audit (20 Oct, risk 1): one guard for the kept SharedPreferences
// queues (device events, breaks, travel, Scheduler visits, missed presence checks …).
//
// Before, the screen side and the shift service each read the list, changed it and wrote it
// back. Both isolates keep their own copy of the preferences, so an item added by one while
// the other was writing was lost. Every change now runs through [edit]:
//   • one change at a time inside this isolate (a chained future), and
//   • one change at a time across isolates: a lock file created exclusively (the way the
//     database migration lock works — fcntl locks do not guard isolates of one process);
//     a lock older than [stale] is taken over (an isolate killed while holding it);
//   • the preferences are reloaded under the lock, so the change applies to the list as it is
//     NOW, then written back. The stored format (a list of JSON strings) is unchanged.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WfQueueLock {
  WfQueueLock._();

  static const Duration stale = Duration(seconds: 20);
  static const Duration _wait = Duration(seconds: 5);

  /// Tests: the folder of the lock file (no path_provider in unit tests).
  @visibleForTesting
  static String? dirOverride;

  static Future<void> _tail = Future.value();
  static String? _dir;

  static Future<File?> _file() async {
    try {
      _dir ??= dirOverride ?? (await getApplicationSupportDirectory()).path;
      return File('$_dir/wf_queue.lock');
    } catch (_) {
      return null;   // no folder (unit tests): the in-isolate guard still holds
    }
  }

  @visibleForTesting
  static void resetForTest() => _dir = null;

  /// Runs [body] while this isolate holds the shared queue lock.
  static Future<T> run<T>(Future<T> Function() body) {
    final prev = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return prev.then((_) async {
      final f = await _file();
      final held = f != null && await _acquire(f);
      try {
        return await body();
      } finally {
        if (held) { try { await f.delete(); } catch (_) {} }
        done.complete();
      }
    });
  }

  static Future<bool> _acquire(File f) async {
    final until = DateTime.now().add(_wait);
    while (true) {
      try {
        await f.create(exclusive: true);
        return true;
      } catch (_) {
        try {
          if (DateTime.now().difference(f.lastModifiedSync()) >= stale) {
            try { await f.delete(); } catch (_) {}
            continue;
          }
        } catch (_) {
          continue;   // released meanwhile
        }
        // never wait for ever: a lost change is better avoided, but a frozen queue is worse
        if (DateTime.now().isAfter(until)) return false;
        await Future.delayed(const Duration(milliseconds: 25));
      }
    }
  }

  /// Changes the kept list [key] under the lock: [change] gets the list as it is now (other
  /// isolates' writes included) and returns the list to keep. Returns the kept list.
  static Future<List<String>> edit(String key, List<String> Function(List<String> now) change) => run(() async {
        final prefs = await SharedPreferences.getInstance();
        try { await prefs.reload(); } catch (_) {}
        final now = List<String>.of(prefs.getStringList(key) ?? const <String>[]);
        final kept = change(now);
        await prefs.setStringList(key, kept);
        return kept;
      });

  /// Adds [item] at the end of [key], keeping at most [cap] (the newest).
  static Future<List<String>> append(String key, String item, {int? cap}) => edit(key, (l) {
        l.add(item);
        return cap != null && l.length > cap ? l.sublist(l.length - cap) : l;
      });

  /// The list [key] as it is now (another isolate's adds included).
  static Future<List<String>> read(String key) async {
    final prefs = await SharedPreferences.getInstance();
    try { await prefs.reload(); } catch (_) {}
    return prefs.getStringList(key) ?? <String>[];
  }
}
