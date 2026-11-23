// ═════════════════════════════════════════════════════════════════════════════
// wf_read_cache.dart — owner (17 Oct): "error should never be shown, either server is off or the
// mobile is without internet or due to any issue. If the latest record cannot be shown, show the
// record as per last synced."
//
// Every successful GET reply (2xx) is kept on the phone, one file per path. When the same read
// then fails for a passing reason — no internet, timeout, server 5xx / 408 / 429 — WfApi.get
// answers with the kept reply instead (status 200), marked "_cached": true and "_cachedAt" (UTC)
// when the body is a JSON object. [staleSince] tells the screen chrome to show "Last updated …".
//
// Real refusals (401 sign in again, 403 not in the plan, 404, 423 on hold, 426 update) are never
// covered by an old copy. /config keeps its own copy (ETag). Deleted at sign-out (WfWipe).
//
// owner (19 Oct, MASVS): payslips, attendance and location history are kept ENCRYPTED (WfVault,
// AES-256-GCM, key in secure storage). A file that is not sealed (kept before this change) or does
// not open (key gone / changed) is deleted and counts as "no saved copy" — never an error.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'wf_vault.dart';

class WfReadCache {
  WfReadCache._();

  static const String dirName = 'wf_read_cache';
  static const int maxBytes = 2 * 1024 * 1024;   // one reply; bigger ones are not kept

  /// When the last read answered from the kept copy, the time that copy was made (null = fresh).
  static final ValueNotifier<DateTime?> staleSince = ValueNotifier<DateTime?>(null);

  // Infinix offline test (30 Oct): one global time put ANY read's copy on every screen — Task
  // notifications read "Last updated 29 Oct, 05:08 PM", then "02:48 PM" when a read in the
  // background was served a newer copy. Now each screen (the route on top when the read was asked)
  // keeps the age of each of its reads; its note shows the OLDEST copy it is showing.

  /// The screen a read belongs to: the route on top when it is asked (set by WfApi: Get.currentRoute).
  static String Function() routeNow = () => '';
  static final Map<String, Map<String, DateTime>> _staleByRoute = {};
  /// Bumped whenever a screen's ages change (the notes listen).
  static final ValueNotifier<int> staleChanged = ValueNotifier<int>(0);

  /// Pure on the map: the oldest kept copy [route] is showing, null when all its reads were fresh.
  static DateTime? staleFor(String route) {
    final m = _staleByRoute[route];
    if (m == null || m.isEmpty) return null;
    return m.values.reduce((a, b) => a.isBefore(b) ? a : b);
  }

  /// A screen opened: its ages start empty. True when it had some. [notify] false: the caller
  /// tells the notes itself (LastUpdatedNote: after the frame — it runs inside a build).
  static bool resetRoute(String route, {bool notify = true}) {
    final had = _staleByRoute.remove(route) != null;
    if (had && notify) staleChanged.value++;
    return had;
  }

  /// Tells every note that a screen's ages changed.
  static void notifyChanged() => staleChanged.value++;

  @visibleForTesting
  static void markForTest(String route, String path, DateTime? at) => _mark(route, path, at);

  static void _mark(String? route, String path, DateTime? at) {
    final r = route ?? routeNow();
    final m = _staleByRoute.putIfAbsent(r, () => {});
    final changed = at == null ? m.remove(path) != null : m[path] != at;
    if (at != null) m[path] = at;
    if (changed) staleChanged.value++;
  }

  /// Pure: is this GET path kept? (/config has its own ETag copy.)
  static bool keeps(String path) => !path.split('?').first.startsWith('/config');

  /// Pure: does a failed read fall back to the kept copy? Passing failures only.
  static bool fallsBack({int? status, Object? error}) =>
      error != null || (status != null && (status >= 500 || status == 408 || status == 429));

  /// Pure (Audit 23 Oct, SB-03): only a JSON reply is kept — a PDF / image / document kept as text
  /// came back corrupted. A JSON content-type, or (none given) a body that parses as JSON.
  static bool isJsonReply(String? contentType, String body) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.isNotEmpty) return ct.contains('json');
    try {
      jsonDecode(body);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Pure (Audit 23 Oct, F10-01..03): when [r] is a kept copy (not fresh), the time it was made.
  static DateTime? cachedAtOf(http.Response r) {
    final h = r.headers['x-wf-cached-at'];
    if (h != null) return DateTime.tryParse(h);
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['_cached'] == true) return DateTime.tryParse('${j['_cachedAt']}') ?? DateTime.now().toUtc();
    } catch (_) {}
    return null;
  }

  /// Pure: the kept body as served — a JSON object gets "_cached" / "_cachedAt".
  static String servedBody(String body, DateTime at) {
    try {
      final j = jsonDecode(body);
      if (j is Map) return jsonEncode({...j, '_cached': true, '_cachedAt': at.toUtc().toIso8601String()});
    } catch (_) {}
    return body;
  }

  /// Tests point the cache at a temp folder (no path_provider there).
  @visibleForTesting
  static set debugBaseDir(Directory? d) {
    _debugBase = d;
    _purged = false;
  }

  static Directory? _debugBase;

  static Future<Directory> _dir() async =>
      Directory('${(_debugBase ?? await getApplicationSupportDirectory()).path}/$dirName');

  /// Pure: a file name this version writes (sha256 hex + ".json"); anything else is an old copy.
  static bool isCurrentName(String name) => RegExp(r'^[0-9a-f]{64}\.json$').hasMatch(name);

  static bool _purged = false;

  static Future<File> _file(String path) async {
    final dir = await _dir();
    if (!await dir.exists()) await dir.create(recursive: true);
    // owner (19 Oct, MASVS): sha256 for the file name (was sha1). The old sha1-named copies were
    // plaintext and are never read again — deleted once per run, not left until sign-out.
    if (!_purged) {
      _purged = true;
      try {
        await for (final e in dir.list()) {
          if (e is File && !isCurrentName(e.uri.pathSegments.last)) await _drop(e);
        }
      } catch (_) {}
    }
    return File('${dir.path}/${sha256.convert(utf8.encode(path))}.json');
  }

  /// A 2xx GET reply → kept (and the screen is fresh again).
  static Future<void> keep(String path, http.Response r, {String? route}) async {
    staleSince.value = null;
    _mark(route, path, null);
    if (!keeps(path) || r.bodyBytes.length > maxBytes) return;
    try {
      if (!isJsonReply(r.headers['content-type'], r.body)) return;   // Audit 23 Oct (SB-03)
      final plain = utf8.encode(jsonEncode({'at': DateTime.now().toUtc().toIso8601String(), 'body': r.body}));
      // owner (19 Oct, MASVS): sealed before it touches the disk; if the vault cannot seal, nothing is kept
      final sealed = await WfVault.seal(plain);
      if (!WfVault.isSealed(sealed)) return;
      await (await _file(path)).writeAsBytes(sealed, flush: true);
    } catch (_) {}
  }

  /// The kept reply for [path] as a 200 response, or null when none was kept.
  static Future<http.Response?> serve(String path, {String? route}) async {
    if (!keeps(path)) return null;
    try {
      final f = await _file(path);
      if (!await f.exists()) return null;
      final raw = await f.readAsBytes();
      // owner (19 Oct, MASVS): a plaintext copy (before 19 Oct) is not served — deleted, "no saved copy"
      if (!WfVault.isSealed(raw)) {
        await _drop(f);
        return null;
      }
      final Map m;
      try {
        m = jsonDecode(utf8.decode(await WfVault.open(raw))) as Map;
      } catch (_) {
        await _drop(f);   // does not open (key gone / changed, damaged): same as no copy
        return null;
      }
      // Audit 23 Oct (SB-03): a non-JSON copy (kept before this fix) is never served back
      if (!isJsonReply(null, '${m['body']}')) {
        await _drop(f);
        return null;
      }
      final at = DateTime.tryParse('${m['at']}') ?? DateTime.now();
      staleSince.value = at.toLocal();
      _mark(route, path, at.toLocal());
      return http.Response.bytes(utf8.encode(servedBody('${m['body']}', at)), 200,
          headers: {'content-type': 'application/json; charset=utf-8', 'x-wf-cached-at': at.toUtc().toIso8601String()});
    } catch (_) {
      return null;
    }
  }

  static Future<void> _drop(File f) async {
    try { await f.delete(); } catch (_) {}
  }

  /// Sign-out: nothing of this employee stays on the phone.
  static Future<void> clear() async {
    staleSince.value = null;
    _staleByRoute.clear();
    staleChanged.value++;
    try {
      final dir = await _dir();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
