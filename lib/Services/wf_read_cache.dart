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
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

class WfReadCache {
  WfReadCache._();

  static const String dirName = 'wf_read_cache';
  static const int maxBytes = 2 * 1024 * 1024;   // one reply; bigger ones are not kept

  /// When the last read answered from the kept copy, the time that copy was made (null = fresh).
  static final ValueNotifier<DateTime?> staleSince = ValueNotifier<DateTime?>(null);

  /// Pure: is this GET path kept? (/config has its own ETag copy.)
  static bool keeps(String path) => !path.split('?').first.startsWith('/config');

  /// Pure: does a failed read fall back to the kept copy? Passing failures only.
  static bool fallsBack({int? status, Object? error}) =>
      error != null || (status != null && (status >= 500 || status == 408 || status == 429));

  /// Pure: the kept body as served — a JSON object gets "_cached" / "_cachedAt".
  static String servedBody(String body, DateTime at) {
    try {
      final j = jsonDecode(body);
      if (j is Map) return jsonEncode({...j, '_cached': true, '_cachedAt': at.toUtc().toIso8601String()});
    } catch (_) {}
    return body;
  }

  static Future<File> _file(String path) async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/$dirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/${sha1.convert(utf8.encode(path))}.json');
  }

  /// A 2xx GET reply → kept (and the screen is fresh again).
  static Future<void> keep(String path, http.Response r) async {
    staleSince.value = null;
    if (!keeps(path) || r.bodyBytes.length > maxBytes) return;
    try {
      await (await _file(path)).writeAsString(jsonEncode({'at': DateTime.now().toUtc().toIso8601String(), 'body': r.body}));
    } catch (_) {}
  }

  /// The kept reply for [path] as a 200 response, or null when none was kept.
  static Future<http.Response?> serve(String path) async {
    if (!keeps(path)) return null;
    try {
      final f = await _file(path);
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString()) as Map;
      final at = DateTime.tryParse('${m['at']}') ?? DateTime.now();
      staleSince.value = at.toLocal();
      return http.Response.bytes(utf8.encode(servedBody('${m['body']}', at)), 200,
          headers: {'content-type': 'application/json; charset=utf-8', 'x-wf-cached-at': at.toUtc().toIso8601String()});
    } catch (_) {
      return null;
    }
  }

  /// Sign-out: nothing of this employee stays on the phone.
  static Future<void> clear() async {
    staleSince.value = null;
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/$dirName');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
