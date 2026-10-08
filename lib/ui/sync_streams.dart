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
import '../Services/wf_outbox.dart';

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

/// v10.10 (spec V1): turns a stored technical error into plain words.
String plainError(String raw) {
  final s = raw.toLowerCase();
  if (s.contains('consent')) return 'The privacy notice has not been accepted yet.';
  if (s.contains('socket') || s.contains('network') || s.contains('host lookup') || s.contains('connection')) {
    return 'No internet when it was tried. It will be sent again by itself.';
  }
  if (s.contains('timeout') || s.contains('timed out')) return 'The server took too long to answer. It will be tried again.';
  if (s.contains('401') || s.contains('unauthor') || s.contains('token')) return 'You were signed out. Sign in again to send it.';
  if (s.contains('409')) return 'The server already has a different record for this.';
  if (s.contains('400') || s.contains('422') || s.contains('invalid')) return 'The server did not accept this record.';
  if (s.contains('500') || s.contains('502') || s.contains('503') || s.contains('server')) {
    return 'The server had a problem. It will be tried again.';
  }
  if (s.contains('not found')) return 'The server did not have this record, so it is being sent again.';
  return 'It could not be sent last time. It will be tried again.';
}

class SyncStreams {
  SyncStreams._();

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
      oldest = _parse(r.first['o']);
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

  static int _listLen(SharedPreferences prefs, String key) => (prefs.getStringList(key) ?? const <String>[]).length;

  static int _jsonLen(SharedPreferences prefs, String key) {
    try {
      final v = jsonDecode(prefs.getString(key) ?? '[]');
      return v is List ? v.length : 0;
    } catch (_) {
      return 0;
    }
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
  static String streamOfKind(String kind) =>
      kind.startsWith('hd') ? 'Help Desk' : kind.startsWith('crm') ? 'CRM' : 'Field operations';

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
  /// ones). Used by the home sync card and by [load].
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

  static Future<List<SyncStream>> load() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final base = [await _attendance(), await _points(), await _events(prefs), _photos(prefs)];
    final other = await otherQueueCounts();
    return [
      ...base,
      for (final e in other.entries) SyncStream(title: e.key, waiting: e.value),
    ];
  }
}
