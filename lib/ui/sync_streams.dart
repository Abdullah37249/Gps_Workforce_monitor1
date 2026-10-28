// v10.10 (spec V1): read-only per-stream sync figures for the "Sync details" screen.
// Nothing here writes: it only reads the local DB (via DBHelper().database), the prefs
// queues and the native outbox file.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import '../Services/wf_api.dart';
import '../Services/wf_field_ops.dart';
import '../Services/wf_outbox.dart';
import '../Services/wf_refused.dart';

class SyncStream {
  final String title;
  final int waiting;
  final int refused;
  final DateTime? oldest;
  final String? lastError; // raw
  const SyncStream({required this.title, this.waiting = 0, this.refused = 0, this.oldest, this.lastError});

  bool get allSent => waiting == 0 && refused == 0;
  String? get lastErrorPlain => lastError == null || lastError!.trim().isEmpty ? null : plainError(lastError!);
}

/// v10.10 (spec V1): turns a stored technical error into plain words (fixed app texts only —
/// owner 19 Oct, errors: the stored text itself is never shown; codes per WfErrors).
String plainError(String raw) {
  final s = raw.toLowerCase();
  if (s.contains('consent')) return 'The privacy notice has not been accepted yet.';
  if (s.contains('socket') || s.contains('network') || s.contains('host lookup') || s.contains('connection')) {
    return 'No internet when it was tried. It will be sent again by itself.';
  }
  if (s.contains('timeout') || s.contains('timed out')) return 'The server took too long to answer. It will be tried again.';
  if (s.contains('401') || s.contains('unauthor') || s.contains('token')) return 'You were signed out. Sign in again to send it.';
  // Work-Force (28 Oct): clock-in buffer policy — stored "refused", never sent again
  if (s.contains('clockin_not_open')) return 'Refused: the clock-in was earlier than your shift allows.';
  if (s.contains('clockin_closed')) return 'Refused: the clock-in was after the shift\'s clock-in had closed.';
  // Work-Force (28 Oct, §7): an offline clock-in in a time zone the company does not allow
  if (s.contains('timezone_not_allowed')) return 'Your phone\'s time zone was not allowed, so this clock-in was not counted.';
  if (s.contains('409')) return 'The server already has a different record for this.';
  if (s.contains('400') || s.contains('422') || s.contains('invalid')) return 'The server did not accept this record.';
  if (s.contains('500') || s.contains('502') || s.contains('503') || s.contains('server')) {
    // owner (19 Oct, errors): the server's ERR-… (kept with the record) is shown for support
    final ref = RegExp(r'ERR-[A-Z2-9]{6}').firstMatch(raw)?.group(0);
    return ref == null ? 'The server had a problem. It will be tried again.'
        : 'The server had a problem. It will be tried again. Reference ID: $ref';
  }
  if (s.contains('not found')) return 'The server did not have this record, so it is being sent again.';
  return 'It could not be sent last time. It will be tried again.';
}

class SyncStreams {
  SyncStreams._();

  /// Pure: a SQLite CURRENT_TIMESTAMP ("2026-10-20 04:52:11", UTC without a zone) as a UTC time.
  static DateTime? parseUtcNaive(Object? v) {
    final s = (v ?? '').toString().trim();
    if (s.isEmpty) return null;
    final hasZone = s.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(s);
    return DateTime.tryParse(hasZone ? s.replaceFirst(' ', 'T') : '${s.replaceFirst(' ', 'T')}Z');
  }

  static DateTime? _parse(Object? v) {
    if (v == null) return null;
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    return DateTime.tryParse(s) ?? DateTime.tryParse(s.replaceFirst(' ', 'T'));
  }

  static Future<SyncStream> _attendance() async {
    final db = await DBHelper().database;
    int waiting = 0, refused = 0;
    DateTime? oldest;
    String? err;
    for (final t in [
      [DBHelper.attendanceTable, 'attendance_in_date', 'attendance_in_time'],
      [DBHelper.attendanceOutTable, 'attendance_out_date', 'attendance_out_time'],
    ]) {
      try {
        final r = await db.rawQuery(
            'SELECT SUM(CASE WHEN COALESCE(posted,0)=0 THEN 1 ELSE 0 END) w, '
            'SUM(CASE WHEN posted IN (2,3) THEN 1 ELSE 0 END) r, '
            "MIN(CASE WHEN COALESCE(posted,0) IN (0,2,3) THEN ${t[1]} || ' ' || COALESCE(${t[2]},'') END) o "
            'FROM ${t[0]}');
        waiting += (r.first['w'] as int?) ?? 0;
        refused += (r.first['r'] as int?) ?? 0;
        final o = _parse(r.first['o']);
        if (o != null && (oldest == null || o.isBefore(oldest))) oldest = o;
        final e = await db.rawQuery(
            "SELECT last_sync_error FROM ${t[0]} WHERE COALESCE(posted,0) <> 1 AND last_sync_error IS NOT NULL "
            "AND last_sync_error <> '' ORDER BY rowid DESC LIMIT 1");
        if (e.isNotEmpty) err ??= e.first['last_sync_error']?.toString();
      } catch (_) {}
    }
    return SyncStream(title: 'Attendance (clock-in / clock-out)', waiting: waiting, refused: refused, oldest: oldest, lastError: err);
  }

  static Future<SyncStream> _points() async {
    int waiting = 0, refused = 0;
    DateTime? oldest;
    try {
      final db = await DBHelper().database;
      final r = await db.rawQuery(
          'SELECT SUM(CASE WHEN COALESCE(posted,0)=0 THEN 1 ELSE 0 END) w, '
          'SUM(CASE WHEN posted >= 2 THEN 1 ELSE 0 END) r, '
          'MIN(CASE WHEN COALESCE(posted,0) <> 1 THEN created_at END) o '
          'FROM ${DBHelper.locationTrackingTable}');
      waiting = (r.first['w'] as int?) ?? 0;
      refused = (r.first['r'] as int?) ?? 0;
      // prod test (20 Oct): created_at is SQLite CURRENT_TIMESTAMP — UTC without a zone ("4:52 AM" for 9:52)
      oldest = parseUtcNaive(r.first['o']);
    } catch (_) {}
    return SyncStream(title: 'Location points', waiting: waiting, refused: refused, oldest: oldest);
  }

  static Future<SyncStream> _events(SharedPreferences prefs) async {
    int waiting = 0;
    DateTime? oldest;
    for (final e in prefs.getStringList('wf_break_queue') ?? const <String>[]) {
      waiting++;
      try {
        final at = _parse((jsonDecode(e) as Map)['at']);
        if (at != null && (oldest == null || at.isBefore(oldest))) oldest = at;
      } catch (_) {}
    }
    // native services' events (one JSON per line)
    try {
      final dir = await WfApi.nativeQueueDir();
      if (await dir.exists()) {
        await for (final f in dir.list()) {
          if (f is! File || !f.path.endsWith('.jsonl')) continue;
          for (final line in await f.readAsLines()) {
            if (line.trim().isEmpty) continue;
            waiting++;
            try {
              final m = jsonDecode(line) as Map;
              final at = _parse(m['at'] ?? m['occurredAt'] ?? m['time']);
              if (at != null && (oldest == null || at.isBefore(oldest))) oldest = at;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return SyncStream(title: 'Events and breaks', waiting: waiting, oldest: oldest);
  }

  static SyncStream _photos(SharedPreferences prefs) {
    int waiting = 0;
    DateTime? oldest;
    for (final e in prefs.getStringList('wf_late_selfies') ?? const <String>[]) {
      waiting++;
      try {
        final at = _parse((jsonDecode(e) as Map)['at']);
        if (at != null && (oldest == null || at.isBefore(oldest))) oldest = at;
      } catch (_) {}
    }
    return SyncStream(title: 'Photos (selfies)', waiting: waiting, oldest: oldest);
  }

  // ── v10.10 (audit week 1): every other queue on the phone ─────────────────
  // Before, Sync details and the home card left out field operations, Help Desk, CRM, travel,
  // visit actions, the signed-out store, presence checks and the state-event queues, so
  // "Everything is up to date" could show while records still waited.

  /// Run 1 (S7): a queue kept as a string list OR as JSON text. The clock-in check queue
  /// (`clockin_validation_queue_v1`) is JSON text; reading it as a string list threw, and the
  /// throw hid every other queue from the Home card.
  static int _listLen(SharedPreferences prefs, String key) => queueLength(prefs.get(key));

  static int _jsonLen(SharedPreferences prefs, String key) => queueLength(prefs.get(key));

  /// Pure: how many entries a stored queue value holds (string list, JSON list text, else 0).
  static int queueLength(Object? v) {
    if (v is List) return v.length;
    if (v is String && v.trim().startsWith('[')) {
      try {
        final d = jsonDecode(v);
        return d is List ? d.length : 0;
      } catch (_) {
        return 0;
      }
    }
    return 0;
  }

  /// Field operations / Help Desk / CRM requests waiting in <documents>/field_ops_queue.
  static Future<Map<String, int>> _fieldQueue() async {
    final out = <String, int>{};
    try {
      final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'field_ops_queue'));
      if (!await d.exists()) return out;
      await for (final f in d.list()) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        var kind = '';
        try { kind = '${(jsonDecode(await f.readAsString()) as Map)['kind'] ?? ''}'; } catch (_) {}
        final k = streamOfKind(kind);
        out[k] = (out[k] ?? 0) + 1;
      }
    } catch (_) {}
    return out;
  }

  /// Pure: which stream a field-ops queue item belongs to.
  static String streamOfKind(String kind) => WfFieldOps.streamOf(kind);

  static Future<int> _unsentSelfies() async {
    try {
      final db = await DBHelper().database;
      final r = await db.rawQuery('SELECT COUNT(*) c FROM ${DBHelper.selfieLogTable} WHERE COALESCE(posted,0)=0');
      return (r.first['c'] as int?) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Every queue outside the attendance / location-point tables, by name (only the non-empty
  /// ones). Used by the home sync card and by [load]. Run 1 (S7): each one is sent by the sync
  /// scheduler's 'queues' task (WfOutbox.syncQueues), the signed-out store by its 'outbox' task.
  static Future<Map<String, int>> otherQueueCounts() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final m = <String, int>{};
    void put(String k, int v) { if (v > 0) m[k] = (m[k] ?? 0) + v; }
    (await _fieldQueue()).forEach(put);
    put('Travel', _listLen(prefs, 'wf_travel_queue'));
    put('Visits', _listLen(prefs, 'wf_visit_actions_queue'));
    put('Presence checks', _listLen(prefs, 'wf_presence_missed_queue') + await _unsentSelfies());
    put('Phone status', _jsonLen(prefs, 'dev_options_log_pending_queue') + _jsonLen(prefs, 'auto_time_log_pending_queue') +
        _jsonLen(prefs, 'timezone_log_pending_queue') + _jsonLen(prefs, 'exit_reason_pending_queue') +
        _listLen(prefs, 'clockin_validation_queue_v1') + _listLen(prefs, WfApi.kEventQueue));
    try { put('Signed-out phone', await WfOutbox.storedCount()); } catch (_) {}
    return m;
  }

  /// Pure: the headline for Sync details. "Everything is on the server" only when nothing waits
  /// in any queue and nothing was refused.
  static String headline(List<SyncStream> streams, int refusedCount) {
    final waiting = streams.fold<int>(0, (a, s) => a + s.waiting);
    final refused = streams.fold<int>(0, (a, s) => a + s.refused) + refusedCount;
    if (waiting == 0 && refused == 0) return 'Everything is on the server';
    if (waiting == 0) return 'Nothing is waiting. $refused record${refused == 1 ? ' was' : 's were'} not accepted by the server.';
    return '$waiting record${waiting == 1 ? '' : 's'} waiting to be sent';
  }

  /// Run 1 (S5): the queues always listed, also when empty — a tester could not see that Help
  /// Desk steps, field jobs or CRM items are covered once they had been sent.
  static const List<String> alwaysListed = ['Field operations', 'Help Desk', 'CRM', 'Travel', 'Visits', 'Presence checks', 'Phone status'];

  /// Pure: [other] (non-empty queues by name) with every [alwaysListed] queue, in that order,
  /// followed by any other queue that waits (Timekeeper, Signed-out phone …).
  static List<SyncStream> otherStreams(Map<String, int> other) => [
        for (final t in alwaysListed) SyncStream(title: t, waiting: other[t] ?? 0),
        for (final e in other.entries)
          if (!alwaysListed.contains(e.key)) SyncStream(title: e.key, waiting: e.value),
      ];

  static Future<List<SyncStream>> load() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final base = [await _attendance(), await _points(), await _events(prefs), _photos(prefs)];
    final other = await otherQueueCounts();
    return [...base, ...otherStreams(other)];
  }

  // ── Run 1 (S2): the "Not accepted" list in plain words ─────────────────────

  /// Pure: a plain name for what a refused entry was (event types were shown raw, e.g. APP_SESSION).
  static String plainWhat(String what) {
    const names = {
      'APP_SESSION': 'Time spent in the app',
      'AUTO_TIME': 'Automatic time setting',
      'DEV_OPTIONS': 'Developer options setting',
      'BATTERY_MODE': 'Battery setting',
      'TIMEZONE': 'Time zone setting',
      'GPS_FRAUD': 'GPS check',
      'TIME_DIFF': 'Phone clock check',
      'APP_UPDATE': 'App update answer',
      'APP_UPDATED': 'App update answer',
      'UI_STUCK': 'Report of a screen not responding',
      'CRASH': 'App error report',
      'DEVICE_INFO': 'Phone details',
      'POWER_OFF': 'Phone switched off',
      'PROCESS_EXIT': 'App closed by the phone',
      'CLOCKIN_CHECK': 'Clock-in check',
      'FAKE_GPS': 'Fake GPS warning',
      'SYNC_REPORT': 'Sync report',
      'NAVIGATION_SUMMARY': 'Route summary',
      'GEOFENCE': 'Work area entry / exit',
      'GEOFENCE_ENTER': 'Work area entry',
      'GEOFENCE_EXIT': 'Work area exit',
      'BREAK_START': 'Break start',
      'BREAK_END': 'Break end',
      'VISIT_START': 'Visit start',
      'VISIT_COMPLETE': 'Visit done',
    };
    final w = what.trim();
    if (names.containsKey(w)) return names[w]!;
    final batch = RegExp(r'^(\d+) (?:phone )?event\(s\)$').firstMatch(w);
    if (batch != null) {
      final n = int.parse(batch.group(1)!);
      return '$n phone status record${n == 1 ? '' : 's'}';
    }
    // any other SCREAMING_CASE name: "Some thing"
    if (RegExp(r'^[A-Z][A-Z0-9_]+$').hasMatch(w)) {
      final t = w.replaceAll('_', ' ').toLowerCase();
      return t[0].toUpperCase() + t.substring(1);
    }
    return w;
  }

  /// Pure: the reason line of a refused entry. The server's generic "Some fields are invalid"
  /// names no field, so it is said in words the employee can act on.
  static String plainReason(Map<String, dynamic> e) {
    final label = WfRefused.label(e);
    final msg = '${e['message'] ?? ''}'.trim().toLowerCase();
    if (msg == 'some fields are invalid' || msg.startsWith('validation')) {
      return 'Not accepted: the server found a mistake in this record';
    }
    return label;
  }

  /// Pure (run 1): entries left by the empty-event bug (fixed in ba932db, Work-Force #1): phone
  /// events the server refused with 400 "Some fields are invalid" before the fix reached the
  /// phones. The server confirmed all of them were that bug, so they are removed once; anything
  /// else is kept.
  static bool isEmptyEventBugEntry(Map<String, dynamic> e) {
    if ('${e['stream']}' != 'Phone events') return false;
    final status = e['status'] is int ? e['status'] as int : int.tryParse('${e['status']}') ?? 0;
    final msg = '${e['message'] ?? ''}'.toLowerCase();
    final when = DateTime.tryParse('${e['when'] ?? ''}');
    return status == 400 &&
        (msg.contains('invalid') || '${e['code']}'.toUpperCase().contains('VALIDATION')) &&
        when != null && when.isBefore(emptyEventBugFixedAt);
  }

  /// The server refused no phone event after this instant (Work-Force, run 1: all 46 refusals
  /// were before 05:54 UTC on 10 Oct 2026, build ba932db fixed the cause).
  static final DateTime emptyEventBugFixedAt = DateTime.utc(2026, 10, 10, 6);

  static const String kRefusedCleanup = 'wf_refused_cleanup_run1';

  /// Removes the empty-event-bug entries from the "Not accepted" list, once per install.
  static Future<void> cleanupRefusedOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(kRefusedCleanup) ?? false) return;
      final l = prefs.getStringList(WfRefused.kList) ?? const <String>[];
      final kept = <String>[];
      for (final s in l) {
        try {
          if (isEmptyEventBugEntry(Map<String, dynamic>.from(jsonDecode(s) as Map))) continue;
        } catch (_) {}
        kept.add(s);
      }
      if (kept.length != l.length) await prefs.setStringList(WfRefused.kList, kept);
      await prefs.setBool(kRefusedCleanup, true);
    } catch (_) {}
  }

  /// How many records the server did not accept (the "Not accepted" list).
  static Future<int> refusedCount() async {
    await cleanupRefusedOnce();
    try {
      return (await WfRefused.all()).length;
    } catch (_) {
      return 0;
    }
  }
}
