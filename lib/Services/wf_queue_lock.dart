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
//
// Build 97 (prod 23 Nov: the same queued clock-out sent twice, 172 ms apart, by the screen and
// the shift service): taking over a lock file left behind was "old → delete → create". Two
// isolates that saw the same old file both deleted and created it — the second one deleting the
// first one's fresh file — and both believed they held it. Now:
//   • a holder writes its own token into the file, and letting go deletes the file only while it
//     still holds that token (a holder that was taken over never deletes the new holder's file);
//   • an old file is taken over only under a second, short lock ("<file>.takeover"), after
//     checking again that it is still old: of two isolates seeing the same old file, one takes it
//     over and the other then finds it fresh;
//   • while the body runs, the holder renews the file's time (every sixth of the stale time: 30 s
//     for a 3-min lease), so a slow send (3 tries × 25 s plus a selfie upload) never looks left
//     behind.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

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
      try {
        final f = await _file();
        // never wait for ever: a lost change is better avoided, but a frozen queue is worse
        final token = f == null ? null : await _take(f, stale, DateTime.now().add(_wait));
        if (f == null || token == null || token.isEmpty) return await body();
        return await _holding(f, token, stale, body);
      } finally {
        done.complete();
      }
    });
  }

  // ── Build 97: one holder per lock file, also when one is taken over ─────────────────────

  static final Random _rand = Random();
  static int _seq = 0;

  static String _newToken() =>
      '${DateTime.now().microsecondsSinceEpoch}.${_rand.nextInt(0x7fffffff)}.${++_seq}';

  /// A takeover file older than this was left by an isolate killed while taking over (it takes ms).
  static const Duration _takeOverStale = Duration(seconds: 10);

  /// Takes lock file [f]: created exclusively with a new token, or — when older than [staleAfter]
  /// (its holder was killed) — taken over under the takeover lock. Returns the token; null when
  /// [until] passed while someone else held it; '' when the folder cannot hold lock files at all
  /// (the caller goes on without one, as when there is no folder).
  static Future<String?> _take(File f, Duration staleAfter, DateTime until) async {
    final token = _newToken();
    var gone = 0;
    while (true) {
      if (await _create(f, token)) return token;
      bool old;
      try {
        old = DateTime.now().difference(f.lastModifiedSync()) >= staleAfter;
      } catch (_) {
        if (++gone > 50) return '';   // neither made nor there: no lock files here
        continue;   // let go meanwhile: try again at once
      }
      if (old && await _takeOver(f, staleAfter, token)) return token;
      if (!DateTime.now().isBefore(until)) return null;
      await Future.delayed(const Duration(milliseconds: 25));
    }
  }

  static Future<bool> _create(File f, String token) async {
    try {
      await f.create(exclusive: true);
    } catch (_) {
      return false;
    }
    try { await f.writeAsString(token, flush: true); } catch (_) {}
    return true;
  }

  /// Only one isolate at a time may replace an old lock file, and only after checking again,
  /// under the takeover lock, that it is still old (another isolate may have replaced it already).
  static Future<bool> _takeOver(File f, Duration staleAfter, String token) async {
    final t = File('${f.path}.takeover');
    try {
      await t.create(exclusive: true);
    } catch (_) {
      // another isolate is taking it over now; a takeover file left by a killed one goes after 10 s
      try {
        if (DateTime.now().difference(t.lastModifiedSync()) >= _takeOverStale) await t.delete();
      } catch (_) {}
      return false;
    }
    try {
      try {
        if (DateTime.now().difference(f.lastModifiedSync()) < staleAfter) return false;   // renewed / replaced meanwhile
        await f.delete();
      } catch (_) {}   // gone meanwhile
      return await _create(f, token);
    } finally {
      try { await t.delete(); } catch (_) {}
    }
  }

  /// Runs [body] while holding [f] with [token]: renewed every sixth of [staleAfter], deleted at
  /// the end only while it still holds [token].
  static Future<T> _holding<T>(File f, String token, Duration staleAfter, Future<T> Function() body) async {
    final renew = Timer.periodic(staleAfter ~/ 6, (_) => _renew(f, token));
    try {
      return await body();
    } finally {
      renew.cancel();
      await _let(f, token);
    }
  }

  /// The file holds [token] (or nothing yet: our own token could not be written).
  static bool _mine(String now, String token) => now == token || now.isEmpty;

  static void _renew(File f, String token) {
    try {
      if (!_mine(f.readAsStringSync(), token)) return;   // taken over: not ours to renew
      try {
        f.setLastModifiedSync(DateTime.now());
      } catch (_) {
        f.writeAsStringSync(token, flush: true);   // no utime here: writing renews the time too
      }
    } catch (_) {}
  }

  static Future<void> _let(File f, String token) async {
    try {
      if (!_mine(await f.readAsString(), token)) return;   // taken over meanwhile: the new holder's file stays
      await f.delete();
    } catch (_) {}
  }

  @visibleForTesting
  static Future<String?> takeForTest(File f, Duration staleAfter, {Duration wait = Duration.zero}) =>
      _take(f, staleAfter, DateTime.now().add(wait));

  @visibleForTesting
  static Future<T> holdForTest<T>(File f, String token, Duration staleAfter, Future<T> Function() body) =>
      _holding(f, token, staleAfter, body);

  @visibleForTesting
  static Future<void> letForTest(File f, String token) => _let(f, token);

  // ── Device audit (20 Oct, 17:00 shift end): one send of a clock record ─────────────────
  // The screen and the shift service each sent the same automatic clock-out, 0.4 s apart. A
  // record is now sent only while this phone holds its lease: one lock file per record, created
  // exclusively (the same way as above), released when the send is over.

  /// A lease older than this is taken over (an isolate killed mid-send). Longer than a send with
  /// its retries; build 97: the holder renews it every 30 s, so only a killed holder's goes stale.
  static const Duration leaseStale = Duration(minutes: 3);

  static final Set<String> _leased = <String>{};

  static String _leaseName(String key) => 'wf_lease_${key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_')}.lock';

  /// Runs [body] while this phone (this isolate and every other) holds the lease [key]; waits up
  /// to [wait] for it. Null = someone else holds it (they send it, [body] did not run).
  static Future<T?> withLease<T>(String key, Future<T> Function() body,
      {Duration wait = Duration.zero}) async {
    final until = DateTime.now().add(wait);
    while (_leased.contains(key)) {
      if (!DateTime.now().isBefore(until)) return null;
      await Future.delayed(const Duration(milliseconds: 25));
    }
    _leased.add(key);
    try {
      File? f;
      try {
        _dir ??= dirOverride ?? (await getApplicationSupportDirectory()).path;
        f = File('$_dir/${_leaseName(key)}');
      } catch (_) {
        f = null;   // no folder (unit tests): the in-isolate guard still holds
      }
      if (f == null) return await body();
      // build 97: a lease left behind is taken over by one isolate only; renewed while sending
      final token = await _take(f, leaseStale, until);
      if (token == null) return null;   // the other one holds it: it sends it
      if (token.isEmpty) return await body();
      return await _holding(f, token, leaseStale, body);
    } finally {
      _leased.remove(key);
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
