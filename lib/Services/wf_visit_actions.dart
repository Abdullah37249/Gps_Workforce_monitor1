// ═════════════════════════════════════════════════════════════════════════════
// WfVisitActions — Scheduler visit Start / Complete / result, never lost (v10.5, audit 13/14)
//
// Before, the Scheduler screen kept failed actions in its own preference list and sent them
// only while that screen was open: not by the outbox, not at a sign-out, with the time and
// position of the SEND (not of the tap), new photo uploads on every retry, and the visit's
// status only in memory (back to "Pending" after a refresh).
//
//   record()     one action, stored first (time + position of the tap, photos as files),
//                then sent at once when possible
//   syncQueue()  oldest first: VISIT_START / VISIT_COMPLETE events (POST /events, stable seeds —
//                captured into the kept store at a sign-out), the result
//                (POST /visits/:id/result, stable clientRef; each photo uploaded once with its
//                own stable ref, the file id remembered). Network / 401 / 423 / 429 / 5xx = later;
//                a refusal for good drops only that action.
//   status()     the visit's status on this phone, per visit id and day (kept across refreshes)
// The queue (`wf_visit_actions_queue`) counts as "not sent yet". Results are not a send-only
// route (§19.8): one still queued at a sign-out stays in the warning count.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'wf_queue_lock.dart';
import 'wf_api.dart';
import 'wf_evidence.dart';
import 'wf_refused.dart';
import 'wf_outbox.dart';
import 'wf_vault.dart';
import 'wf_today.dart';

class WfVisitActions {
  WfVisitActions._();

  static const String kQueue = 'wf_visit_actions_queue';
  static const String _kOld = 'pending_schedule_actions';   // the screen's list before 10.5
  static const String _kStatus = 'wf_visit_status';         // {visitId: {status, day}}

  static bool _syncing = false;

  /// v10.11 (run 1 SC8): the server's code when the last result was refused for good
  /// (409 VISIT_NOT_YET / VISIT_DAY_PASSED / VISIT_CANCELLED …), '' otherwise — for the screen's
  /// message. Those 409s are not hold codes (WfApi.isHold), so the action leaves the queue.
  static String lastRefusedCode = '';

  /// [type] 'start' | 'complete'. [result] for complete: {outcome, reason, notes, photos: [base64 …]}.
  /// Returns true when everything of this action reached the server now.
  static Future<bool> record({
    required String type,
    required String visitId,
    required String name,
    Map<String, dynamic>? result,
    double? lat,
    double? lng,
  }) async {
    // Phase 1 (17 Oct audit): the refs come from the visit, the action and the company day, not a
    // new UUID per call — a double tap or a repeat of the same action reuses them, so the server
    // sees one VISIT_START / one result. The queue format is unchanged (still 'id' / 'resultRef').
    // A completion with another outcome (not done → rescheduled) is a different action.
    final day = await _companyDay();
    final outcome = (result?['outcome'] ?? 'done').toString();
    final id = actionId(visitId, type == 'complete' ? 'complete|$outcome' : type, day);
    lastRefusedCode = '';
    // Phase 1 (17 Oct audit): the same action is already waiting → no second copy (and its photo
    // files are not overwritten); just try to send it again.
    final queued = (await SharedPreferences.getInstance()).getStringList(kQueue) ?? const <String>[];
    if (queued.any((e) => e.contains('"id":"$id"'))) {
      await syncQueue();
      final prefs = await SharedPreferences.getInstance();
      return !(prefs.getStringList(kQueue) ?? const <String>[]).any((e) => e.contains('"id":"$id"'));
    }
    final photos = <String>[];
    var i = 0;
    for (final b64 in (result?['photos'] as List? ?? const [])) {
      try {
        final f = File(p.join((await _dir()).path, '$id-${i++}.jpg'));
        await WfVault.writeFile(f, base64Decode(b64.toString()));   // v10.6 (audit 3): encrypted while waiting
        photos.add(f.path);
      } catch (e) {
        debugPrint('⚠️ [VISIT] photo not kept: $e');
      }
    }
    await _enqueue({
      'id': id, 'type': type, 'visitId': visitId, 'name': name,
      'evidence': await WfEvidence.capture(),   // v10.10 (week 2): trusted time at the tap
      'at': DateTime.now().toUtc().toIso8601String(),
      'lat': lat, 'lng': lng,
      if (type == 'complete') ...{
        'outcome': outcome,
        'reason': result?['reason'], 'notes': result?['notes'],
        'resultRef': resultRef(visitId, outcome, day), 'photos': photos, 'photoIds': <String, String>{},
      },
    });
    await syncQueue();
    final prefs = await SharedPreferences.getInstance();
    return !(prefs.getStringList(kQueue) ?? const <String>[]).any((e) => e.contains('"id":"$id"'));
  }

  /// Phase 1 (17 Oct audit): the local id of one action — the same visit, action and company day
  /// always give the same id (and so the same event seed and photo seeds).
  static String actionId(String visitId, String type, String day) =>
      const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:visit_action|$visitId|$type|$day');

  /// Phase 1 (17 Oct audit): the result's clientRef — stable per visit, outcome and company day,
  /// scoped to the employee like every other ref (unscoped only while the id is not loaded yet).
  static String resultRef(String visitId, String outcome, String day) {
    final seed = 'visit_result|$visitId|$outcome|$day';
    try {
      return WfApi.ref(seed);
    } on WfNoIdentity {
      return const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:$seed');
    }
  }

  static Future<String> _companyDay() async {
    try {
      return WfToday.dayKey(await WfToday.companyToday());
    } catch (_) {
      return _today();
    }
  }

  static Future<void> syncQueue() async {
    if (_syncing) return;
    _syncing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await _moveOld(prefs);
      while (true) {
        final l = await WfQueueLock.read(kQueue);
        if (l.isEmpty) break;
        final Map<String, dynamic> a;
        try {
          a = Map<String, dynamic>.from(jsonDecode(l.first) as Map);
        } catch (_) {
          // sync audit (20 Oct, risk 4): a damaged item no longer blocks every visit after it
          await WfRefused.add(stream: 'Visits', what: 'A visit record', message: 'Damaged on the phone');
          await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, l.first));
          continue;
        }
        var cur = l.first;   // this action as it is kept in the queue now
        final bool? r;
        try {
          r = await _send(a, (changed) async {
            final to = jsonEncode(changed);
            await WfQueueLock.edit(kQueue, (now) {
              final i = now.indexOf(cur);
              if (i >= 0) now[i] = cur = to;
              return now;
            });
          });
        } catch (e) {
          if (isNetworkFault(e)) rethrow;
          // Audit 23 Oct (F10-05): an unreadable photo (vault/file error) no longer blocks the
          // queue forever — the visit is set aside (kept with its photos, listed), the rest goes on
          debugPrint('⚠️ [VISIT] ${a['type']} ${a['visitId']} set aside: $e');
          await WfRefused.add(stream: 'Visits', what: 'A visit record', message: 'Could not be read on the phone — kept');
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringList(kAside, [...(prefs.getStringList(kAside) ?? const <String>[]), cur]);
          await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, cur));
          continue;
        }
        if (r == null) break;   // later
        // done or refused for good: the action leaves the queue (and its photo files)
        for (final f in (a['photos'] as List? ?? const [])) {
          try { await File('$f').delete(); } catch (_) {}
        }
        // audit (20 Oct): only the item just sent leaves (two runs at once removed an unsent one)
        await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, cur));
        if (!r) debugPrint('⚠️ [VISIT] ${a['type']} ${a['visitId']} refused for good');
      }
    } on SocketException {
      // offline: stays queued
    } on TimeoutException {
      // Audit 23 Oct (F10-05): slow network: stays queued
    } catch (e) {
      debugPrint('⚠️ [VISIT] queue: $e');
    } finally {
      _syncing = false;
    }
  }

  /// Audit 23 Oct (F10-05): visits that could not be read on the phone — kept, out of the queue.
  static const String kAside = 'wf_visit_queue_aside';

  /// Audit 23 Oct (F10-05/F9-02): network trouble stops a queue run; anything else is the item's own fault.
  static bool isNetworkFault(Object e) =>
      e is SocketException || e is TimeoutException || e is HttpException || e is HandshakeException;

  // v10.10 (audit week 1): a module switched off / consent not yet accepted is "later" too
  static bool _later(int status, [String code = '']) => WfApi.isHold(status, code);

  /// true = sent, false = refused for good, null = try later.
  static Future<bool?> _send(Map<String, dynamic> a, Future<void> Function(Map<String, dynamic>) save) async {
    final at = DateTime.tryParse('${a['at']}') ?? DateTime.now();
    final visitId = '${a['visitId']}';
    final lat = (a['lat'] as num?)?.toDouble(), lng = (a['lng'] as num?)?.toDouble();
    if (a['type'] == 'start' || (a['type'] == 'complete' && a['outcome'] == 'done' && a['eventSent'] != true)) {
      final type = a['type'] == 'start' ? 'VISIT_START' : 'VISIT_COMPLETE';
      final r = await WfApi.sendEvents([{
        'type': type, 'at': at, 'lat': lat, 'lng': lng,
        'seed': 'visit|${a['id']}|${a['type']}', 'data': {'visitId': visitId, if (a['evidence'] != null) 'evidence': a['evidence']},
      }]);
      if (_later(r.statusCode, WfApi.codeOf(r.body))) return null;
      if (r.statusCode >= 400) {
        await WfRefused.add(stream: 'Visits', what: type == 'VISIT_START' ? 'Visit start' : 'Visit done',
            status: r.statusCode, code: WfApi.codeOf(r.body), message: WfApi.messageOf(r.body), at: at);
        lastRefusedCode = WfApi.codeOf(r.body);
        return false;
      }
      if (a['type'] == 'start') return true;
      a['eventSent'] = true;
      await save(a);
    }
    if (a['type'] != 'complete') return true;
    // results are not a send-only route: kept in the queue while the sign-out captures
    if (WfOutbox.capturing) return null;

    final ids = Map<String, String>.from(a['photoIds'] as Map? ?? const {});
    final photos = List<String>.from(a['photos'] as List? ?? const []);
    for (var i = 0; i < photos.length; i++) {
      if (ids.containsKey('$i')) continue;
      final f = File(photos[i]);
      if (!await f.exists()) continue;
      try {
        final fid = await WfApi.uploadFile(await WfVault.readFile(f),
            kind: 'visit_photo', seed: 'visit|${a['id']}|photo|$i', at: at, lat: lat, lng: lng);
        if (fid != null) ids['$i'] = fid;
      } on WfApiError catch (e) {
        if (_later(e.status, e.code)) return null;
        await WfRefused.add(stream: 'Visits', what: 'Visit photo', status: e.status, code: e.code, message: e.message, at: at);
        ids['$i'] = '';   // refused for good: the result goes without this photo
      }
      a['photoIds'] = ids;
      await save(a);
    }
    try {
      await WfSelf.visitResult(
        visitId: visitId, clientRef: '${a['resultRef']}', outcome: '${a['outcome']}',
        reason: a['reason']?.toString(), notes: a['notes']?.toString(),
        photoFileIds: ids.values.where((v) => v.isNotEmpty).toList(),
        lat: lat, lng: lng, at: at,
      );
      return true;
    } on WfApiError catch (e) {
      if (_later(e.status, e.code)) return null;
      await WfRefused.add(stream: 'Visits', what: 'Visit result', status: e.status, code: e.code, message: e.message, at: at);
      lastRefusedCode = e.code;
      return false;
    }
  }

  // ── status per visit (kept across refreshes and restarts) ───────────────────

  static Future<void> setStatus(String visitId, String status) async {
    if (visitId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final m = _statusMap(prefs);
    m[visitId] = {'status': status, 'day': _today()};
    await prefs.setString(_kStatus, jsonEncode(m));
  }

  /// Today's statuses on this phone (older days are forgotten).
  static Future<Map<String, String>> statuses() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, String>{};
    final m = _statusMap(prefs);
    m.removeWhere((_, v) => v is! Map || v['day'] != _today());
    m.forEach((k, v) => out[k] = '${(v as Map)['status']}');
    await prefs.setString(_kStatus, jsonEncode(m));
    return out;
  }

  static Map<String, dynamic> _statusMap(SharedPreferences prefs) {
    try {
      return Map<String, dynamic>.from(jsonDecode(prefs.getString(_kStatus) ?? '{}') as Map);
    } catch (_) {
      return {};
    }
  }

  // UI (15 Oct): company day (server clock + shift), not the phone date.
  static String _today() => DateFormat('yyyy-MM-dd').format(WfToday.lastCompanyToday ?? DateTime.now());

  // ── storage ─────────────────────────────────────────────────────────────

  static Future<Directory> _dir() async {
    final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'visit_queue'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<void> _enqueue(Map<String, dynamic> a) async {
    await WfQueueLock.append(kQueue, jsonEncode(a));   // sync audit (20 Oct, risk 1): shared lock
  }

  /// The screen's old list (before 10.5) joins the queue once.
  static Future<void> _moveOld(SharedPreferences prefs) async {
    final raw = prefs.getString(_kOld);
    if (raw == null) return;
    try {
      for (final o in (jsonDecode(raw) as List).whereType<Map>()) {
        final complete = o['action_type'] == 'complete';
        final photos = <String>[];
        var i = 0;
        for (final b64 in (o['photos'] as List? ?? const [])) {
          try {
            final f = File(p.join((await _dir()).path, 'old-${DateTime.now().microsecondsSinceEpoch}-${i++}.jpg'));
            await WfVault.writeFile(f, base64Decode(b64.toString()));   // v10.6 (audit 3): encrypted while waiting
            photos.add(f.path);
          } catch (_) {}
        }
        await _enqueue({
          'id': WfApi.newRef(), 'type': complete ? 'complete' : 'start',
          'visitId': '${o['schedule_no'] ?? ''}', 'name': '${o['location_name'] ?? ''}',
          'at': (DateTime.tryParse('${o[complete ? 'complete_action_time' : 'start_action_time'] ?? ''}') ?? DateTime.now()).toUtc().toIso8601String(),
          if (complete) ...{
            'outcome': '${o['outcome'] ?? 'done'}', 'reason': o['reason'], 'notes': o['notes'],
            'resultRef': '${o['result_ref'] ?? WfApi.newRef()}', 'photos': photos, 'photoIds': <String, String>{},
          },
        });
      }
    } catch (_) {}
    await prefs.remove(_kOld);
  }

  /// Sign-out wipe: the kept photos go with the rest of the employee's files.
  static Future<void> deleteFiles() async {
    try {
      final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'visit_queue'));
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }
}
