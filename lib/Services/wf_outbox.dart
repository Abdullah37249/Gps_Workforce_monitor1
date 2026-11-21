// ═════════════════════════════════════════════════════════════════════════════
// WfOutbox — records not sent yet are never thrown away (v9.4, D-94, MOBILE_API.md §19.8)
//
//   • pendingCounts()   what is still waiting on this phone, per kind (heartbeat + sign-out)
//   • syncAll()         runs every queue of the app once (the app's own send code)
//   • keepUnsent()      at a sign-out: runs syncAll() once more in CAPTURE mode — every request
//                       the queues would send to a send-only route (/locations, /events, /files,
//                       /attendance/clock-in|clock-out) is written to the employee's encrypted
//                       store instead, together with that employee's (now send-only) token.
//   • startSender()     a background sender that uploads every store whenever there is internet —
//                       also on the company-code screen, before anyone signs in. Each employee's
//                       store is sent with that employee's token only.
//
// Store: <app support>/wf_outbox/<employee key>/NNNNNN.bin, one request per file, encrypted
// (HMAC-SHA256 counter-mode stream + HMAC tag, key 32 random bytes in secure storage
// `wf_outbox_<key>_key`, token in `wf_outbox_<key>_token`). Deleting the key = the data is gone.
// A store is deleted when it is empty (then POST /auth/sign-out { pending: {} }), or when the
// server answers 401 (the 7-day send-only pass ended: HR already has the count).
// ═════════════════════════════════════════════════════════════════════════════
import 'wf_server_switch.dart';
import 'wf_perf.dart';
import 'wf_usage.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants.dart';
import '../Database/db_helper.dart';
import '../Repositories/attendance_out_repository.dart';
import '../Repositories/attendance_repository.dart';
import '../Tracker/Fake_gps_log.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'timezone_check_service.dart';
import 'auto_time_log_service.dart';
import 'battery_sync.dart';
import 'developer_options_check_service.dart';
import 'exit_reason_service.dart';
import 'interval_selfie_service.dart';
import 'power_off_service.dart';
import 'selfie_notification_policy_service.dart';
import 'wf_api.dart';
import 'wf_consent.dart';
import 'wf_sync_scheduler.dart';
import 'wf_refused.dart';
import 'logout_api_service.dart';
import 'wf_auth.dart';
import 'wf_field_ops.dart';
import 'wf_travel.dart';
import 'wf_breaks.dart';
import 'wf_visit_actions.dart';
import 'wf_late_selfie.dart';
import 'wf_error_reporter.dart';

/// Connectivity for the queues: "online" while capturing, so their own send code runs.
class WfNet {
  static Future<List<ConnectivityResult>> check() async =>
      WfOutbox.capturing ? const [ConnectivityResult.wifi] : Connectivity().checkConnectivity();
}

class WfOutbox {
  WfOutbox._();

  /// Routes a send-only token may use (MOBILE_API.md §19.8) — the only requests captured.
  static const captured = {'/locations', '/events', '/attendance/clock-in', '/attendance/clock-out',
    // v10.10 (§7.6): a late selfie for a clock record made before the sign-out
    '/attendance/selfie',
    // v10.1 (D-94 for D-98): Field Operations records made before the sign-out
    '/field-ops/shops', '/field-ops/visits',
    // v10.2 (D-100): Start / End Travel made before the sign-out
    '/travel/start', '/travel/end',
    // v10.8 (D-104): CRM records made before the sign-out (leads, contacts, activities, visits)
    '/crm/leads', '/crm/contacts', '/crm/activities', '/crm/visits/check-in',
    // v10.9 (CRM 2): a draft quotation made before the sign-out
    '/crm/quotations',
    // v10.10 (D-109, §26): Help Desk tickets and customers made before the sign-out
    '/helpdesk/tickets', '/helpdesk/customers',
    // v10.10 (§20.6–20.8): orders and stock return requests made before the sign-out
    '/field-ops/orders', '/field-ops/stock/returns',
    // v10.10 (§27, D-117): Timekeeper marks and requests made before the sign-out
    '/timekeeper/marks', '/timekeeper/wagers', '/timekeeper/leave', '/timekeeper/terminations'};
  static final List<RegExp> _capturedPatterns = [
    // v10.10 (§20.6): "Received" on stock issued to me, made before the sign-out
    RegExp(r'^/field-ops/stock/docs/[0-9a-fA-F-]{36}/receive$'),
    RegExp(r'^/field-ops/shops/[0-9a-fA-F-]{36}/location$'),
    RegExp(r'^/crm/activities/[0-9a-fA-F-]{36}/complete$'),
    // v10.10 (§26): a Help Desk reply / note made before the sign-out
    RegExp(r'^/helpdesk/tickets/[0-9a-fA-F-]{36}/messages$'),
    // v10.10 (HD 3, §26.8): field job steps made before the sign-out (a part added offline is
    // removed by {ref:<clientRef>})
    RegExp(r'^/helpdesk/jobs/[0-9a-fA-F-]{36}/(on-the-way|check-in|photos|parts|check-out)$'),
    RegExp(r'^/helpdesk/jobs/[0-9a-fA-F-]{36}/parts/([0-9a-fA-F-]{36}|\{ref:[^}]+\})/remove$'),
    // a check-out names its check-in by id, or by {ref:<clientRef>} when the check-in is in the same store
    RegExp(r'^/crm/visits/([0-9a-fA-F-]{36}|\{ref:[^}]+\})/check-out$'),
  ];
  static bool isCaptured(String path) => captured.contains(path) || _capturedPatterns.any((rx) => rx.hasMatch(path));

  static bool capturing = false;
  static final List<Map<String, dynamic>> _capture = [];

  /// Test hook (v10.12 P1 send): the requests captured so far.
  @visibleForTesting
  static List<Map<String, dynamic>> get capturedForTest => _capture;

  /// v10.5 (audit 13): while capturing at a sign-out, a queue that is busy (a send running, a row
  /// still being written) is WAITED for (≤ [max]) instead of skipped — skipped rows were deleted
  /// by the wipe that follows.
  static Future<void> waitWhile(bool Function() busy, {Duration max = const Duration(seconds: 60)}) async {
    final end = DateTime.now().add(max);
    while (busy() && DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 300));
    }
  }

  // ── what is waiting ───────────────────────────────────────────────────────

  /// Records of the signed-in employee not yet accepted by the server, per kind.
  static Future<Map<String, int>> pendingCounts() async {
    final out = <String, int>{'points': 0, 'events': 0, 'attendance': 0, 'files': 0, 'other': 0};
    try {
      final c = await DBHelper().getUnpostedCountsFromDB();
      out['attendance'] = (c['Clock In'] ?? 0) + (c['Clock Out'] ?? 0);
      out['points'] = (c['GPS Track'] ?? 0) + (c['Location'] ?? 0);
      out['files'] = c['Selfie'] ?? 0;
      out['events'] = (c['Fake GPS'] ?? 0) + (c['Battery'] ?? 0) + (c['Power Off'] ?? 0);
      out['other'] = c['Leave'] ?? 0;
      // v10.5 (audit 13): clock records the server refused once (posted=2) are re-sent later too
      out['attendance'] = out['attendance']! + await DBHelper().countAttendanceRetry();
      // v10.6: the native event queue file
      out['events'] = out['events']! + await WfApi.nativeQueueCount();
    } catch (_) {}
    // v10.0 (D-98): Field Operations shops / visits / location fixes made offline
    try { out['other'] = out['other']! + await WfFieldOps.count(); } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('flutter.selfie_pending') ?? false) out['files'] = out['files']! + 1;
      // the small event queues kept in preferences (exit reasons, device checks …)
      for (final k in prefs.getKeys()) {
        // v10.5: + the native services' event queue (wf_native_outbox)
        if (!(k.contains('pending') || k.contains('queue') || k == 'wf_native_outbox') || k == 'pending_logouts_queue') continue;   // (old native key, until drained)
        final v = prefs.get(k);
        if (v is String && v.startsWith('[')) {
          try { out['events'] = out['events']! + (jsonDecode(v) as List).length; } catch (_) {}
        } else if (v is List) {
          out['events'] = out['events']! + v.length;
        }
      }
    } catch (_) {}
    out.removeWhere((_, v) => v == 0);
    return out;
  }

  static int total(Map<String, int> c) => c.values.fold(0, (a, b) => a + b);

  /// The total the Home sync card last showed — the sign-out question never shows fewer (30 Oct).
  static int lastShownTotal = 0;
  static int signOutTotal(Map<String, int> c) => total(c) == 0 ? 0 : (lastShownTotal > total(c) ? lastShownTotal : total(c));

  /// Phase 0 (17 Oct audit E2): records a sign-out cannot keep, because their routes are not
  /// send-only ([captured]): queued items such as vehicle (Fleet) forms, and Scheduler visit
  /// results. They are sent only while signed in; the sign-out wipe deletes them, so the
  /// sign-out question names them instead of promising "sent automatically".
  static Future<int> notKeptAtSignOut() async {
    var n = 0;
    try {
      for (final item in await WfFieldOps.queuedItems()) {
        final path = '${item['path'] ?? ''}';
        if (path.isNotEmpty && !isCaptured(path)) n++;
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      n += notKeptVisitActions(prefs.getStringList(WfVisitActions.kQueue) ?? const <String>[]);
    } catch (_) {}
    return n;
  }

  /// Pure: queued Scheduler actions whose RESULT cannot be kept by a sign-out (a 'complete'
  /// carries the result; its VISIT_COMPLETE event alone would be kept).
  static int notKeptVisitActions(List<String> queue) {
    var n = 0;
    for (final e in queue) {
      try {
        final a = jsonDecode(e);
        if (a is Map && a['type'] == 'complete') n++;
      } catch (_) {}
    }
    return n;
  }

  // ── send everything once (the app's own queues) ───────────────────────────

  static Future<void> _run(String name, Future<void> Function() f) async {
    try {
      await f().timeout(const Duration(seconds: 90));
    } catch (e) {
      debugPrint('⚠️ [OUTBOX] $name: $e');
    }
  }

  static DateTime? _lastAuto;
  static bool _autoRunning = false;

  /// Run 2 (F48): called after every successful heartbeat. A queued clock-in / clock-out (or any
  /// other waiting record) is sent as soon as the server answers again — before, the clock-out
  /// made offline waited until "Sync now" while points went at once. At most every 2 minutes.
  static Future<void> syncIfPending() async {
    if (_autoRunning) return;
    final now = DateTime.now();
    if (_lastAuto != null && now.difference(_lastAuto!) < const Duration(minutes: 2)) return;
    _autoRunning = true;
    try {
      if (total(await pendingCounts()) == 0) return;
      _lastAuto = now;
      await syncAll();
    } catch (_) {
    } finally {
      _autoRunning = false;
    }
  }

  static Future<void> syncAll() async {
    // Build 92 (prod 12 Nov): attendance in the order it happened — a clock-out made before the
    // oldest waiting clock-in (yesterday's automatic clock-out) goes first; otherwise today's
    // clock-in reached the server before it and was refused ALREADY_CLOCKED_IN. Then the clock-ins,
    // the breaks, the remaining clock-outs; points and everything else after.
    DateTime? firstIn;
    try { firstIn = await AttendanceRepository().oldestUnpostedAt(); } catch (_) {}
    if (firstIn != null) {
      final before = firstIn;
      await _run('clock-out (before the waiting clock-in)', () async => AttendanceOutRepository().syncUnposted(before: before));
    }
    await _run('clock-in', () => AttendanceRepository().syncUnposted());
    await _run('breaks', () => WfBreaks.syncQueue());
    await _run('clock-out', () async => AttendanceOutRepository().syncUnposted());
    await _run('points', () async => LocationBulkTracker.instance.syncPendingRecords());
    await _sendQueues();
  }

  /// Run 1 (S7): every queue except attendance and location points, with the queues' own send
  /// code. The Home card counts these as "other items"; before, several were only sent by the
  /// event or screen that made them (an internet edge, the next app start, a missed presence
  /// check, Settings > Sync now), so one could wait for ever while the phone was online.
  static Future<void> _sendQueues() async {
    await _run('native', () => WfApi.drainNativeOutbox());
    await _run('fake gps', () => FakeGpsLog.syncPending());
    await _run('battery', () => BatterySyncService.syncPendingBatteryEvents());
    await _run('power off', () => PowerOffService.syncPendingPowerOffEvents());
    await _run('dev options', () => DeveloperOptionsCheckService.syncPendingQueue());
    await _run('auto time', () => AutoTimeCheckService.syncPendingQueue());
    await _run('timezone', () => TimezoneCheckService.syncPendingQueue());
    await _run('exit reasons', () => ExitReasonService.flushPending());
    await _run('field operations', () => WfFieldOps.syncQueue());
    await _run('travel', () => WfTravel.syncQueue());
    await _run('breaks', () => WfBreaks.syncQueue());
    await _run('visits', () => WfVisitActions.syncQueue());   // v10.5: Scheduler start / complete / result; v10.2: both captured into the store at a sign-out
    if (Get.isRegistered<SelfieNotificationPolicyService>()) {
      await _run('shift selfie', () => Get.find<SelfieNotificationPolicyService>().syncPendingSelfieNow());
    }
    if (Get.isRegistered<IntervalSelfieService>()) {
      await _run('presence selfies', () => Get.find<IntervalSelfieService>().syncPendingNow());
    }
  }

  static bool _queuesRunning = false;
  static bool _keeping = false;   // a sign-out is keeping the unsent records

  /// Run 1 (S7): the shared scheduler's 'queues' task (after attendance and the home card, before
  /// the signed-out stores). Not while a sign-out is capturing, not twice at once, not signed out.
  static Future<void> syncQueues() async {
    if (capturing || _keeping || _queuesRunning) return;
    _queuesRunning = true;
    try {
      if (await WfAuth.token() == null) return;
      await _sendQueues();
      await _run('late selfies', () => WfLateSelfie.drain());   // v10.10 (§7.6), also sent by the heartbeat
    } finally {
      _queuesRunning = false;
    }
  }

  // ── capture (called by WfApi while [capturing]) ───────────────────────────

  /// A JSON request the queues tried to send while capturing; null = not a record (not captured).
  static http.Response? captureJson(String method, String path, Object? body) {
    if (!capturing) return null;
    if (method != 'POST' || !isCaptured(path)) {
      throw const SocketException('capturing: not a record');   // the queue keeps it; deleted by the wipe
    }
    // an empty batch is no record (the server refuses it, 400)
    if (body is Map && ((body['events'] is List && (body['events'] as List).isEmpty) ||
        (body['points'] is List && (body['points'] as List).isEmpty))) {
      return http.Response('{"results":[],"accepted":0}', 200, headers: {'content-type': 'application/json'});
    }
    _capture.add({'path': path, 'body': body});
    return http.Response('{"captured":true,"results":[],"accepted":0}', 200, headers: {'content-type': 'application/json'});
  }

  /// A file (selfie) upload while capturing: kept with its fields; a placeholder file id is
  /// returned and replaced by the real one when the store is sent.
  static String? captureFile(Uint8List bytes, Map<String, String> fields, String fileName) {
    if (!capturing) return null;
    final id = 'outbox-file-${_capture.length}-${DateTime.now().microsecondsSinceEpoch}';
    _capture.add({'path': '/files', 'fields': fields, 'fileName': fileName, 'bytes': base64Encode(bytes), 'placeholder': id});
    return id;
  }

  /// At a sign-out with records left: capture them into [employeeId]'s store with [token].
  /// Returns how many requests were stored.
  static Future<int> keepUnsent(String employeeId, String token) async {
    _keeping = true;   // run 1 (S7): no scheduler queue run starts from now on
    try {
      await waitWhile(() => _queuesRunning);   // …and one already running ends first
      // v10.5 (audit 13): one lock across capture and send — a store being sent is not written
      await waitWhile(() => _sending);
      _sending = true;
      try {
        return await _keepUnsent(employeeId, token);
      } finally {
        _sending = false;
      }
    } finally {
      _keeping = false;
    }
  }

  static Future<int> _keepUnsent(String employeeId, String token) async {
    try { await DBHelper().requeueAttendanceRetry(); } catch (_) {}
    _capture.clear();
    capturing = true;
    try {
      await syncAll();
      // Phase 0 (audit E2): late selfies of clock records made before the sign-out are a
      // send-only route too (/attendance/selfie); before, nothing tried them while capturing
      await _run('late selfies', () => WfLateSelfie.drain());
    } finally {
      capturing = false;
    }
    if (_capture.isEmpty) return 0;
    final key = _keyOf(employeeId);
    final dir = await _dir(key);
    final secret = await _secret(key, create: true);
    // v10.5 (audit 13): new files after the HIGHEST number (a count overwrote files left after
    // earlier ones were sent)
    var n = 0;
    for (final f in await _files(dir)) {
      final i = int.tryParse(f.path.split(Platform.pathSeparator).last.replaceAll('.bin', '')) ?? 0;
      if (i > n) n = i;
    }
    for (final item in _capture) {
      n++;
      await File('${dir.path}/${n.toString().padLeft(6, '0')}.bin')
          .writeAsBytes(_Seal.seal(secret!, utf8.encode(jsonEncode(item))), flush: true);
    }
    await WfAuth.secureWrite('wf_outbox_${key}_token', token);
    final count = _capture.length;
    _capture.clear();
    debugPrint('📦 [OUTBOX] kept $count request(s) for $key');
    return count;
  }

  /// How many requests are waiting in all stores (for messages).
  static Future<int> storedCount() async {
    var n = 0;
    final root = await _root();
    if (!await root.exists()) return 0;
    await for (final d in root.list()) {
      if (d is Directory) n += (await _files(d)).length;
    }
    return n;
  }

  // ── background sender ─────────────────────────────────────────────────────

  static StreamSubscription? _net;
  static bool _sending = false;

  static void startSender() {
    // v10.10 (audit week 3): the shared scheduler replaces the 2-min timer
    WfSyncScheduler.register('outbox', WfSyncOrder.outbox, sendStores);
    WfSyncScheduler.register('queues', WfSyncOrder.queues, syncQueues);   // run 1 (S7)
    WfSyncScheduler.register('errors', WfSyncOrder.outbox + 10, WfErrorReporter.flush);   // owner (19 Oct, errors)
    WfSyncScheduler.register('usage', WfSyncOrder.outbox + 20, WfUsage.flush);   // Phase D (28 Oct): success signals
    WfSyncScheduler.register('perf', WfSyncOrder.outbox + 30, WfPerf.flush);   // build 83 (§36): app performance
    _net ??= Connectivity().onConnectivityChanged.listen((r) {
      if (r.any((x) => x != ConnectivityResult.none)) unawaited(sendStores());
    });
    unawaited(sendStores());
  }

  /// Uploads every store with its own employee's token. Safe to call any time.
  static Future<void> sendStores() async {
    if (_sending || capturing) return;
    if (await WfServerSwitch.blocked()) return;   // owner (17 Oct): never to another server
    _sending = true;
    try {
      // v10.5 (audit 10): sign-outs made offline end their session on the server now
      await LogoutApiService.flushPendingLogouts();
      final root = await _root();
      if (!await root.exists()) return;
      await for (final d in root.list()) {
        if (d is Directory) await _sendStore(d);
      }
    } catch (e) {
      debugPrint('⚠️ [OUTBOX] send: $e');
    } finally {
      _sending = false;
    }
  }

  static Future<void> _sendStore(Directory dir) async {
    final key = dir.path.split(Platform.pathSeparator).last;
    var token = await WfAuth.secureRead('wf_outbox_${key}_token');
    // E2E 21 Nov (TECNO): the kept token was refused (401 — the session was ended by a lost renewal
    // reply) and the records sat there although the same employee had signed in again. Then they
    // go with that employee's live sign-in; the final sign-out call is not made with it.
    var live = false;
    final secret = await _secret(key);
    if (token == null || secret == null) {
      final n = (await _files(dir)).length;
      if (n > 0) {
        await WfRefused.add(stream: 'Signed-out phone', what: '$n record(s) kept at sign-out',
            message: 'Could not be read any more (sign-in key missing)');
      }
      await _deleteStore(key, dir);   // cannot be read or sent any more
      return;
    }
    // Contract (16 Oct, final): nothing but auth / setup / consent is sent while consent is
    // outstanding — the records stay in the store (held, never dropped)
    if (await WfApi.consentPending()) return;
    final map = await _readMap(dir, secret);   // placeholder file id → real file id
    var dropped = 0;
    // sync audit (20 Oct, risk 2): a record the server keeps answering 5xx no longer blocks the
    // rest of the store until the 8-day limit — after [stuckAfter] runs it stays kept (tried
    // again first every run) and later records that do not depend on it go ahead
    final tries = await _readTries(dir);
    final stuck = <Map<String, dynamic>>[];
    for (final f in await _files(dir)) {
      final name = f.path.split(Platform.pathSeparator).last;
      Map<String, dynamic> item;
      try {
        item = Map<String, dynamic>.from(jsonDecode(utf8.decode(_Seal.open(secret, await f.readAsBytes()))) as Map);
      } catch (_) {
        await WfRefused.add(stream: 'Signed-out phone', what: 'A record kept at sign-out', message: 'Damaged on the phone');
        await f.delete();   // damaged: nothing can be sent from it
        continue;
      }
      if (stuck.isNotEmpty && waitsBehind(item, stuck)) continue;   // its order is kept
      var res = await _send(item, token!, map);
      if (res == _Res.expired && !live) {
        final lt = await _liveTokenFor(key);
        if (lt != null && lt != token) {
          debugPrint('📦 [OUTBOX] $key: kept token refused — the same employee is signed in, sending with that sign-in');
          token = lt;
          live = true;
          res = await _send(item, token, map);
        }
      }
      if (res == _Res.serverError) {
        final n = (tries[name] ?? 0) + 1;
        tries[name] = n;
        await _writeTries(dir, tries);
        if (n < stuckAfter) break;             // server busy: next time
        stuck.add(item);
        continue;
      }
      if (res == _Res.retry) break;            // no internet / server busy: next time
      if (res == _Res.expired) {
        // 401. v10.10 (audit M2): only the end of the 7-day send-only pass (§19.8) ends the store.
        // Before, any 401 — a token refused for a moment before signal came back — deleted every
        // unsent punch for good.
        if (await _olderThan(dir, const Duration(days: 8))) {
          debugPrint('📦 [OUTBOX] $key: send-only pass over (401 after 8 days) — store deleted');
          final n = (await _files(dir)).length;
          await WfRefused.add(stream: 'Signed-out phone', what: '$n record(s) kept at sign-out', status: 401,
              message: 'Not sent within 8 days of signing out');
          await _deleteStore(key, dir);
        }
        return;
      }
      if (res == _Res.dropped) dropped++;
      // v10.10 (audit M3): save the placeholder → file id map BEFORE deleting the sent record —
      // a kill in between lost the mapping and later records went without their selfie
      await _writeMap(dir, secret, map);
      await f.delete();
      if (tries.remove(name) != null) await _writeTries(dir, tries);
    }
    if (dropped > 0) debugPrint('📦 [OUTBOX] $key: $dropped record(s) refused (after sign-out / invalid)');
    if ((await _files(dir)).isEmpty) {
      if (live) {   // E2E 21 Nov: never sign out the live session; the old one is already ended (401)
        await _deleteStore(key, dir);
        debugPrint('📦 [OUTBOX] $key: everything sent with the live sign-in — store deleted');
        return;
      }
      final status = await WfAuth.signOut(withToken: token!, pending: const {});
      if (status == 0) return;                 // offline: try the final sign-out next time
      await _deleteStore(key, dir);
      debugPrint('📦 [OUTBOX] $key: everything sent — store deleted');
    }
  }

  /// Pure: a kept `/events` body with every item made wire-safe ([WfApi.wireSafeEvent]).
  static Object? wireSafeEventsBody(Object? body) {
    if (body is! Map || body['events'] is! List) return body;
    final out = Map<String, dynamic>.from(body);
    out['events'] = [
      for (final e in body['events'] as List)
        e is Map ? WfApi.wireSafeEvent(Map<String, dynamic>.from(e)) : e,
    ];
    return out;
  }

  static Future<_Res> _send(Map<String, dynamic> item, String token, Map<String, String> map) async {
    final h = await WfAuth.headers();
    h['Authorization'] = 'Bearer $token';
    // v10.8: a CRM check-out kept with {ref:<clientRef>} gets the id its check-in received from this store
    var path = '${item['path']}';
    map.forEach((ph, real) { if (ph.startsWith('{ref:')) path = path.replaceAll(ph, real); });
    if (path.contains('{ref:')) {
      await WfRefused.add(stream: 'Signed-out phone', what: _what(item), message: 'The record it belongs to was not accepted');
      return _Res.dropped;   // its check-in was refused: nothing to check out of
    }
    final uri = Uri.parse('${WfApi.base}$path');
    http.Response r;
    try {
      if (item['path'] == '/files') {
        h.remove('Content-Type');
        final req = http.MultipartRequest('POST', uri)..headers.addAll(h);
        req.fields.addAll(Map<String, String>.from(item['fields'] as Map));
        req.files.add(http.MultipartFile.fromBytes('file', base64Decode(item['bytes'] as String), filename: '${item['fileName']}'));
        r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 60))).timeout(const Duration(seconds: 60));
      } else {
        // 21 Oct (iPhone, 400 events.N.source): a store kept by an older build replays its body
        // as it was — the /events items are made wire-safe here too
        var body = jsonEncode(item['path'] == '/events' ? wireSafeEventsBody(item['body']) : item['body']);
        map.forEach((ph, real) => body = body.replaceAll(ph, real));
        if (body.contains('"{ref:')) {
          await WfRefused.add(stream: 'Signed-out phone', what: _what(item), message: 'The record it belongs to was not accepted');
          return _Res.dropped;   // v10.10: the record it names was refused
        }
        // v10.5 (audit 13): a kept file that could not be sent (refused) → no file id at all,
        // never a placeholder the server cannot know (it refused the whole record before)
        body = body.replaceAll(RegExp(r'"outbox-file-[0-9]+-[0-9]+"'), 'null');
        // 26 Oct schema audit: never a null inside a file-id list (["id", null] refused the record)
        if (body.contains('null')) body = jsonEncode(dropNullsInLists(jsonDecode(body)));
        if (item['path'] == '/attendance/clock-in') {
          final b = Map<String, dynamic>.from(jsonDecode(body) as Map)..['offline'] = true;   // §19.8: sent as offline
          body = jsonEncode(b);
        }
        h['Content-Type'] = 'application/json';
        r = await http.post(uri, headers: h, body: body).timeout(const Duration(seconds: 45));
      }
    } catch (_) {
      return _Res.retry;
    }
    // Contract (15 Oct): AFTER_SIGN_OUT is final — falls through to the drop below.
    if (r.statusCode == 401 && WfApi.codeOf(r.body) != 'AFTER_SIGN_OUT') return _Res.expired;
    // v10.5: 423 (company frozen) = later as well — records made before the freeze are accepted (FRZ-05)
    // v10.10 (§3.2, audit M1): 408 is "later" too; 409 CONSENT_REQUIRED keeps the record (§3.2)
    // v10.10 (audit week 1): a module / feature switched off (403) is kept as well, not deleted
    // Contract (16 Oct, final): a 403 (any code) is a refusal of this record only — dropped below
    if (WfApi.isHold(r.statusCode, WfApi.codeOf(r.body))) {
      if (r.statusCode == 409 && WfApi.codeOf(r.body) == 'CONSENT_REQUIRED') {
        try { await WfConsent.markRequired(); } catch (_) {}   // hold: nothing sent until accepted
      }
      return r.statusCode >= 500 ? _Res.serverError : _Res.retry;   // sync audit (20 Oct, risk 2)
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      try {
        final j = jsonDecode(r.body);
        if (item['path'] == '/files' && j is Map && j['fileId'] != null) map['${item['placeholder']}'] = '${j['fileId']}';
        // v10.8: remember the id of a record a later request names by its clientRef ({ref:…})
        final b = item['body'];
        if (j is Map && j['id'] != null && b is Map && b['clientRef'] != null) map['{ref:${b['clientRef']}}'] = '${j['id']}';
        if (j is Map && (int.tryParse('${j['refusedAfterSignOut'] ?? 0}') ?? 0) > 0) {
          await WfRefused.add(stream: 'Signed-out phone', what: _what(item), status: r.statusCode,
              code: 'AFTER_SIGN_OUT', message: 'Made after signing out');
          return _Res.dropped;
        }
      } catch (_) {}
      return _Res.sent;
    }
    await WfRefused.add(stream: 'Signed-out phone', what: _what(item), status: r.statusCode,
        code: WfApi.codeOf(r.body),
        message: WfApi.isTooLarge(r.statusCode, WfApi.codeOf(r.body)) ? 'The file is too large' : WfApi.messageOf(r.body));
    return _Res.dropped;   // 409 AFTER_SIGN_OUT, 400 …: can never be accepted
  }

  /// Server errors (5xx) on one record before the records behind it may go ahead.
  static const int stuckAfter = 5;

  /// Pure (sync audit 20 Oct, risk 2): must [item] wait behind the [stuck] records? It waits
  /// when it is of the same kind (same path: events stay in order, a clock-out never goes
  /// before its clock-in), when anything is waiting behind a stuck clock record (breaks, travel,
  /// points … need the clock-in first; only a photo upload goes ahead), or when it names a stuck
  /// record (its photo placeholder or {ref:clientRef}).
  @visibleForTesting
  static bool waitsBehind(Map<String, dynamic> item, List<Map<String, dynamic>> stuck) {
    final path = '${item['path']}';
    String? raw;
    for (final s in stuck) {
      final sp = '${s['path']}';
      if (sp == path) return true;
      if (sp.startsWith('/attendance') && path != '/files') return true;
      raw ??= jsonEncode(item);
      final ph = s['placeholder'];
      if (ph != null && raw.contains('$ph')) return true;
      final b = s['body'];
      if (b is Map && b['clientRef'] != null && raw.contains('{ref:${b['clientRef']}}')) return true;
    }
    return false;
  }

  static Future<Map<String, int>> _readTries(Directory d) async {
    try {
      final f = File('${d.path}/tries.json');
      if (!await f.exists()) return {};
      return (jsonDecode(await f.readAsString()) as Map).map((k, v) => MapEntry('$k', (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeTries(Directory d, Map<String, int> tries) async {
    try { await File('${d.path}/tries.json').writeAsString(jsonEncode(tries)); } catch (_) {}
  }

  static String _what(Map<String, dynamic> item) {
    final p = '${item['path']}';
    if (p.contains('clock-in')) return 'Clock-in';
    if (p.contains('clock-out')) return 'Clock-out';
    if (p == '/files') return 'Photo';
    if (p.contains('/break')) return 'Break';
    if (p.contains('/events')) return 'Phone events';
    if (p.contains('/locations')) return 'Location points';
    return p;
  }

  // ── storage helpers ───────────────────────────────────────────────────────

  /// E2E 21 Nov: the live token when the signed-in employee owns store [key], else null.
  static Future<String?> _liveTokenFor(String key) async {
    try {
      final t = await WfAuth.token();
      if (t == null || t.isEmpty) return null;
      String? id;
      final e = (await WfConfig.cached())?['employee'];
      if (e is Map && e['id'] != null) id = '${e['id']}';
      if (id == null) {
        final prefs = await SharedPreferences.getInstance();
        final v = prefs.getString('wf_employee_id') ?? prefs.get('emp_id') ?? prefs.get(prefUserId);
        if (v != null && '$v'.isNotEmpty) id = '$v';
      }
      return id != null && _keyOf(id) == key ? t : null;
    } catch (_) {
      return null;
    }
  }

  static String _keyOf(String employeeId) => sha256.convert(utf8.encode('wf-outbox:$employeeId')).toString().substring(0, 24);

  /// Owner (17 Oct, dev / prod split): every kept store goes when the phone moves to another server.
  static Future<void> deleteAllStores() async {
    final r = await _root();
    if (await r.exists()) await r.delete(recursive: true);
  }

  static Future<Directory> _root() async => Directory('${(await getApplicationSupportDirectory()).path}/wf_outbox');

  static Future<Directory> _dir(String key) async {
    final d = Directory('${(await _root()).path}/$key');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// The store's age: its oldest record (records are only ever captured at sign-out).
  static Future<bool> _olderThan(Directory d, Duration age) async {
    try {
      DateTime? oldest;
      for (final f in await _files(d)) {
        final m = (await f.stat()).modified;
        if (oldest == null || m.isBefore(oldest)) oldest = m;
      }
      oldest ??= (await d.stat()).modified;
      return DateTime.now().difference(oldest) > age;
    } catch (_) {
      return false;
    }
  }

  static Future<List<File>> _files(Directory d) async {
    final out = <File>[];
    await for (final f in d.list()) {
      if (f is File && f.path.endsWith('.bin')) out.add(f);
    }
    out.sort((a, b) => a.path.compareTo(b.path));
    return out;
  }

  static Future<Uint8List?> _secret(String key, {bool create = false}) async {
    final v = await WfAuth.secureRead('wf_outbox_${key}_key');
    if (v != null) return base64Decode(v);
    if (!create) return null;
    final rnd = Random.secure();
    final k = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
    await WfAuth.secureWrite('wf_outbox_${key}_key', base64Encode(k));
    return k;
  }

  static Future<Map<String, String>> _readMap(Directory d, Uint8List secret) async {
    final f = File('${d.path}/files.map');
    if (!await f.exists()) return {};
    try {
      return Map<String, String>.from(jsonDecode(utf8.decode(_Seal.open(secret, await f.readAsBytes()))) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeMap(Directory d, Uint8List secret, Map<String, String> m) async {
    if (m.isEmpty) return;
    await File('${d.path}/files.map').writeAsBytes(_Seal.seal(secret, utf8.encode(jsonEncode(m))), flush: true);
  }

  static Future<void> _deleteStore(String key, Directory dir) async {
    try { await dir.delete(recursive: true); } catch (_) {}
    await WfAuth.secureDelete('wf_outbox_${key}_token');
    await WfAuth.secureDelete('wf_outbox_${key}_key');
  }
}

enum _Res { sent, dropped, retry, serverError, expired }

/// Encrypt-then-MAC with HMAC-SHA256: keystream block i = HMAC(k, "enc"|nonce|i), tag = HMAC(k, "mac"|nonce|ct).
class _Seal {
  static Uint8List seal(Uint8List key, List<int> plain) {
    final rnd = Random.secure();
    final nonce = Uint8List.fromList(List.generate(16, (_) => rnd.nextInt(256)));
    final ct = _xor(key, nonce, plain);
    final tag = Hmac(sha256, key).convert([...utf8.encode('mac'), ...nonce, ...ct]).bytes;
    return Uint8List.fromList([...nonce, ...tag, ...ct]);
  }

  static Uint8List open(Uint8List key, List<int> data) {
    final nonce = data.sublist(0, 16), tag = data.sublist(16, 48), ct = data.sublist(48);
    final want = Hmac(sha256, key).convert([...utf8.encode('mac'), ...nonce, ...ct]).bytes;
    var diff = 0;
    for (var i = 0; i < 32; i++) {
      diff |= want[i] ^ tag[i];
    }
    if (diff != 0) throw const FormatException('outbox: damaged');
    return _xor(key, nonce, ct);
  }

  static Uint8List _xor(Uint8List key, List<int> nonce, List<int> data) {
    final out = Uint8List(data.length);
    final h = Hmac(sha256, key);
    final prefix = [...utf8.encode('enc'), ...nonce];
    for (var block = 0; block * 32 < data.length; block++) {
      final ks = h.convert([...prefix, (block >> 24) & 255, (block >> 16) & 255, (block >> 8) & 255, block & 255]).bytes;
      for (var i = 0; i < 32 && block * 32 + i < data.length; i++) {
        out[block * 32 + i] = data[block * 32 + i] ^ ks[i];
      }
    }
    return out;
  }
}

/// Pure (26 Oct schema audit): [v] with every null removed from every list, at any depth.
Object? dropNullsInLists(Object? v) {
  if (v is List) return [for (final e in v) if (e != null) dropNullsInLists(e)];
  if (v is Map) return {for (final e in v.entries) e.key: dropNullsInLists(e.value)};
  return v;
}
