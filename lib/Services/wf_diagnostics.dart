// ═════════════════════════════════════════════════════════════════════════════
// WfDiagnostics — owner (20 Oct): "Send diagnostics" in Settings.
//
// A summary of everything still unsent on this phone, per stream: how many, and the oldest
// one's time. Plus the app version, flavour, last successful sync and the battery /
// background-restriction status. NO personal data: no coordinates, photos, tokens, passwords,
// names or record contents — counts and times only.
//
// Sources (read only, nothing here writes):
//   • SyncStreams.load(): attendance + location tables, break / native / late-selfie queues,
//     field ops / Help Desk / CRM, travel, visits, presence checks, the phone-status prefs
//     queues (WfQueueLock users) and the signed-out stores (WfOutbox.storedCount)
//   • the phone-check tables (fake GPS, battery, power off events)
//   • WfRefused: records not accepted, and "Damaged on the phone"
//   • WfOutbox.pendingCounts(): the total the sign-out uses (the same number in both places)
//
// Upload: the only device upload route is POST /device/logs?requestId=<id> (SEND_LOGS), and it
// needs a request id the SERVER issued (an unknown id is answered 404 and dropped). So this
// summary rides inside the SEND_LOGS file (WfDeviceLogs' summary, key 'unsent') — the same
// route and multipart body — whenever an admin asks for logs.
// "Send now" (owner, 20 Oct; route agreed with Work-Force, live after server v1.8.4):
// POST {mobile}/device/diagnostics with toUploadJson() → 200 {receivedAt}. Server limit 6/h per
// install; the phone keeps its own 6/h limit. 404 (not live yet) or any failure is quiet:
// "Couldn't send right now; your records are safe on this phone". "Copy summary" stays.
// Server batch (next release): 429 RATE_LIMITED + Retry-After → the wait is stored and "Send
// now" answers the try-later text until it passes; 400 → the same quiet "couldn't send".
// Heartbeat: the same `unsent` object (counts + oldest times) rides on POST /heartbeat at most
// once per 15 min per install (heartbeatUnsent); old servers drop unknown keys.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:flutter/services.dart' show MethodChannel, appFlavor;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:battery_plus/battery_plus.dart';

import '../Database/db_helper.dart';
import 'wf_api.dart';
import '../ui/sync_streams.dart';
import 'wf_outbox.dart';
import 'wf_refused.dart';

class DiagStream {
  final String name;
  final int count;
  final DateTime? oldest;
  const DiagStream(this.name, this.count, [this.oldest]);

  Map<String, dynamic> toJson() =>
      {'name': name, 'count': count, if (oldest != null) 'oldest': oldest!.toUtc().toIso8601String()};
}

class DiagReport {
  final DateTime at;
  final List<DiagStream> streams;   // every stream, also the empty ones
  final int pendingTotal;           // WfOutbox.pendingCounts() total (the sign-out's number)
  final int refused;                // "Not accepted" list (incl. damaged)
  final int damaged;                // of [refused]: "Damaged on the phone"
  final String version, build, flavour;
  final DateTime? lastSync;
  final bool? batteryOptimised;     // null = unknown
  final bool? backgroundRestricted; // null = unknown / not Android 9+
  final int? batteryLevel;          // percent, null = unknown
  final bool? batterySaver;         // null = unknown

  const DiagReport({
    required this.at,
    required this.streams,
    this.pendingTotal = 0,
    this.refused = 0,
    this.damaged = 0,
    this.version = '',
    this.build = '',
    this.flavour = 'prod',
    this.lastSync,
    this.batteryOptimised,
    this.backgroundRestricted,
    this.batteryLevel,
    this.batterySaver,
  });

  int get unsent => streams.fold(0, (a, s) => a + s.count);
  List<DiagStream> get waiting => streams.where((s) => s.count > 0).toList();

  Map<String, dynamic> toJson() => {
        'at': at.toUtc().toIso8601String(),
        'unsent': unsent,
        'pendingTotal': pendingTotal,
        'streams': [for (final s in streams) if (s.count > 0) s.toJson()],
        'refused': refused,
        'damaged': damaged,
        'app': {'version': version, 'build': build, 'flavour': flavour},
        if (lastSync != null) 'lastSync': lastSync!.toUtc().toIso8601String(),
        if (batteryOptimised != null) 'batteryOptimised': batteryOptimised,
        if (backgroundRestricted != null) 'backgroundRestricted': backgroundRestricted,
      };

  /// Which upload bucket a stream belongs to (clock / points / events / files / requests).
  static String bucketOf(String name) {
    if (name == WfDiagnostics.attendanceStream) return 'clock';
    if (name == 'Location points') return 'points';
    if (name.startsWith('Photos')) return 'files';
    if (name == 'Events and breaks' || name.startsWith('Phone checks')) return 'events';
    return 'requests';
  }

  /// The body of POST /device/diagnostics (the shape agreed with Work-Force). Counts and times only.
  Map<String, dynamic> toUploadJson() {
    final unsentMap = <String, Map<String, dynamic>>{
      for (final k in const ['clock', 'points', 'events', 'files', 'requests']) k: {'count': 0, 'oldestAt': null},
    };
    final oldestOf = <String, DateTime>{};
    for (final s in streams) {
      final b = bucketOf(s.name);
      unsentMap[b]!['count'] = (unsentMap[b]!['count'] as int) + s.count;
      final o = s.oldest;
      if (s.count > 0 && o != null && (oldestOf[b] == null || o.isBefore(oldestOf[b]!))) oldestOf[b] = o;
    }
    oldestOf.forEach((b, o) => unsentMap[b]!['oldestAt'] = o.toUtc().toIso8601String());
    // Server fields are optional, not nullable: leave unknown values out instead of sending null.
    for (final m in unsentMap.values) {
      m.removeWhere((_, v) => v == null);
    }
    final battery = <String, dynamic>{'level': batteryLevel, 'saver': batterySaver, 'optimized': batteryOptimised}
      ..removeWhere((_, v) => v == null);
    return {
      'at': at.toUtc().toIso8601String(),
      'appVersion': version,
      'build': int.tryParse(build.trim()) ?? 0,   // prod v1.9.0 (Work-Force 21 Oct): build is an INT
      'flavour': flavour,
      if (lastSync != null) 'lastSyncAt': lastSync!.toUtc().toIso8601String(),
      if (battery.isNotEmpty) 'battery': battery,
      'unsent': unsentMap,
      'refused': refused,
      'damaged': damaged,
    };
  }
}

enum DiagSendResult { sent, tooSoon, notNow }

class WfDiagnostics {
  WfDiagnostics._();

  static const String attendanceStream = 'Attendance (clock-in / clock-out)';
  static const String kLastSync = 'attendance_last_sync_at';
  static const MethodChannel _loc = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');

  // ── pure ────────────────────────────────────────────────────────────────

  /// "just now" · "5 min ago" · "2 h ago" · "3 days ago".
  static String ago(DateTime t, DateTime now) {
    final d = now.difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} day${d.inDays == 1 ? '' : 's'} ago';
  }

  static String _oldest(DateTime? t, DateTime now) => t == null ? '' : ' (oldest ${ago(t, now)})';

  /// The plain-words headline: "All your attendance is sent" or
  /// "3 punches waiting to send (oldest 2 h ago)".
  static String headline(DiagReport r, DateTime now) {
    if (r.unsent == 0) return 'All your attendance is sent';
    final att = r.streams.where((s) => s.name == attendanceStream && s.count > 0).toList();
    if (att.isNotEmpty) {
      final n = att.first.count;
      return '$n punch${n == 1 ? '' : 'es'} waiting to send${_oldest(att.first.oldest, now)}';
    }
    DateTime? oldest;
    for (final s in r.waiting) {
      if (s.oldest != null && (oldest == null || s.oldest!.isBefore(oldest))) oldest = s.oldest;
    }
    return '${r.unsent} record${r.unsent == 1 ? '' : 's'} waiting to send${_oldest(oldest, now)}';
  }

  /// One line per waiting stream: "Location points: 120 waiting (oldest 3 h ago)".
  static String streamLine(DiagStream s, DateTime now) => '${s.name}: ${s.count} waiting${_oldest(s.oldest, now)}';

  static String batteryText(DiagReport r) {
    if (r.backgroundRestricted == true) return 'Background use is restricted';
    if (r.batteryOptimised == true) return 'Battery optimisation is on';
    if (r.batteryOptimised == false) return 'Allowed to run in the background';
    return 'Not known';
  }

  /// The text "Copy summary" puts on the clipboard (no personal data).
  static String toText(DiagReport r, DateTime now) {
    final b = StringBuffer()
      ..writeln('GPS WorkForce Monitor — diagnostics')
      ..writeln(headline(r, now));
    for (final s in r.waiting) {
      b.writeln('• ${streamLine(s, now)}');
    }
    if (r.refused > 0) b.writeln('• Not accepted by the server: ${r.refused}');
    if (r.damaged > 0) b.writeln('• Damaged on the phone: ${r.damaged}');
    b
      ..writeln('App: ${r.version}${r.build.isEmpty ? '' : ' (${r.build})'} · ${r.flavour}')
      ..writeln('Last sync: ${r.lastSync == null ? 'never' : ago(r.lastSync!, now)}')
      ..writeln('Battery: ${batteryText(r)}')
      ..write('Made: ${r.at.toUtc().toIso8601String()}');
    return b.toString();
  }

  // ── collect ─────────────────────────────────────────────────────────────

  static Future<T?> _try<T>(Future<T> Function() f) async {
    try { return await f(); } catch (_) { return null; }
  }

  /// Fake GPS / battery / power-off rows not yet sent (with the oldest row's time).
  static Future<DiagStream> _phoneChecks() async {
    var n = 0;
    DateTime? oldest;
    try {
      final db = await DBHelper().database;
      for (final t in [
        [DBHelper.fakeGpsTable, 'posted', 'detected_at'],
        [DBHelper.batteryEventsTable, 'synced', 'created_at'],
        [DBHelper.powerOffEventsTable, 'synced', 'created_at'],
      ]) {
        try {
          final r = await db.rawQuery('SELECT COUNT(*) c, MIN(${t[2]}) o FROM ${t[0]} WHERE COALESCE(${t[1]},0)=0');
          n += (r.first['c'] as int?) ?? 0;
          final o = SyncStreams.parseUtcNaive(r.first['o']);
          if (o != null && (oldest == null || o.isBefore(oldest))) oldest = o;
        } catch (_) {}
      }
    } catch (_) {}
    return DiagStream('Phone checks (GPS, battery, power)', n, oldest);
  }

  /// Battery optimisation on (true) / off (false) / unknown (null).
  static Future<bool?> batteryOptimised() async {
    if (!Platform.isAndroid) return null;
    final ignored = await _try(() async =>
        (await _loc.invokeMethod<bool>('isBatteryOptimizationIgnored')) ??
        (await Permission.ignoreBatteryOptimizations.status).isGranted);
    return ignored == null ? null : !ignored;
  }

  /// "Background restricted" in App info (Android 9+), or null.
  static Future<bool?> backgroundRestricted() async {
    if (!Platform.isAndroid) return null;
    return _try<bool?>(() => _loc.invokeMethod<bool>('isBackgroundRestricted'));
  }

  /// The whole summary. Never throws.
  static Future<DiagReport> collect() async {
    final streams = <DiagStream>[];
    for (final s in await _try(SyncStreams.load) ?? const <SyncStream>[]) {
      streams.add(DiagStream(s.title, s.waiting + s.refused, s.oldest));
    }
    streams.add(await _phoneChecks());
    var refused = 0, damaged = 0;
    for (final e in await _try(WfRefused.all) ?? const <Map<String, dynamic>>[]) {
      refused++;
      if ('${e['message']}' == 'Damaged on the phone') damaged++;
    }
    final pkg = await _try(PackageInfo.fromPlatform);
    final prefs = await _try(SharedPreferences.getInstance);
    final pending = await _try(WfOutbox.pendingCounts) ?? const <String, int>{};
    return DiagReport(
      at: DateTime.now(),
      streams: streams,
      pendingTotal: WfOutbox.total(pending),
      refused: refused,
      damaged: damaged,
      version: pkg?.version ?? '',
      build: pkg?.buildNumber ?? '',
      flavour: appFlavor ?? 'prod',
      lastSync: latestSync(prefs),
      batteryOptimised: await batteryOptimised(),
      backgroundRestricted: await backgroundRestricted(),
      batteryLevel: await _try(() => Battery().batteryLevel),
      batterySaver: await _try(() => Battery().isInBatterySaveMode),
    );
  }

  /// Coordinator (20 Oct, Pixel): the last successful sync of ANY kind — a punch upload, a finished
  /// sync run (even 0 records), a heartbeat or /config answered by the server.
  static const String kLastSyncAny = 'wf_last_sync_any_at';
  static DateTime? latestSync(SharedPreferences? prefs) {
    DateTime? best;
    for (final k in [kLastSync, kLastSyncAny, 'wf_config_fetched_at']) {
      final t = DateTime.tryParse(prefs?.getString(k) ?? '');
      if (t != null && (best == null || t.isAfter(best))) best = t;
    }
    return best;
  }

  // ── send ────────────────────────────────────────────────────────────────

  static const String kSentTimes = 'wf_diag_sent_times';
  static const int maxPerHour = 6;   // the server's limit per install, kept on the phone too
  static const String notNowText = "Couldn't send right now; your records are safe on this phone";
  static const String tooSoonText = 'Diagnostics were sent several times this hour. Try again later; your records are safe on this phone';
  static const String sentText = 'Diagnostics sent. Thank you.';

  /// Pure: sends in the last hour (of [times]) below the limit?
  static bool mayUpload(List<DateTime> times, DateTime now) =>
      times.where((t) => now.difference(t) < const Duration(hours: 1)).length < maxPerHour;

  @visibleForTesting
  static Future<int> Function(Map<String, dynamic> body)? debugPost;
  /// Test hook with headers (Retry-After); wins over [debugPost].
  @visibleForTesting
  static Future<http.Response> Function(Map<String, dynamic> body)? debugPostResponse;

  /// The server's Retry-After (429), as the time "Send now" may try again.
  static const String kRetryAfterUntil = 'wf_diag_retry_after_until';

  /// Pure: Retry-After (delta seconds or an HTTP date) → the time it ends, or null.
  static DateTime? retryAfterUntil(String? header, DateTime now) {
    final h = header?.trim() ?? '';
    if (h.isEmpty) return null;
    final secs = int.tryParse(h);
    if (secs != null) return secs < 0 ? null : now.add(Duration(seconds: secs));
    try {
      return HttpDate.parse(h);
    } catch (_) {
      return null;
    }
  }

  /// POST /device/diagnostics. Never throws, never shows a raw error. 404 (route not live yet),
  /// 429, offline or anything else → [DiagSendResult.notNow].
  static Future<DiagSendResult> upload([DiagReport? report]) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final times = (prefs.getStringList(kSentTimes) ?? const <String>[])
          .map(DateTime.tryParse).whereType<DateTime>()
          .where((t) => now.difference(t) < const Duration(hours: 1)).toList();
      final wait = DateTime.tryParse(prefs.getString(kRetryAfterUntil) ?? '');
      if (wait != null && now.isBefore(wait)) return DiagSendResult.tooSoon;
      if (!mayUpload(times, now)) return DiagSendResult.tooSoon;
      // counted at the try (the server counts requests, not successes)
      await prefs.setStringList(kSentTimes, [...times.map((t) => t.toIso8601String()), now.toIso8601String()]);
      final body = (report ?? await collect()).toUploadJson();
      final http.Response? res = debugPostResponse != null
          ? await debugPostResponse!(body)
          : debugPost != null
              ? null
              : await WfApi.post('/device/diagnostics', body).timeout(const Duration(seconds: 20));
      final status = res?.statusCode ?? await debugPost!(body);
      if (status >= 200 && status < 300) return DiagSendResult.sent;
      if (status == 429) {
        // RATE_LIMITED: respect the server's Retry-After, then the try-later text
        final until = retryAfterUntil(res?.headers['retry-after'], now);
        if (until != null) await prefs.setString(kRetryAfterUntil, until.toIso8601String());
        debugPrint('ℹ️ [DIAG] upload rate limited until $until (quiet)');
        return DiagSendResult.tooSoon;
      }
      // 400 (body not accepted), 404 (not live), 5xx … → the same quiet "couldn't send"
      debugPrint('ℹ️ [DIAG] upload answered $status (quiet)');
      return DiagSendResult.notNow;
    } catch (e) {
      debugPrint('ℹ️ [DIAG] upload not sent (quiet): ${e.runtimeType}');
      return DiagSendResult.notNow;
    }
  }

  // ── heartbeat ───────────────────────────────────────────────────────────

  static const String kHeartbeatUnsentAt = 'wf_diag_heartbeat_unsent_at';
  static const Duration heartbeatUnsentEvery = Duration(minutes: 15);

  /// Pure: is the heartbeat's `unsent` object due (none sent yet, or 15 min since the last)?
  static bool heartbeatUnsentDue(DateTime? last, DateTime now) =>
      last == null || now.difference(last) >= heartbeatUnsentEvery || now.isBefore(last);

  @visibleForTesting
  static Future<DiagReport> Function()? debugCollect;

  /// The `unsent` object (toUploadJson's: counts and oldest times only) for POST /heartbeat, at
  /// most once per 15 min per install; null otherwise. Never throws.
  static Future<Map<String, dynamic>?> heartbeatUnsent([DateTime? at]) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = at ?? DateTime.now();
      if (!heartbeatUnsentDue(DateTime.tryParse(prefs.getString(kHeartbeatUnsentAt) ?? ''), now)) return null;
      final unsent = (await (debugCollect ?? collect)()).toUploadJson()['unsent'];
      if (unsent is! Map<String, dynamic>) return null;
      await prefs.setString(kHeartbeatUnsentAt, now.toIso8601String());
      return unsent;
    } catch (e) {
      debugPrint('ℹ️ [DIAG] heartbeat unsent skipped: ${e.runtimeType}');
      return null;
    }
  }

  static String sendText(DiagSendResult r) => switch (r) {
        DiagSendResult.sent => sentText,
        DiagSendResult.tooSoon => tooSoonText,
        DiagSendResult.notNow => notNowText,
      };

  /// For the SEND_LOGS file: the summary as JSON, or null.
  static Future<Map<String, dynamic>?> summaryJson() async {
    try {
      return (await collect()).toJson();
    } catch (e) {
      debugPrint('⚠️ [DIAG] $e');
      return null;
    }
  }
}
