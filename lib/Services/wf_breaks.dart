// ═════════════════════════════════════════════════════════════════════════════
// WfBreaks — breaks are EVENTS, never a clock-out (v10.5, MOBILE_API.md §7.3, audit item 1 / 13)
//
//   start(type, name)  → BREAK_START, the 'isOnBreak' flag on (heartbeat onBreak: true,
//                        the tracker and the live feed pause), attendance stays open
//   end(selfie?)       → BREAK_END (+ selfie through /files, kind selfie_break), flag off
//   expireIfDue()      → a break whose planned end has passed (app killed, phone off) is ended
//                        at its planned end
// Every event has a stable clientRef (a stored uuid per break) and goes through a queue
// (pref `wf_break_queue`, counted as "not sent yet"): sent at once when online, by the heartbeat,
// the outbox (also captured in the send-only pass after a sign-out) and at app start. Re-sends are
// safe: the same clientRef is never stored twice by the server.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'wf_location_settings.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_queue_lock.dart';
import 'wf_outbox.dart' show WfNet;
import 'package:connectivity_plus/connectivity_plus.dart' show ConnectivityResult;
import 'wf_api.dart';
import 'wf_status.dart';
import 'wf_device_events.dart';
import 'wf_evidence.dart';
import 'wf_refused.dart';
import 'wf_short_break_reminders.dart';
import 'wf_vault.dart';

/// Work-Force Dev (30 Oct): seconds from the fix's own time to the break event (item-level
/// locationAgeS, read from server 1.24.5); nothing when there is no fix.
/// Build 97 (Work-Force Dev contract note, 23 Nov): a fresh fix (taken at or after the event)
/// sends 0 — since server 1.37.0 a 0 is stored as 0, while a missing value means "unknown".
Map<String, dynamic> fixAgeOf(Position? pos, DateTime at) {
  if (pos == null) return const {};
  final s = at.difference(pos.timestamp).inSeconds;
  return {'locationAgeS': s > 0 ? s : 0};
}

class WfBreaks {
  WfBreaks._();

  static const String kOnBreak = 'isOnBreak';           // read by the heartbeat, tracker and live feed
  static const String _kCurrent = 'wf_break_current';    // {seed, type, name, startedAt, plannedEnd}
  static const String kQueue = 'wf_break_queue';         // [{type, at, lat, lng, seed, data, selfie?}]

  static Future<Map<String, dynamic>?> current() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(_kCurrent);
    return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  static Future<bool> onBreak() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getBool(kOnBreak) ?? false;
  }

  /// A quick position (never 0,0; null when there is none — the event is sent without one).
  static Future<Position?> _fix() async {
    try {
      return await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(timeLimit: const Duration(seconds: 8)));
    } catch (_) {
      try {
        final p = await Geolocator.getLastKnownPosition();
        if (p != null && DateTime.now().difference(p.timestamp).inMinutes <= 5) return p;
      } catch (_) {}
      return null;
    }
  }

  /// [type] lunch | short; [plannedEnd] when the break should end (lunch: the scheduled end).
  /// [breakId] server 1.14.2: the chosen /config shifts[].breaks[] id (per-break daily limits).
  /// v10.10 (audit P17): returns false when a break is already running. Reads the shared prefs
  /// fresh and runs one start at a time, so two quick taps (or both break screens) cannot start
  /// two breaks — and callers show "on break" only when this returned true.
  /// Pure (build 97, owner 23 Nov): a break is stamped at the employee's tap (Start / End), as the
  /// clock-in is at the confirm — the location check (9 s) and the end selfie (36 s on the A16) came
  /// after it, and with deductExcess a slow selfie cost paid break time. A tap in the future or more
  /// than 10 minutes back (a stuck screen) is not used: now.
  static DateTime stampFor(DateTime? tappedAt, DateTime now) {
    if (tappedAt == null || tappedAt.isAfter(now)) return now;
    if (now.difference(tappedAt) > const Duration(minutes: 10)) return now;
    return tappedAt;
  }

  static Future<bool> start({required String type, required String name, DateTime? plannedEnd, Position? at, String? breakId,
      DateTime? tappedAt}) {
    final run = _startLock.then((_) => _start(type: type, name: name, plannedEnd: plannedEnd, at: at, breakId: breakId, tappedAt: tappedAt));
    _startLock = run.then((_) {}, onError: (_) {});
    return run;
  }

  static Future<void> _startLock = Future.value();

  /// The last start was refused by the server for the daily break limit (server v1.13.2).
  static bool lastStartOverLimit = false;

  /// BREAK_START data (without the evidence). Server 1.14.2: `breakId` only when the break has one.
  static Map<String, dynamic> startData(String type, String name, String? breakId) =>
      {'breakType': type, 'name': name, if (breakId != null && breakId.isNotEmpty) 'breakId': breakId};

  static Future<bool> _start({required String type, required String name, DateTime? plannedEnd, Position? at, String? breakId,
      DateTime? tappedAt}) async {
    final prefs = await SharedPreferences.getInstance();
    try { await prefs.reload(); } catch (_) {}
    lastStartOverLimit = false;
    if (prefs.getBool(kOnBreak) ?? false) return false;
    final now = stampFor(tappedAt, DateTime.now());   // build 97: the Start tap
    final pos = at ?? await _fix();
    final seed = WfApi.newRef();
    await prefs.setString(_kCurrent, jsonEncode({'seed': seed, 'type': type, 'name': name, 'startedAt': now.toUtc().toIso8601String(),
      'plannedEnd': plannedEnd?.toUtc().toIso8601String()}));
    await prefs.setBool(kOnBreak, true);
    unawaited(WfDeviceEvents.noteFact('break', {'on': true}, at: now));   // v10.12 (P1 device events): GPS gap evidence
    await _enqueue({'type': 'BREAK_START', 'at': now.toUtc().toIso8601String(), 'lat': pos?.latitude, 'lng': pos?.longitude,
      ..._fixOf(pos), ...fixAgeOf(pos, now), 'seed': 'break|$seed|start', 'data': {...startData(type, name, breakId), ...await _evidence()}});
    // Server v1.13.2 (§9.1): an online start over the daily limit is refused (BREAK_LIMIT) and the
    // phone must not go on break — wait briefly for the answer; offline it stays on break as before
    try { await syncQueue().timeout(const Duration(seconds: 8)); } catch (_) {}
    unawaited(WfStatus.refresh());   // run 2 (F27): the notice says "On break"
    return prefs.getBool(kOnBreak) ?? false;
  }

  /// Ends the running break (no-op when none). [selfie] JPEG for short breaks that need one.
  /// [autoEnded] run 2 (F26): the app ended a short break 5 min past its limit (no selfie).
  static Future<void> end({Uint8List? selfie, DateTime? when, Position? at, bool autoEnded = false, DateTime? tappedAt}) async {
    final prefs = await SharedPreferences.getInstance();
    final cur = await current();
    await prefs.setBool(kOnBreak, false);
    await prefs.remove(_kCurrent);
    unawaited(WfShortBreakReminders.cancel());
    if (cur == null) return;
    final t = when ?? stampFor(tappedAt, DateTime.now());   // build 97: the End tap (before the selfie)
    unawaited(WfDeviceEvents.noteFact('break', {'on': false}, at: t));   // v10.12 (P1 device events)
    final pos = at ?? (when == null ? await _fix() : null);   // an expired break has no "current" position
    String? selfiePath;
    if (selfie != null && selfie.isNotEmpty) {
      final dir = await _dir();
      final f = File(p.join(dir.path, '${cur['seed']}.jpg'));
      await WfVault.writeFile(f, selfie);   // v10.6 (audit 3): encrypted while waiting
      selfiePath = f.path;
    }
    await _enqueue({'type': 'BREAK_END', 'at': t.toUtc().toIso8601String(), 'lat': pos?.latitude, 'lng': pos?.longitude,
      ..._fixOf(pos), ...fixAgeOf(pos, t), 'seed': 'break|${cur['seed']}|end', 'data': {'breakType': cur['type'], if (autoEnded) 'autoEnded': true, ...await _evidence()}, 'selfie': selfiePath});
    unawaited(syncQueue());
    unawaited(WfStatus.refresh());   // run 2 (F27)
  }

  /// App start / resume: a break past its planned end is ended at that time. Run 2 (F26): a
  /// short break gets 5 minutes past its limit (reminders ring), then ends at that moment.
  static Future<bool> expireIfDue() async {
    final cur = await current();
    final due = autoEndAt(cur);
    if (cur == null || due == null || DateTime.now().isBefore(due)) return false;
    await end(when: due, autoEnded: cur['type'] == 'short');
    return true;
  }

  /// When the app ends [cur] by itself: lunch at its planned end, a short break 5 min later.
  static DateTime? autoEndAt(Map<String, dynamic>? cur) {
    final planned = DateTime.tryParse('${cur?['plannedEnd'] ?? ''}')?.toLocal();
    if (planned == null) return null;
    return cur?['type'] == 'short' ? shortBreakAutoEndAt(planned) : planned;
  }

  /// Clock-out while on a break: the break ends first, at the clock-out's own moment.
  /// v10.10 (audit P2): before, BREAK_END was stamped when this code ran — after a native
  /// clock-out (shift end, location off, overtime end) that is the next app open, hours later.
  static Future<void> endForClockOut({DateTime? at}) async {
    final cur = await current();
    if (cur == null) return;
    await end(when: breakEndFor(cur, at ?? await _nativeClockOutAt(), DateTime.now()));
  }

  /// The BREAK_END instant for a clock-out at [clockOut] (null = unknown): never before the
  /// break started (a stale value from an older shift) and never after its planned end.
  @visibleForTesting
  static DateTime breakEndFor(Map<String, dynamic> cur, DateTime? clockOut, DateTime now) {
    final started = DateTime.tryParse('${cur['startedAt'] ?? ''}')?.toLocal();
    final planned = autoEndAt(cur);
    var t = clockOut ?? now;
    if (started != null && t.isBefore(started)) t = now;
    if (planned != null && t.isAfter(planned)) t = planned;
    if (started != null && t.isBefore(started)) t = started;
    return t;
  }

  /// The instant a native service clocked the employee out, if one is waiting to be processed.
  static Future<DateTime?> _nativeClockOutAt() async {
    final prefs = await SharedPreferences.getInstance();
    try { await prefs.reload(); } catch (_) {}
    if (!(prefs.getBool('has_critical_event_pending') ?? false) && !(prefs.getBool('hasFastClockOutData') ?? false)) {
      return null;
    }
    final utc = DateTime.tryParse(prefs.getString('event_at_utc') ?? '');
    if (utc != null) return utc.toLocal();
    return DateTime.tryParse(prefs.getString('fastClockOutTime') ?? '');
  }

  static Future<Directory> _dir() async {
    final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'break_queue'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// v10.10 (week 2): trusted time for the break event ({} when not available).
  static Future<Map<String, dynamic>> _evidence() async {
    final e = await WfEvidence.capture();
    return e == null ? const {} : {'evidence': e};
  }

  /// Run 1 (Work-Force #5): the accuracy and mock flag of the break's fix, kept for the signed
  /// punch text (not sent as fields of their own).
  static Map<String, dynamic> _fixOf(Position? pos) => pos == null
      ? const {}
      : {if (pos.accuracy > 0) 'accuracy': pos.accuracy, 'mock': pos.isMocked};

  static Future<void> _enqueue(Map<String, dynamic> e) async {
    // Build 97 (A16 23 Nov, with the Production Server): a break event made with no network is sent
    // as offline. The queue stops at its first unsent item, so a BREAK_END queued behind an unsent
    // BREAK_START was never tried offline and went as online 22 s after the phone reconnected.
    final made = await _offlineNow() ? {...e, 'madeOffline': true} : e;
    await WfQueueLock.append(kQueue, jsonEncode(made));   // sync audit (20 Oct, risk 1): shared lock
  }

  /// No network at all right now (the phone's own connectivity facts; a failed check = unknown).
  static Future<bool> _offlineNow() async {
    try {
      final r = await WfNet.check().timeout(const Duration(seconds: 2));
      return r.isEmpty || r.every((x) => x == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  /// Pure (build 97): the queued break event [e] goes as offline — made with no network, a first live
  /// attempt already failed, or sent more than 2 minutes after it happened.
  @visibleForTesting
  static bool sendsOffline(Map<String, dynamic> e, DateTime at, DateTime now) =>
      isOfflineSend(tried: e['tried'] == true || e['madeOffline'] == true, at: at, now: now);

  static bool _syncing = false;

  /// Pure: [queue] with the item [from] replaced by [to] (unchanged when [from] is gone).
  @visibleForTesting
  static List<String> replaced(List<String> queue, String from, String to) {
    final i = queue.indexOf(from);
    return i < 0 ? queue : ([...queue]..[i] = to);
  }

  /// Sends the queued break events in order (selfie first). Stops at the first network problem.
  static Future<void> syncQueue() async {
    if (_syncing) return;
    _syncing = true;
    try {
      while (true) {
        final l = await WfQueueLock.read(kQueue);
        if (l.isEmpty) break;
        final Map<String, dynamic> e;
        try {
          e = Map<String, dynamic>.from(jsonDecode(l.first) as Map);
        } catch (_) {
          // audit (20 Oct): a damaged item no longer blocks every break after it for ever
          await WfRefused.add(stream: 'Breaks', what: 'A break record', message: 'Damaged on the phone');
          await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, l.first));
          continue;
        }
        final data = Map<String, dynamic>.from(e['data'] as Map? ?? {});
        final at = DateTime.tryParse('${e['at']}') ?? DateTime.now();
        if (e['selfie'] != null && data['selfieFileId'] == null) {
          final f = File('${e['selfie']}');
          if (await f.exists()) {
            try {
              data['selfieFileId'] = await WfApi.uploadFile(await WfVault.readFile(f), kind: 'selfie_break', seed: '${e['seed']}', at: at,
                  lat: (e['lat'] as num?)?.toDouble(), lng: (e['lng'] as num?)?.toDouble());
            } on WfApiError catch (err) {
              if (WfApi.isHold(err.status, err.code)) break;
              data['selfieFileId'] = null;   // refused for good: the break is sent without it
              await WfRefused.add(stream: 'Breaks', what: 'Break selfie', status: err.status, code: err.code, message: err.message);
            }
          }
          e['data'] = data;
          // audit (20 Oct): written into the queue as it is NOW — the list read before the upload
          // overwrote a break event added meanwhile
          final first = l.first;
          l[0] = jsonEncode(e);
          await WfQueueLock.edit(kQueue, (now) => replaced(now, first, l[0]));
        }
        // Work-Force (23 Oct, §9.1): a BREAK_START sent again after a first live attempt is marked
        // offline — stored and flagged, never refused for the limit after the phone went on break.
        // E2E 21 Nov: the same for BREAK_END (a break ended with no network reached the server as
        // offline=false), and any break event sent well after it happened.
        if (sendsOffline(e, at, DateTime.now())) {
          data['offline'] = true;
        } else {
          final first = l.first;
          l[0] = jsonEncode({...e, 'data': data, 'tried': true});
          await WfQueueLock.edit(kQueue, (now) => replaced(now, first, l[0]));
        }
        final r = await WfApi.sendEvents([{'type': e['type'], 'at': at, 'lat': e['lat'], 'lng': e['lng'], 'seed': e['seed'], 'data': data,
          'accuracy': e['accuracy'], 'mock': e['mock'], 'locationAgeS': e['locationAgeS']}]);
        if (WfApi.isHold(r.statusCode, WfApi.codeOf(r.body))) break;   // later (v10.10: incl. module off / consent)
        if (e['type'] == 'BREAK_START' && breakLimitRefused(r.body)) await _undoRefusedStart('${e['seed']}');
        if (r.statusCode >= 400) {
          debugPrint('⚠️ [BREAK] ${e['type']} refused ${r.statusCode}');
          await WfRefused.add(stream: 'Breaks', what: '${e['type']}' == 'BREAK_START' ? 'Break start' : 'Break end',
              status: r.statusCode, code: WfApi.codeOf(r.body), message: WfApi.messageOf(r.body), at: at);
        }
        if (e['selfie'] != null) { try { await File('${e['selfie']}').delete(); } catch (_) {} }
        await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, l.first));
      }
    } on SocketException {
      // offline: stays queued
    } catch (e) {
      debugPrint('⚠️ [BREAK] queue: $e');
    } finally {
      _syncing = false;
    }
  }

  /// Pure (E2E 21 Nov): a break event goes as offline when a first live attempt already failed or
  /// it is sent more than 2 minutes after it happened.
  @visibleForTesting
  static bool isOfflineSend({required bool tried, required DateTime at, required DateTime now}) =>
      tried || now.difference(at) > const Duration(minutes: 2);

  /// Pure: the server refused this BREAK_START for the daily limit (server v1.13.2, §9.1).
  static bool breakLimitRefused(String body) {
    try {
      final res = (jsonDecode(body) as Map)['results'];
      return res is List && res.isNotEmpty && res.first is Map && (res.first as Map)['code'] == 'BREAK_LIMIT';
    } catch (_) {
      return false;
    }
  }

  /// The break [startSeed] (`break|<seed>|start`) was refused: off break, and its end is not sent.
  static Future<void> _undoRefusedStart(String startSeed) async {
    final parts = startSeed.split('|');
    if (parts.length < 3) return;
    final seed = parts[1];
    final prefs = await SharedPreferences.getInstance();
    final cur = await current();
    if (cur != null && cur['seed'] == seed) {
      lastStartOverLimit = true;
      await prefs.setBool(kOnBreak, false);
      await prefs.remove(_kCurrent);
      unawaited(WfShortBreakReminders.cancel());
      unawaited(WfDeviceEvents.noteFact('break', {'on': false}, at: DateTime.now()));
    }
    final end = 'break|$seed|end';
    await WfQueueLock.edit(kQueue, (now) => [
          for (final x in now)
            if (!x.contains('"$end"')) x
        ]);
  }

  /// Sign-out wipe: the queued selfies go with the rest of the employee's files.
  static Future<void> deleteFiles() async {
    try {
      final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'break_queue'));
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }
}
