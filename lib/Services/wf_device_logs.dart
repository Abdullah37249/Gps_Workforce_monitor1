// ═════════════════════════════════════════════════════════════════════════════
// WfDeviceLogs — SEND_LOGS heartbeat command (Contract, 15 Oct).
// The app's own recent log lines (an in-memory ring of debugPrint output, also in release where
// the console print is silenced) + a small device/app summary, personal data masked, gzipped
// (≤ 5 MB) → POST /device/logs?requestId=<id>, multipart `file`. Request ids wait in prefs and
// are tried again after a network error.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_background_sync.dart';
import 'wf_auth.dart';
import 'wf_consent.dart';
import 'wf_diagnostics.dart';
import 'wf_refused.dart';
import 'wf_integrity.dart';

class WfDeviceLogs {
  WfDeviceLogs._();

  static const String kPending = 'wf_pending_log_requests';
  static const int maxLines = 2000;
  static const int maxBytes = 5 * 1024 * 1024;

  static final List<String> _ring = <String>[];
  static bool _installed = false, _busy = false;

  /// Wraps debugPrint once so every line also lands in the ring (the original print still runs).
  static void init() {
    if (_installed) return;
    _installed = true;
    final orig = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      add(message);
      orig(message, wrapWidth: wrapWidth);
    };
  }

  /// Adds one line to the ring (oldest dropped past [maxLines]).
  static void add(String? line) {
    if (line == null) return;
    _ring.add('${DateTime.now().toIso8601String()} $line');
    if (_ring.length > maxLines) _ring.removeRange(0, _ring.length - maxLines);
  }

  @visibleForTesting
  static List<String> get lines => List.unmodifiable(_ring);
  @visibleForTesting
  static void clear() => _ring.clear();

  // Masking order matters: secrets first, then emails, ids, phones, positions.
  static final List<MapEntry<RegExp, String Function(Match)>> _masks = [
    MapEntry(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/=]+', caseSensitive: false), (_) => 'Bearer ***'),
    MapEntry(RegExp(r'eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*'), (_) => '***jwt***'),
    MapEntry(RegExp(r'''((?:password|passwd|pwd|pin|token|secret|otp|refreshToken|accessToken)["']?\s*[:=]\s*["']?)[^\s"',}]+''', caseSensitive: false),
        (m) => '${m[1]}***'),
    MapEntry(RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}'), (_) => '***@***'),
    MapEntry(RegExp(r'\b\d{5}-\d{7}-\d\b'), (_) => '*****-*******-*'),
    MapEntry(RegExp(r'\b\d{13}\b'), (_) => '*************'),
    MapEntry(RegExp(r'\+\d{10,15}\b|\b0?3\d{2}[- ]?\d{7}\b|\b\d{10,12}\b'), (_) => '***phone***'),
    MapEntry(RegExp(r'(-?\d{1,3}\.\d{2})\d+'), (m) => m[1]!),
  ];

  /// Pure: [s] with personal data masked (emails, phones, CNIC-like ids, tokens, passwords,
  /// coordinates cut to 2 decimals).
  static String mask(String s) {
    var out = s;
    for (final m in _masks) {
      out = out.replaceAllMapped(m.key, m.value);
    }
    return out;
  }

  /// Pure: the gzipped file — summary + masked lines; the oldest lines go first when over [limit].
  static List<int> buildGzip(Map<String, dynamic> summary, List<String> logLines, {int limit = maxBytes}) {
    var from = 0;
    while (true) {
      final text = StringBuffer()
        ..writeln('# summary ${mask(jsonEncode(summary))}')
        ..writeln('# lines ${logLines.length - from}');
      for (final l in logLines.skip(from)) {
        text.writeln(mask(l));
      }
      final gz = gzip.encode(utf8.encode(text.toString()));
      if (gz.length <= limit || from >= logLines.length) return gz;
      from += ((logLines.length - from) / 4).ceil();
    }
  }

  /// Pure: what to do with a request after the server's answer: 'done' | 'retry'.
  /// 200 ok/duplicate, 404 unknown, 409 LOG_REQUEST_EXPIRED, 400 file, any 403 → done (dropped).
  /// Contract (16 Oct, final): 409 CONSENT_REQUIRED holds the request ('retry'), never drops it.
  static String outcome(int status, [String code = '']) {
    if (status == 409 && code == 'CONSENT_REQUIRED') return 'retry';
    return (status >= 200 && status < 300) || status == 400 || status == 403 || status == 404 || status == 409
        ? 'done'
        : 'retry';
  }

  /// Heartbeat SEND_LOGS: keeps the request id and tries to send.
  static Future<void> onCommand(String? requestId) async {
    if (requestId == null || requestId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final l = prefs.getStringList(kPending) ?? <String>[];
    if (!l.contains(requestId)) await prefs.setStringList(kPending, [...l, requestId].take(20).toList());
    // Phase 0: from the shift service the request waits for the screen side (its log ring)
    if (!WfBackgroundSync.inBackground) unawaited(drain());
  }

  /// Sends every waiting request; stops at the first network error (tried again at the next heartbeat).
  static Future<void> drain() async {
    if (_busy) return;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Contract (16 Oct, final): /device/logs is not exempt from consent — held while outstanding
      if (await WfApi.consentPending()) return;
      for (final id in List<String>.from(prefs.getStringList(kPending) ?? const [])) {
        final res = await _send(id);
        if (res == null) break;
        final status = res.statusCode;
        final code = WfApi.codeOf(res.body);
        if (status == 409 && code == 'CONSENT_REQUIRED') {
          await WfConsent.markRequired(prefs);   // hold: the request stays queued
          break;
        }
        if (outcome(status, code) == 'retry') break;
        if (status == 403) {
          await WfRefused.add(stream: 'Device logs', what: 'Log request', status: status, code: code, message: WfApi.messageOf(res.body));
        }
        final now = prefs.getStringList(kPending) ?? <String>[];
        await prefs.setStringList(kPending, now.where((x) => x != id).toList());
      }
    } catch (e) {
      debugPrint('⚠️ [LOGS] $e');
    } finally {
      _busy = false;
    }
  }

  /// The answer, or null on a network error.
  static Future<http.Response?> _send(String requestId) async {
    try {
      final h = await WfAuth.headers();
      h.remove('Content-Type');
      final file = buildGzip(await _summary(), List<String>.from(_ring));
      final req = http.MultipartRequest('POST',
          Uri.parse('${WfApi.base}/device/logs').replace(queryParameters: {'requestId': requestId}))
        ..headers.addAll(h)
        ..files.add(http.MultipartFile.fromBytes('file', file, filename: 'logs.txt.gz'));
      final r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 60))).timeout(const Duration(seconds: 60));
      debugPrint('📤 [LOGS] $requestId → ${r.statusCode}');
      return r;
    } catch (e) {
      debugPrint('⚠️ [LOGS] send: $e');
      return null;
    }
  }

  static Future<Map<String, dynamic>> _summary() async {
    final m = <String, dynamic>{'at': DateTime.now().toUtc().toIso8601String(), 'lines': _ring.length};
    try {
      final p = await PackageInfo.fromPlatform();
      m['app'] = {'version': p.version, 'build': p.buildNumber};
    } catch (_) {}
    try {
      if (Platform.isAndroid) {
        final a = await DeviceInfoPlugin().androidInfo;
        m['device'] = {'brand': a.brand, 'model': a.model, 'sdk': a.version.sdkInt, 'release': a.version.release};
      }
    } catch (_) {}
    try {
      final n = await WfIntegrity.read();
      if (n != null) m['integrity'] = n;
    } catch (_) {}
    // owner (20 Oct, diagnostics): what is unsent per stream — counts and times only
    try {
      final u = await WfDiagnostics.summaryJson();
      if (u != null) m['unsent'] = u;
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      m['clockedIn'] = prefs.getBool('isClockedIn') ?? false;
      m['tz'] = await WfApi.tz();
    } catch (_) {}
    return m;
  }
}
