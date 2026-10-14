// ═══════════════════════════════════════════════════════════════════════════
// wf_consent.dart — v10.10 (D-86, privacy): nothing is RECORDED before the employee accepted
// the consent notice.
//
//   • `wf_consent_required` (bool, set by sign-in, by a 409 CONSENT_REQUIRED and by refusing) is
//     the switch: while it is true no location point and no device event is recorded — the Dart
//     tracker and event queue check [allowed], the native outbox reads
//     `flutter.wf_consent_required` itself (WfNative.enqueueEvent).
//   • `wf_consent_required_since` is when recording stopped. On acceptance, anything recorded in
//     [since, acceptedAt) (a race with a background job) is dropped and listed in WfRefused as
//     "made before consent"; the window is also kept in `wf_consent_purge` so the native queue,
//     sent later, skips events from it.
//   • Records made under an EARLIER consent (before a new notice version) are kept and sent: the
//     server only checks consent at send time, and those queues hold them on 409. Run 2 (F7): a
//     new version for an employee who accepted before does not stop recording and opens no
//     purge window (`wf_consent_reconsent`); only a first consent does.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'wf_api.dart';
import 'wf_point_rules.dart';
import 'wf_refused.dart';

class WfConsent {
  WfConsent._();

  static const String kRequired = 'wf_consent_required';
  static const String kSince = 'wf_consent_required_since';
  static const String kAcceptedAt = 'wf_consent_at';
  static const String kPurge = 'wf_consent_purge';

  /// True when recording is allowed (no consent is outstanding). An unknown state counts as
  /// allowed so an install from before this rule keeps tracking; sign-in sets the flag.
  static bool allowed(SharedPreferences prefs) =>
      !(prefs.getBool(kRequired) ?? false) || (prefs.getBool(kReconsent) ?? false);

  /// Run 2 (F7): a NEW notice version for an employee who already accepted an earlier one. The
  /// earlier consent still covers recording; the server accepts those records once the new
  /// version is in (it never compares record time with consent time), so nothing is dropped.
  static const String kReconsent = 'wf_consent_reconsent';

  /// [allowed], reading the stored flag (for producers without prefs at hand).
  static Future<bool> recordingAllowed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return allowed(prefs);
    } catch (_) {
      return true;
    }
  }

  /// Consent is (again) missing: stop recording from now on.
  static Future<void> markRequired([SharedPreferences? p, bool declined = false]) async {
    final prefs = p ?? await SharedPreferences.getInstance();
    final earlier = !declined && (prefs.getString(kAcceptedAt) ?? '').isNotEmpty && !(prefs.getBool(kRequired) ?? false);
    await prefs.setBool(kRequired, true);
    if (declined) await prefs.remove(kReconsent);   // declining stops recording
    if (earlier || (!declined && (prefs.getBool(kReconsent) ?? false))) {
      await prefs.setBool(kReconsent, true);   // F7: keep recording and keep the queues; no purge window
      return;
    }
    if ((prefs.getString(kSince) ?? '').isEmpty) {
      await prefs.setString(kSince, DateTime.now().toUtc().toIso8601String());
    }
  }

  /// The server recorded the employee's acceptance: recording may start; anything recorded while
  /// consent was outstanding is dropped.
  static Future<void> markAccepted([SharedPreferences? p]) async {
    final prefs = p ?? await SharedPreferences.getInstance();
    final now = DateTime.now().toUtc();
    final since = DateTime.tryParse(prefs.getString(kSince) ?? '');
    await prefs.setBool(kRequired, false);
    await prefs.remove(kReconsent);
    await prefs.setString(kAcceptedAt, now.toIso8601String());
    await prefs.remove(kSince);
    if (since != null && since.isBefore(now)) {
      final windows = addWindow(prefs.getStringList(kPurge) ?? const [], since, now);
      await prefs.setStringList(kPurge, windows);
      await purge(since.toUtc(), now);
    }
  }

  /// Windows (pairs of UTC instants) whose records must never be sent.
  static List<({DateTime from, DateTime to})> windows(SharedPreferences prefs) {
    final out = <({DateTime from, DateTime to})>[];
    for (final s in prefs.getStringList(kPurge) ?? const <String>[]) {
      try {
        final m = jsonDecode(s) as Map;
        final f = DateTime.parse('${m['from']}'), t = DateTime.parse('${m['to']}');
        out.add((from: f.toUtc(), to: t.toUtc()));
      } catch (_) {}
    }
    return out;
  }

  /// Pure: [list] with one more window, the oldest dropped above [max].
  static List<String> addWindow(List<String> list, DateTime from, DateTime to, {int max = 20}) {
    final l = List<String>.of(list)
      ..add(jsonEncode({'from': from.toUtc().toIso8601String(), 'to': to.toUtc().toIso8601String()}));
    return l.length > max ? l.sublist(l.length - max) : l;
  }

  /// Pure: true when [at] falls inside one of [ws] (from inclusive, to exclusive).
  static bool inWindows(DateTime at, List<({DateTime from, DateTime to})> ws) {
    final u = at.toUtc();
    return ws.any((w) => !u.isBefore(w.from) && u.isBefore(w.to));
  }

  /// Device-state queues (JSON lists in prefs) — developer options, auto time, time zone, app stops.
  static const List<String> stateQueues = [
    'dev_options_log_pending_queue',
    'auto_time_log_pending_queue',
    'timezone_log_pending_queue',
    'exit_reason_pending_queue',
  ];

  /// Pure: [items] without those whose `at_utc` falls in [ws] (items without a time are kept).
  static List<dynamic> dropInWindows(List<dynamic> items, List<({DateTime from, DateTime to})> ws) => [
        for (final e in items)
          if (!(e is Map && DateTime.tryParse('${e['at_utc'] ?? ''}') != null &&
              inWindows(DateTime.parse('${e['at_utc']}'), ws)))
            e,
      ];

  /// Drops waiting location points and kept events recorded in [from, to).
  static Future<void> purge(DateTime from, DateTime to) async {
    final ws = [(from: from.toUtc(), to: to.toUtc())];
    var points = 0, events = 0;
    try {
      final db = DBHelper();
      final rows = await db.getUnsentPoints(limit: 100000);
      final ids = <int>[
        for (final r in rows)
          if (inWindows(WfPointRules.pointTime(r), ws)) r['id'] as int,
      ];
      if (ids.isNotEmpty) points = await db.deletePoints(ids);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final l = prefs.getStringList(WfApi.kEventQueue) ?? const <String>[];
      final keep = <String>[];
      for (final s in l) {
        try {
          final m = jsonDecode(s) as Map;
          final at = DateTime.tryParse('${(m['body'] as Map?)?['at_utc'] ?? ''}');
          if (at != null && inWindows(at, ws)) { events++; continue; }
        } catch (_) {}
        keep.add(s);
      }
      if (events > 0) await prefs.setStringList(WfApi.kEventQueue, keep);
    } catch (_) {}
    // device-state queues kept as JSON lists in prefs (each item carries at_utc)
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in stateQueues) {
        final raw = prefs.getString(k);
        if (raw == null || raw.isEmpty) continue;
        final list = jsonDecode(raw);
        if (list is! List) continue;
        final keep = dropInWindows(list, ws);
        if (keep.length != list.length) {
          events += list.length - keep.length;
          await prefs.setString(k, jsonEncode(keep));
        }
      }
    } catch (_) {}
    // battery and fake-GPS records waiting in SQLite
    try {
      final db = await DBHelper().database;
      final f = from.toUtc().toIso8601String(), t = to.toUtc().toIso8601String();
      events += await db.delete(DBHelper.batteryEventsTable, where: 'synced = 0 AND at_utc >= ? AND at_utc < ?', whereArgs: [f, t]);
      final fakes = await db.query(DBHelper.fakeGpsTable, columns: ['id', 'detected_at'], where: 'posted = 0');
      final ids = [
        for (final r in fakes)
          if (DateTime.tryParse('${r['detected_at']}') != null && inWindows(DateTime.parse('${r['detected_at']}'), ws)) r['id'] as int,
      ];
      if (ids.isNotEmpty) {
        events += await db.delete(DBHelper.fakeGpsTable, where: 'id IN (${ids.map((_) => '?').join(',')})', whereArgs: ids);
      }
    } catch (_) {}
    if (points > 0) {
      await WfRefused.add(stream: 'Location', what: '$points point(s)', message: 'made before consent');
    }
    if (events > 0) {
      await WfRefused.add(stream: 'Phone events', what: '$events event(s)', message: 'made before consent');
    }
  }
}
