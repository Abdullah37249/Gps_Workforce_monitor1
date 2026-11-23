// ═════════════════════════════════════════════════════════════════════════════
// WfUsage — success signals (Phase D, Work-Force usage contract v1, 28 Oct; owner-approved)
//
// Counts of successful / failed use per feature, so a fix can be proved by real use ("used 200 times
// by 20 users on build 82 with 0 repeats"). Counted on the phone per clock hour per
// (app version, build, feature, outcome, mode) and sent as POST /usage, at most one batch a minute.
//   - No personal data: feature key, outcome, count, hour window, build, platform, OS version.
//   - On only while /config says "usage": {"enabled": true} — an older server (no block) or false
//     collects and sends nothing.
//   - Finished hours only; older than 14 days skipped; 200 items a batch; each batch keeps its
//     clientRef across retries (the server answers a repeat with its first answer).
//   - 2xx: sent. 400 / other 4xx: dropped. 401 / 408 / 409 CONSENT_REQUIRED / 429 / 5xx / offline: kept.
// Feature keys are fixed: only additions later, never renames. Error reports carry the same key.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'wf_action.dart';
import 'wf_api.dart';

class WfUsage {
  WfUsage._();

  static const Set<String> features = {
    'app_start', 'home_open', 'home_tap', 'sign_in', 'sign_out', 'server_switch', 'permission_request',
    'consent_accept', 'clock_in', 'clock_out', 'break_start', 'break_end', 'selfie_capture',
    'location_upload', 'heartbeat', 'config_load', 'db_sync_battery', 'db_open', 'field_visit_submit',
    'shop_pick', 'mark_read', 'notifications_open', 'tk_mark', 'update_prompt',
    'shop_add', 'order_book', 'stock_receive', 'stock_delivery', 'leave_request', 'expense_submit',
    'task_update', 'crm_visit', 'hd_job_checkin', 'travel_start', 'travel_end',
  };

  /// The features that carry "mode": online / offline (the contract's list; omitted elsewhere).
  static const Set<String> modeFeatures = {
    'clock_in', 'clock_out', 'break_start', 'break_end', 'field_visit_submit', 'tk_mark', 'shop_add', 'order_book',
  };

  static const Set<String> outcomes = {'ok', 'fail', 'cancel'};

  static const String kCounts = 'wf_usage_counts';
  static const String kOutbox = 'wf_usage_outbox';
  static const int maxItems = 200;
  static const Duration maxAge = Duration(days: 14);

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;
  @visibleForTesting
  static bool? debugEnabled;

  static final Map<String, int> _mem = {};
  static Timer? _saveTimer;
  static bool _enabled = false;
  static bool _serverKnows = false;
  static bool _loadStarted = false;

  /// The server takes "feature" on /errors (1.17+: its /config carries a "usage" block). An older
  /// server may refuse an unknown field, so it is left out there.
  static bool get serverKnowsFeature => _serverKnows;
  static String _version = '';
  static int _build = 0;
  static DateTime? _lastSend;
  static Future<void>? _flushing;

  /// Pure: the contract's key pattern (unknown keys are stored by the server as unlisted).
  static bool validKey(String k) => RegExp(r'^[a-z][a-z0-9_]{1,39}$').hasMatch(k);

  /// Pure: the start of [t]'s clock hour, UTC.
  static DateTime hourOf(DateTime t) {
    final u = t.toUtc();
    return DateTime.utc(u.year, u.month, u.day, u.hour);
  }

  /// Pure: the stored key of one counter.
  static String keyOf({required String version, required int build, required DateTime hour,
      required String feature, required String outcome, String? mode}) =>
      [version, '$build', hour.toIso8601String(), feature, outcome, mode ?? ''].join('|');

  /// Pure: the mode sent for [feature] (null where the contract leaves it out or it is unknown).
  static String? modeFor(String feature, bool? offline) =>
      offline == null || !modeFeatures.contains(feature) ? null : (offline ? 'offline' : 'online');

  /// [note] with the mode read from the phone's connection now (for actions saved before sending).
  static Future<void> noteNow(String feature, {String outcome = 'ok'}) async {
    if (!(debugEnabled ?? _enabled)) return;
    bool? offline;
    try {
      offline = (await Connectivity().checkConnectivity()).every((c) => c == ConnectivityResult.none);
    } catch (_) {}
    note(feature, outcome: outcome, offline: offline);
  }

  /// Reads the /config switch (and the app's own version) — called at start and after every /config.
  static Future<void> load() async {
    _loadStarted = true;
    try {
      final cfg = await WfConfig.cached();
      final u = cfg?['usage'];
      _serverKnows = u is Map;
      _enabled = u is Map && u['enabled'] == true;
    } catch (_) {
      _enabled = false;
    }
    if (_build == 0) {
      try {
        final p = await PackageInfo.fromPlatform();
        _version = p.version;
        _build = int.tryParse(p.buildNumber) ?? 0;
      } catch (_) {}
    }
    if (!(debugEnabled ?? _enabled)) {
      _mem.clear();   // switched off: nothing kept
      try {
        final p = await SharedPreferences.getInstance();
        await p.remove(kCounts);
        await p.remove(kOutbox);
      } catch (_) {}
    }
  }

  /// Counts one use of [feature]. [offline] sets the mode on the features that carry one.
  /// Cheap (memory only; saved within 30 s) and never throws.
  static void note(String feature, {String outcome = 'ok', bool? offline}) {
    if (outcome == 'ok') WfAction.feature(feature);   // APP-3a: the employee's last action
    if (!_loadStarted) {
      _loadStarted = true;   // a background engine reads the switch on its first count
      unawaited(load());
    }
    try {
      if (!(debugEnabled ?? _enabled) || !validKey(feature) || !outcomes.contains(outcome)) return;
      final k = keyOf(version: _version, build: _build, hour: hourOf(clock()), feature: feature,
          outcome: outcome, mode: modeFor(feature, offline));
      _mem[k] = (_mem[k] ?? 0) + 1;
      _saveTimer ??= Timer(const Duration(seconds: 30), () {
        _saveTimer = null;
        unawaited(save());
      });
    } catch (_) {}
  }

  /// Adds the counts in memory to the stored ones (re-read first: the background engine counts too).
  static Future<void> save() async {
    if (_mem.isEmpty) return;
    final add = Map<String, int>.of(_mem);
    _mem.clear();
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final stored = _decodeCounts(p.getString(kCounts));
      add.forEach((k, v) => stored[k] = (stored[k] ?? 0) + v);
      await p.setString(kCounts, jsonEncode(stored));
    } catch (_) {}
  }

  static Map<String, int> _decodeCounts(String? raw) {
    try {
      final m = jsonDecode(raw ?? '{}') as Map;
      return {for (final e in m.entries) '${e.key}': (e.value as num).toInt()};
    } catch (_) {
      return {};
    }
  }

  /// Pure: the finished hours of [counts] as batches (one app version + build each, up to [max]
  /// items), and the counts still open (the current hour). Hours older than 14 days are dropped.
  static ({List<Map<String, dynamic>> batches, Map<String, int> open}) pack(Map<String, int> counts, DateTime now,
      {int max = maxItems}) {
    final open = <String, int>{};
    final byBuild = <String, List<Map<String, dynamic>>>{};
    final current = hourOf(now);
    final oldest = now.toUtc().subtract(maxAge);
    counts.forEach((k, n) {
      final p = k.split('|');
      if (p.length != 6 || n <= 0) return;
      final from = DateTime.tryParse(p[2]);
      if (from == null || from.isBefore(oldest)) return;
      if (!from.isBefore(current)) {
        open[k] = n;
        return;
      }
      byBuild.putIfAbsent('${p[0]}|${p[1]}', () => []).add({
        'feature': p[3],
        'outcome': p[4],
        'count': n.clamp(1, 100000),
        'from': from.toIso8601String(),
        'to': from.add(const Duration(hours: 1)).toIso8601String(),
        if (p[5].isNotEmpty) 'mode': p[5],
      });
    });
    final batches = <Map<String, dynamic>>[];
    byBuild.forEach((vb, items) {
      final i = vb.indexOf('|');
      for (var s = 0; s < items.length; s += max) {
        batches.add({
          'appVersion': vb.substring(0, i),
          'build': int.tryParse(vb.substring(i + 1)) ?? 0,
          'items': items.sublist(s, (s + max).clamp(0, items.length)),
        });
      }
    });
    return (batches: batches, open: open);
  }

  /// Pure: what happens to a sent batch — 'sent', 'drop' or 'keep'.
  /// 409 is kept only for the consent hold (CONSENT_REQUIRED); another 409 is final.
  static String outcomeOf(int status, {String? code}) {
    if (status >= 200 && status < 300) return 'sent';
    if (status == 409) return code == 'CONSENT_REQUIRED' ? 'keep' : 'drop';
    if (status == 0 || status == 401 || status == 408 || status == 429 || status >= 500) return 'keep';
    return 'drop';
  }

  /// Sync scheduler task: moves finished hours into the outbox and sends one batch (at most one a minute).
  static Future<void> flush() => _flushing ??= _flush().whenComplete(() => _flushing = null);

  static Future<void> _flush() async {
    if (!(debugEnabled ?? _enabled)) return;
    try {
      await save();
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final packed = pack(_decodeCounts(p.getString(kCounts)), clock());
      final outbox = [...(p.getStringList(kOutbox) ?? const <String>[])];
      for (final b in packed.batches) {
        outbox.add(jsonEncode({'clientRef': const Uuid().v4(), ...b}));
      }
      // the outbox is bounded by age too: a batch whose newest window is past 14 days is dropped
      final cut = clock().toUtc().subtract(maxAge);
      outbox.removeWhere((s) {
        try {
          final items = (jsonDecode(s) as Map)['items'] as List;
          return items.every((i) => (DateTime.tryParse('${i['to']}') ?? cut).isBefore(cut));
        } catch (_) {
          return true;
        }
      });
      await p.setString(kCounts, jsonEncode(packed.open));
      await p.setStringList(kOutbox, outbox);
      if (outbox.isEmpty) return;
      final now = clock();
      if (_lastSend != null && now.difference(_lastSend!) < const Duration(minutes: 1)) return;
      if (!await WfApi.mayReport()) return;   // build 96: never from a signed-out phone
      _lastSend = now;
      final batch = Map<String, dynamic>.from(jsonDecode(outbox.first) as Map);
      int status;
      String? code;
      try {
        final r = await WfApi.post('/usage', {
          ...batch,
          'platform': Platform.isIOS ? 'ios' : 'android',
          'os': _os(),
        });
        status = r.statusCode;
        if (status == 409) code = WfApi.errorCode(r);
      } catch (_) {
        status = 0;
      }
      if (outcomeOf(status, code: code) == 'keep') return;
      await p.reload();
      final now2 = [...(p.getStringList(kOutbox) ?? const <String>[])]..remove(outbox.first);
      await p.setStringList(kOutbox, now2);
    } catch (e) {
      debugPrint('⚠️ [usage] not sent: ${e.runtimeType}');
    }
  }

  /// "14" for Android 14, "17.5.1" for iOS — the version only.
  static String _os() {
    final m = RegExp(r'\d+(\.\d+)*').firstMatch(Platform.operatingSystemVersion);
    return m?.group(0) ?? '';
  }

  /// Pure: the feature an error report belongs to, from where it happened (null = unknown).
  static String? featureOf({String? apiPath, String? screen, String? module, String? message}) {
    final a = (apiPath ?? '').split('?').first;
    if (a.isNotEmpty) {
      if (a.contains('/clock-in')) return 'clock_in';
      if (a.contains('/clock-out')) return 'clock_out';
      if (a.startsWith('/locations')) return 'location_upload';
      if (a.contains('heartbeat')) return 'heartbeat';
      if (a.startsWith('/config')) return 'config_load';
      if (a.startsWith('/battery')) return 'db_sync_battery';
      if (a.startsWith('/notifications')) return 'mark_read';
      if (a.contains('/auth/sign-in')) return 'sign_in';
      if (a.contains('/auth/sign-out')) return 'sign_out';
      if (a.startsWith('/consent')) return 'consent_accept';
      if (a.startsWith('/leave')) return 'leave_request';
      if (a.startsWith('/expense')) return 'expense_submit';
      if (a.startsWith('/tasks') || a.startsWith('/timesheet')) return 'task_update';
      if (a.startsWith('/travel')) return 'travel_start';
      if (a.startsWith('/timekeeper')) return 'tk_mark';
      if (a.startsWith('/field-ops/orders') || a.contains('/orders')) return 'order_book';
      if (a.startsWith('/field-ops/shops') || a.contains('/shops')) return 'shop_add';
      if (a.startsWith('/field-ops') || a.contains('/visits')) return 'field_visit_submit';
      if (a.startsWith('/crm')) return 'crm_visit';
    }
    final msg = message ?? '';
    if (msg.contains('battery_events')) return 'db_sync_battery';
    if (msg.contains('PermissionHandler')) return 'permission_request';
    if (msg.contains('DatabaseException') || msg.contains('database_closed')) return 'db_open';
    final s = (screen ?? '').split('?').first;
    if (s == '/home') return 'home_tap';
    if (s == '/permissions') return 'permission_request';
    if (s == '/login' || s == '/CodeScreen') return 'sign_in';
    final m = (module ?? '').toLowerCase();
    if (m.contains('break')) return 'break_start';
    return null;
  }
}
