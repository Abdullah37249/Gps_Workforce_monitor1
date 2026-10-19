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
import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'wf_api.dart';
import 'wf_outbox.dart';
import 'wf_point_rules.dart';
import 'wf_refused.dart';

class WfConsent {
  WfConsent._();

  static const String kRequired = 'wf_consent_required';
  static const String kSince = 'wf_consent_required_since';
  static const String kAcceptedAt = 'wf_consent_at';
  static const String kPurge = 'wf_consent_purge';

  /// The consent dialog's own "accepted" flag (location_consent_dialog.dart, prefLocationConsentGiven).
  static const String kGiven = 'location_consent_given';

  /// True when recording is allowed (no consent is outstanding).
  /// Owner (19 Oct, MASVS privacy): fail-closed — an UNKNOWN state (flag never written: before
  /// sign-in, after a sign-out, an install from before D-86) is NOT allowed, unless this phone
  /// kept an earlier acceptance. Sign-in always writes the flag, so sign-in is not blocked;
  /// recording just waits until the state is known ([resolveUnknown]).
  static bool allowed(SharedPreferences prefs) => allowedFrom(
        required: prefs.getBool(kRequired),
        reconsent: prefs.getBool(kReconsent) ?? false,
        acceptedAt: prefs.getString(kAcceptedAt),
        given: prefs.getBool(kGiven),
      );

  /// Pure: [allowed] from the stored values (tested).
  static bool allowedFrom({bool? required, bool reconsent = false, String? acceptedAt, bool? given}) {
    if (required == null) return (acceptedAt ?? '').isNotEmpty || given == true;
    return !required || reconsent;
  }

  /// Sending is held only while consent is EXPLICITLY outstanding (the old rule): an unknown state
  /// stops recording ([allowed]) but never holds records already made — they were made under consent.
  static bool sendHeld(SharedPreferences prefs) =>
      (prefs.getBool(kRequired) ?? false) && !(prefs.getBool(kReconsent) ?? false);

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
      return false;   // owner (19 Oct, MASVS privacy): fail-closed
    }
  }

  /// Owner (19 Oct, MASVS privacy): crash reports go to Crashlytics only after consent. Safe when
  /// Firebase is not (yet) initialised — then nothing happens; called again at the next change.
  static Future<void> applyCrashReporting([SharedPreferences? p]) async {
    try {
      if (Firebase.apps.isEmpty) return;
      final prefs = p ?? await SharedPreferences.getInstance();
      await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(allowed(prefs));
    } catch (e) {
      debugPrint('⚠️ [WfConsent] crash reporting: $e');
    }
  }

  /// Owner (19 Oct, MASVS privacy): a phone signed in without a stored consent state (an install
  /// from before D-86) asks the server once (GET /consent is never held) and stores the answer, so
  /// recording resumes for an employee who accepted. Offline / no answer: stays unknown (no
  /// recording), retried at the next start. Never throws.
  static Future<void> resolveUnknown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(kRequired)) return;
      final signedIn = ['wf_employee_code', 'wf_employee_id', 'emp_id', 'userId']
          .any((k) => '${prefs.get(k) ?? ''}'.isNotEmpty);
      if (!signedIn) return;
      final notice = await WfApi.consentNotice().timeout(const Duration(seconds: 15), onTimeout: () => null);
      final accepted = notice?['accepted'];
      if (accepted == true) {
        await prefs.setBool(kRequired, false);
      } else if (accepted == false) {
        await markRequired(prefs);   // the notice is shown at the next Home check
      }
    } catch (_) {}
  }

  /// One call at start-up (main.dart, once Firebase is ready): known consent state + Crashlytics.
  static Future<void> boot() async {
    await resolveUnknown();
    await applyCrashReporting();
  }

  /// Owner (19 Oct, MASVS privacy): Settings › Withdraw consent — everything up to the sign-out.
  /// 1. sends what is waiting while consent still covers it; 2. tells the server (best-effort:
  /// offline it is skipped, the sign-out still happens); 3. recording stops here (declined).
  /// The caller then signs out (WfWipe), which keeps any record still unsent and sends it later.
  static Future<void> withdraw() async {
    try {
      await WfOutbox.syncAll().timeout(const Duration(seconds: 20));
    } catch (_) {}
    try {
      final notice = await WfApi.consentNotice().timeout(const Duration(seconds: 10), onTimeout: () => null);
      final version = '${notice?['version'] ?? ''}';
      if (version.isNotEmpty) {
        await WfApi.answerConsent(version, false).timeout(const Duration(seconds: 10), onTimeout: () => false);
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kGiven, false);
      await markRequired(prefs, true);
      await applyCrashReporting(prefs);
    } catch (_) {}
  }

  /// Consent is (again) missing: stop recording from now on.
  static Future<void> markRequired([SharedPreferences? p, bool declined = false]) async {
    final prefs = p ?? await SharedPreferences.getInstance();
    final earlier = !declined && (prefs.getString(kAcceptedAt) ?? '').isNotEmpty && !(prefs.getBool(kRequired) ?? false);
    await prefs.setBool(kRequired, true);
    if (declined) await prefs.remove(kReconsent);   // declining stops recording
    if (earlier || (!declined && (prefs.getBool(kReconsent) ?? false))) {
      await prefs.setBool(kReconsent, true);   // F7: keep recording and keep the queues; no purge window
      unawaited(applyCrashReporting(prefs));
      return;
    }
    if ((prefs.getString(kSince) ?? '').isEmpty) {
      await prefs.setString(kSince, DateTime.now().toUtc().toIso8601String());
    }
    unawaited(applyCrashReporting(prefs));   // owner (19 Oct, MASVS privacy)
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
    unawaited(applyCrashReporting(prefs));   // owner (19 Oct, MASVS privacy)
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
