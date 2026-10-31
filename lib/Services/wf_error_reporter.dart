// ═════════════════════════════════════════════════════════════════════════════
// WfErrorReporter — every unexpected error is reported to Work-Force (owner, 19 Oct, errors)
//
//   report() → sanitized item (WfErrors.sanitize: no tokens, passwords, CNIC, phones, e-mails,
//   positions, names, phone paths) → one AES-GCM sealed file per report under
//   appSupport/wf_errors/ (WfVault) → POST /errors in batches of ≤ 50 when online.
//   • the same fingerprint is kept at most once a minute (repeats counted in the next one);
//   • at most [cap] reports wait on the phone (oldest dropped and counted);
//   • nothing is sent without a sign-in token (kept for the next sign-in) or to another server
//     (WfServerSwitch.blocked); a re-sent clientRef returns its first reference (server).
//   Reply {accepted:[clientRef], referenceIds:{clientRef: ERR-…}} → kept in prefs for support.
// Expected conditions are never reported: offline / timeouts, 401/403, known 4xx refusals.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'wf_usage.dart';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../Database/db_helper.dart';
import 'crash_log_service.dart';
import 'wf_action.dart';
import 'wf_api.dart';
import 'wf_background_sync.dart';
import 'wf_perf.dart';
import 'wf_time_check.dart';
import 'wf_auth.dart';
import 'wf_errors.dart';
import 'wf_server_switch.dart';
import 'wf_vault.dart';

class WfErrorReporter {
  WfErrorReporter._();

  static const int cap = 300;
  static const int batch = 50;
  static const Duration dedupeWindow = Duration(minutes: 1);
  static const String kDropped = 'wf_errors_dropped';
  static const String kRefs = 'wf_error_refs';

  // ── test seams ────────────────────────────────────────────────────────────
  @visibleForTesting
  static Directory? debugDir;
  @visibleForTesting
  static Future<http.Response> Function(String path, Object body)? debugPost;
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;
  @visibleForTesting
  static bool debugNoSend = false;

  static final Map<String, ({DateTime at, int repeats})> _seen = {};
  static int _depth = 0;

  // ── hooks ─────────────────────────────────────────────────────────────────
  /// wfIsolateInit: uncaught errors of THIS isolate are reported (main + every background isolate).
  static void installIsolateHooks() {
    // 28 Oct (prod ERR-SU7RN3 …): a caught Error carries its own stack — sent, so the line is known
    WfErrors.onUnknown = (e, ref) =>
        unawaited(report(e, stack: e is Error ? e.stackTrace : null, category: 'ui', severity: 'error', localRef: ref));
    // CrashLogService sends to /events (CRASH) AND feeds report() — one path for both
    try {
      FlutterError.onError = (d) {
        if (!kReleaseMode) FlutterError.presentError(d);
        unawaited(CrashLogService.postCrashToServer(error: d.exception.toString(), stack: d.stack?.toString() ?? '',
            errorType: 'flutter_error', kind: d.exception.runtimeType.toString(),
            details: errorInfo(d), screenName: errorScreen('', d.context)));
      };
      PlatformDispatcher.instance.onError = (e, s) {
        unawaited(CrashLogService.postCrashToServer(error: e.toString(), stack: s.toString(), errorType: 'async_error', kind: e.runtimeType.toString()));
        return true;
      };
    } catch (_) {}
  }

  /// Release / profile: a widget that fails to build shows a calm panel, never the red / grey box.
  /// Debug keeps Flutter's own (developers must see it).
  static void installErrorWidget({bool release = kReleaseMode || kProfileMode}) {
    if (!release) return;
    ErrorWidget.builder = (d) {
      final ref = WfErrors.refFor(d.exception);
      unawaited(report(d.exception, stack: d.stack, category: 'ui', severity: 'error', localRef: ref,
          code: 'APP-001', screen: errorScreen(_route(), d.context)));
      return WfErrorPanel(reference: ref);
    };
  }

  /// WfApi._send: a 5xx or a failed secure connection (never offline / timeouts / 4xx).
  static void apiFailure({required String path, int? status, String? body, Object? error}) {
    final p = path.split('?').first;
    if (p == '/errors' || p == '/events') return;   // never report the reporters' own calls
    String? ref, code;
    try {
      final j = body == null || body.isEmpty ? null : jsonDecode(body);
      ref = WfErrors.referenceIn(j);
      if (j is Map && j['code'] is String) code = j['code'] as String;
    } catch (_) {}
    unawaited(report(error ?? 'HTTP $status', category: 'api', severity: status != null ? 'error' : 'warning',
        apiPath: WfErrors.apiPath(p), httpStatus: status, serverReferenceId: ref,
        code: code ?? (error != null ? WfErrors.codeOf(error) : 'HTTP_$status')));
  }

  /// A record the server refused or that could not be sent for an unexpected reason.
  static Future<void> reportSync({required String stream, int? status, String? code, String? message}) {
    if (status == 401 || status == 403) return Future.value();
    return report('$stream: ${message ?? ''}', category: 'sync', severity: 'warning',
        httpStatus: status, code: code ?? 'SYNC-001', module: stream);
  }

  // ── report ────────────────────────────────────────────────────────────────
  /// Never throws. [localRef] = the ERR- id the screen showed (kept with the report).
  static Future<String?> report(Object error, {StackTrace? stack, String category = 'crash', String severity = 'error',
      String? code, String? apiPath, int? httpStatus, String? serverReferenceId, String? screen, String? module,
      String? localRef, String? type, String? feature}) async {
    if (_depth > 0) return null;   // an error while reporting is never reported
    DBHelper.forgetIfClosed('$error');   // 27 Oct (prod ERR-WUAZL7): reopen on the next use
    _depth++;
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString('userName') ?? prefs.getString('emp_name');
      final item = buildItem(error,
          stack: stack, category: category, severity: severity, code: code, apiPath: apiPath,
          httpStatus: httpStatus, serverReferenceId: serverReferenceId, screen: screen ?? _route(), module: module,
          localRef: localRef, type: type, name: name, meta: await _meta(), feature: feature,
          context: await reportContext(feature: feature ?? WfUsage.featureOf(apiPath: apiPath, screen: screen, module: module, message: '$error')));
      // the same problem at most once a minute; the repeats are counted in the next report
      final fp = item['fingerprint'] as String;
      final now = clock();
      final seen = _seen[fp];
      if (seen != null && now.difference(seen.at) < dedupeWindow) {
        _seen[fp] = (at: seen.at, repeats: seen.repeats + 1);
        return null;
      }
      if (seen != null && seen.repeats > 0) item['message'] = '(repeated ${seen.repeats}× before) ${item['message']}';
      _seen[fp] = (at: now, repeats: 0);
      if (_seen.length > 200) _seen.remove(_seen.keys.first);
      await enqueue(item);
      if (!debugNoSend) unawaited(flush());
      return item['clientRef'] as String;
    } catch (e) {
      debugPrint('⚠️ [errors] not kept: ${e.runtimeType}');
      return null;
    } finally {
      _depth--;
    }
  }

  /// Pure: one /errors item.
  static Map<String, dynamic> buildItem(Object error, {StackTrace? stack, String category = 'crash',
      String severity = 'error', String? code, String? apiPath, int? httpStatus, String? serverReferenceId,
      String? screen, String? module, String? localRef, String? type, String? name, Map<String, dynamic>? meta,
      String? feature, bool? withFeature, Map<String, dynamic>? context}) {
    final t = type ?? (error is String ? 'Error' : error.runtimeType.toString());
    // monitoring rebuild APP-1 (29 Oct): connection failures are "network" with a NET_* code
    final net = WfErrors.networkCode(error: error, status: httpStatus, fromApi: apiPath != null);
    if (net != null) {
      category = 'network';
      code = net;
    }
    final raw = error is String ? error : '$t: $error';
    final st = WfErrors.sanitizeStack(stack?.toString() ?? '', name: name);
    var msg = WfErrors.sanitize(raw, name: name);
    if (msg.length > 1000) msg = msg.substring(0, 1000);
    if (localRef != null) msg = '[$localRef] $msg';
    final m = meta ?? const {};
    return <String, dynamic>{
      'clientRef': const Uuid().v4(),
      'occurredAt': clock().toUtc().toIso8601String(),
      'appVersion': m['appVersion'] ?? '',
      'build': m['build'] ?? 0,
      'flavour': appFlavor ?? 'prod',
      'device': m['device'] ?? (defaultTargetPlatform == TargetPlatform.iOS ? const {'model': '', 'os': 'ios', 'sdk': 0} : const {'model': '', 'os': 'android', 'sdk': 0}),
      // prod v1.9.0 (Work-Force 21 Oct): one value over its limit refuses the whole batch (400) —
      // every text is cut to the server's limit
      'screen': clip(WfErrors.sanitize(screen ?? '', name: name), 200),
      'module': clip(module ?? _moduleOf(screen ?? apiPath ?? ''), 60),
      'category': category,
      'severity': severity,
      if (code != null) 'code': clip(code, 80),
      if (apiPath != null) 'apiPath': clip(apiPath, 300),
      if (httpStatus != null) 'httpStatus': httpStatus,
      if (serverReferenceId != null && serverReferenceId.startsWith('ERR-')) 'serverReferenceId': clip(serverReferenceId, 40),
      'message': msg,
      'stack': clip(st, 20000),
      'fingerprint': WfErrors.fingerprint(category: category, type: t, code: code, message: msg, stack: st, apiPath: apiPath),
      // monitoring rebuild APP-3a (29 Oct): screenKey, action, online, network, occurredAtServer
      ...?context,
      // Phase D (28 Oct): the feature the error belongs to (issues match on feature + fingerprint) —
      // only to a server that knows the field (server 1.17: /config has a "usage" block)
      if (withFeature ?? WfUsage.serverKnowsFeature)
        'feature': feature ?? WfUsage.featureOf(apiPath: apiPath, screen: screen, module: module, message: raw),
    };
  }

  /// The facts around a report (APP-3a): the §36 screen in front, the employee's last action
  /// (or auto:<feature> in the background), the connection now and the phone time corrected by
  /// the last measured server clock offset (null when none in the last 7 days).
  static Future<Map<String, dynamic>> reportContext({String? feature}) async {
    final front = !WfBackgroundSync.inBackground && WfPerf.inFront;
    final network = await WfPerf.networkNow();
    int? offsetMs;
    try {
      final p = await SharedPreferences.getInstance();
      final last = jsonDecode(p.getString(WfTimeCheck.kLast) ?? '{}') as Map;
      final at = DateTime.tryParse('${last['at'] ?? ''}');
      if (at != null && clock().difference(at).abs() < const Duration(days: 7) && last['offsetMs'] is num) {
        offsetMs = (last['offsetMs'] as num).toInt();
      }
    } catch (_) {}
    return contextOf(
        screenKey: front ? WfPerf.currentScreen : null,
        action: WfAction.actionFor(inFront: front, last: WfAction.last, feature: feature),
        network: network,
        offsetMs: offsetMs,
        now: clock());
  }

  /// Pure: the APP-3a fields. [offsetMs] = phone − server.
  static Map<String, dynamic> contextOf({String? screenKey, required String action, required String network,
      int? offsetMs, required DateTime now}) => {
        'screenKey': screenKey,
        'action': action,
        'online': network != 'none',
        'network': network,
        'occurredAtServer': offsetMs == null ? null : now.toUtc().subtract(Duration(milliseconds: offsetMs)).toIso8601String(),
      };

  /// Pure: a report as a server before 1.18 takes it — category "api", no APP-3a fields.
  static Map<String, dynamic> olderShape(Map<String, dynamic> item) => {
        for (final e in item.entries)
          if (!const {'screenKey', 'action', 'online', 'network', 'occurredAtServer'}.contains(e.key)) e.key: e.value,
        'category': 'api',
      };

  /// Pure: [s] cut to at most [max] characters.
  static String clip(String s, int max) => s.length > max ? s.substring(0, max) : s;

  static String _moduleOf(String s) {
    final p = s.split('/').where((x) => x.isNotEmpty && !x.startsWith(':')).toList();
    return p.isEmpty ? 'app' : p.first.split('?').first.split(' ').first;
  }

  /// main sets this to the GetX route (Get.currentRoute); background isolates have none.
  static String Function() routeOf = () => '';
  /// prod (30 Oct, APP-001): `context.toString()` of an ErrorDescription is "Instance of
  /// 'ErrorDescription'" in a release build — the route, then the description's own text.
  static String errorScreen(String route, DiagnosticsNode? context) =>
      [route, describeNode(context)].where((x) => x.isNotEmpty).join(' · ');

  /// prod (31 Oct, ISS-0003): release builds print a DiagnosticsNode as "Instance of '…'", so a
  /// gesture crash said nothing about where it was. Reads the node's own name and value instead
  /// ("while routing a pointer event", "Handler: onTap", "Recognizer: TapGestureRecognizer").
  /// Never throws; '' when nothing readable is left.
  static String describeNode(DiagnosticsNode? n) {
    if (n == null) return '';
    String typeOnly(String s) => s.replaceAllMapped(RegExp(r"Instance of '([^']+)'"), (m) => m[1]!);
    try {
      String s = '';
      if (n is DiagnosticsProperty) {
        final v = n.value;
        final text = typeOnly(v is List ? v.join('') : '${v ?? ''}').trim();
        final name = (n.name ?? '').trim();
        s = name.isEmpty ? text : text.isEmpty ? name : '$name: $text';
      }
      if (s.isEmpty) s = typeOnly(n.toDescription()).trim();
      return s.length > 200 ? s.substring(0, 200) : s;
    } catch (_) {
      return '';
    }
  }

  /// The FlutterError's extra lines (gesture handler, recognizer, pointer event, the widget being
  /// built …), release-safe, at most [max] lines. '' when the error has none.
  static String errorInfo(FlutterErrorDetails d, {int max = 6}) {
    try {
      final nodes = d.informationCollector?.call() ?? const <DiagnosticsNode>[];
      return nodes.map(describeNode).where((x) => x.isNotEmpty).take(max).join('\n');
    } catch (_) {
      return '';
    }
  }

  static String _route() {
    try {
      return routeOf();
    } catch (_) {
      return '';
    }
  }

  static Map<String, dynamic>? _metaCache;
  static Future<Map<String, dynamic>> _meta() async {
    if (_metaCache != null) return _metaCache!;
    final m = <String, dynamic>{};
    try {
      final p = await PackageInfo.fromPlatform();
      m['appVersion'] = p.version;
      m['build'] = int.tryParse(p.buildNumber) ?? 0;
    } catch (_) {}
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final i = await DeviceInfoPlugin().iosInfo;
        m['device'] = {'model': clip(i.utsname.machine, 100), 'os': clip('iOS ${i.systemVersion}', 100), 'sdk': 0};
      } catch (_) {}
      return _metaCache = m;
    }
    try {
      final a = await DeviceInfoPlugin().androidInfo;
      m['device'] = {'model': clip('${a.manufacturer} ${a.model}', 100), 'os': clip('Android ${a.version.release}', 100), 'sdk': a.version.sdkInt};
    } catch (_) {}
    return _metaCache = m;
  }

  // ── encrypted queue ───────────────────────────────────────────────────────
  static Future<Directory> _dir() async {
    final d = debugDir ?? Directory('${(await getApplicationSupportDirectory()).path}/wf_errors');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<List<File>> _files() async {
    final d = await _dir();
    final f = (await d.list().toList()).whereType<File>().where((x) => x.path.endsWith('.wfe')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return f;
  }

  /// One sealed file per report (oldest first by name); over [cap] the oldest are dropped + counted.
  static Future<void> enqueue(Map<String, dynamic> item) async {
    final d = await _dir();
    final at = clock().microsecondsSinceEpoch.toString().padLeft(20, '0');
    final f = File('${d.path}/${at}_${item['clientRef']}.wfe');
    await WfVault.writeFile(f, utf8.encode(jsonEncode(item)));
    final all = await _files();
    if (all.length > cap) {
      final drop = all.take(all.length - cap).toList();
      for (final x in drop) {
        try {
          await x.delete();
        } catch (_) {}
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(kDropped, (prefs.getInt(kDropped) ?? 0) + drop.length);
      } catch (_) {}
    }
  }

  @visibleForTesting
  static Future<List<Map<String, dynamic>>> pending() async {
    final out = <Map<String, dynamic>>[];
    for (final f in await _files()) {
      try {
        out.add(Map<String, dynamic>.from(jsonDecode(utf8.decode(await WfVault.readFile(f))) as Map));
      } catch (_) {
        try {
          await f.delete();   // damaged / sealed with a key that is gone (sign-out wipe)
        } catch (_) {}
      }
    }
    return out;
  }

  /// Pure: the reply → {clientRef: ERR-…} for the accepted reports.
  static Map<String, String> referenceIds(Object? reply) {
    if (reply is! Map || reply['referenceIds'] is! Map) return const {};
    return {
      for (final e in (reply['referenceIds'] as Map).entries)
        if (e.value is String) '${e.key}': e.value as String,
    };
  }

  /// Pure: the accepted clientRefs of a reply.
  static Set<String> accepted(Object? reply) =>
      reply is Map && reply['accepted'] is List ? (reply['accepted'] as List).map((e) => '$e').toSet() : <String>{};

  static bool _sending = false;

  /// Sends what waits (shared scheduler, after each report, at start). Never throws.
  static const String kPauseUntil = 'wf_errors_pause_until';

  static Future<void> flush() async {
    if (_sending) return;
    _sending = true;
    try {
      if (debugPost == null) {
        if (await WfServerSwitch.blocked()) return;           // never to another server
        final token = await WfAuth.token();
        if (token == null || token.isEmpty) return;           // kept for the next sign-in
      }
      final prefs = await SharedPreferences.getInstance();
      final pause = DateTime.tryParse(prefs.getString(kPauseUntil) ?? '');
      if (debugPost == null && pause != null && DateTime.now().isBefore(pause)) return;
      final items = await pending();
      if (items.isEmpty) return;
      final dropped = prefs.getInt(kDropped) ?? 0;
      if (dropped > 0) items.first['message'] = '(+$dropped older reports dropped on the phone) ${items.first['message']}';
      for (var i = 0; i < items.length; i += batch) {
        final part = items.sublist(i, i + batch > items.length ? items.length : i + batch);
        final body = {'errors': part};
        final r = debugPost != null ? await debugPost!('/errors', body) : await WfApi.post('/errors', body);
        if (r.statusCode == 400 || r.statusCode == 413 || r.statusCode == 422) {
          // 28 Oct (parity audit): one bad report must not take the other 49 with it — sent one by one,
          // only the refused ones are dropped (a batch of one: its answer is already here)
          for (final one in part) {
            final b1 = {'errors': [one]};
            final r1 = part.length == 1 ? r : debugPost != null ? await debugPost!('/errors', b1) : await WfApi.post('/errors', b1);
            if ((r1.statusCode == 400 || r1.statusCode == 422) && one['category'] == 'network') {
              // a server before 1.18 refuses category "network": the same report as before (api)
              final old = olderShape(one);
              final b2 = {'errors': [old]};
              final r2 = debugPost != null ? await debugPost!('/errors', b2) : await WfApi.post('/errors', b2);
              if (r2.statusCode >= 200 && r2.statusCode < 300) {
                Object? j2;
                try { j2 = jsonDecode(r2.body); } catch (_) {}
                await _remove({'${one['clientRef']}', ...accepted(j2)});
                await _keepRefs(prefs, referenceIds(j2));
                continue;
              }
              if (r2.statusCode != 400 && r2.statusCode != 413 && r2.statusCode != 422) return;   // later
              await _remove({'${one['clientRef']}'});
            } else if (r1.statusCode == 400 || r1.statusCode == 413 || r1.statusCode == 422) {
              await _remove({'${one['clientRef']}'});
            } else if (r1.statusCode >= 200 && r1.statusCode < 300) {
              Object? j1;
              try { j1 = jsonDecode(r1.body); } catch (_) {}
              await _remove(accepted(j1));
              await _keepRefs(prefs, referenceIds(j1));
            } else {
              return;   // later
            }
          }
          continue;
        }
        // prod (20 Oct): a server without /errors yet answers 404 — wait 6 h, don't retry every minute
        if (r.statusCode == 404) {
          await prefs.setString(kPauseUntil, DateTime.now().add(const Duration(hours: 6)).toIso8601String());
          return;
        }
        if (r.statusCode < 200 || r.statusCode >= 300) return;          // later
        Object? j;
        try {
          j = jsonDecode(r.body);
        } catch (_) {}
        final ok = accepted(j);
        if (ok.isEmpty) return;                                         // e.g. captured at sign-out
        if (dropped > 0 && i == 0) await prefs.remove(kDropped);
        await _remove(ok);
        await _keepRefs(prefs, referenceIds(j));
      }
    } catch (_) {
      // offline / signed out: kept for later
    } finally {
      _sending = false;
    }
  }

  static Future<void> _remove(Set<String> refs) async {
    for (final f in await _files()) {
      final name = f.uri.pathSegments.last;
      if (refs.any((r) => name.endsWith('_$r.wfe'))) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  static Future<void> _keepRefs(SharedPreferences prefs, Map<String, String> refs) async {
    if (refs.isEmpty) return;
    Map<String, dynamic> m = {};
    try {
      m = Map<String, dynamic>.from(jsonDecode(prefs.getString(kRefs) ?? '{}') as Map);
    } catch (_) {}
    m.addAll(refs);
    while (m.length > 100) {
      m.remove(m.keys.first);
    }
    await prefs.setString(kRefs, jsonEncode(m));
  }

  /// The server's reference for a report sent earlier (support look-ups).
  static Future<String?> referenceFor(String clientRef) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final m = jsonDecode(prefs.getString(kRefs) ?? '{}') as Map;
      return m[clientRef] as String?;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _seen.clear();
    _depth = 0;
    _sending = false;
    _metaCache = const {};
  }
}

/// The calm panel of a screen part that failed to build (release / profile only).
class WfErrorPanel extends StatelessWidget {
  final String reference;
  const WfErrorPanel({super.key, required this.reference});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Material(
      color: cs.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.info_outline, color: cs.primary),
              const SizedBox(height: 8),
              Text(
                'Something went wrong on this screen. Please go back and try again. Reference ID: $reference',
                textAlign: TextAlign.center,
                softWrap: true,
                style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurface),
              ),
            ],
          )),
        ),
      ),
    );
  }
}
