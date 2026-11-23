// ═════════════════════════════════════════════════════════════════════════════
// WfApi — one client for the new server (Mobile API v1, Stage 1)
//
// Every call here sends: Authorization: Bearer <token>, X-Install-Id,
// X-App-Build (real versionCode), X-App-Version, Accept, Content-Type.
//
// The old screens/services still build their old ORDS bodies and still read
// old ORDS-shaped answers ({"items":[...]} with old column names). The
// adapters below translate in both directions, so the old code paths keep
// working unchanged while talking to the new server:
//   • legacyGet(kind, …)      → GET /config, answered in the old ORDS shape
//   • eventPost(type, …)      → POST /events from an old body
//   • clockInFromLegacy(…)    → POST /files + POST /attendance/clock-in
//   • clockOutFromLegacy(…)   → POST /files + POST /attendance/clock-out
//   • postLocations(…)        → POST /locations
//   • heartbeat(…)            → POST /heartbeat (+ commands)
//   • pushToken(…)            → POST /push-token
//
// Network failures are re-thrown as SocketException so every existing
// offline queue keeps working exactly as before.
// ═════════════════════════════════════════════════════════════════════════════

import 'package:GPS_Workforce_Monitor/ui/secure_screen.dart';
import 'wf_http.dart';
import 'wf_queue_lock.dart';
import 'wf_session_end.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'wf_location_settings.dart';
import 'wf_fresh_fix.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'wf_diagnostics.dart';
import 'wf_early_out.dart';
import 'wf_company_demo.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'fcm_service.dart';
import 'wf_refresh.dart';
import 'wf_today.dart';
import 'wf_renewal.dart';
import 'wf_auth.dart';
import 'wf_evidence.dart';
import 'wf_late_selfie.dart';
import 'wf_ui_stuck.dart';
import 'wf_consent.dart';
import 'wf_overtime_rules.dart';
import 'wf_refused.dart';
import 'wf_sync.dart';
import 'wf_auth_state.dart';
import 'wf_shift_clock.dart';
import 'wf_visit_actions.dart';
import 'wf_field_ops.dart';
import 'wf_travel.dart';
import 'wf_breaks.dart';
import 'wf_perf.dart';
import 'wf_usage.dart';
import 'wf_network.dart';
import 'wf_device_events.dart';
import 'wf_read_cache.dart';
import 'wf_identity.dart';
import 'wf_tasks.dart';
import 'wf_modules.dart';
import 'wf_outbox.dart';
import 'wf_saved_login.dart';
import 'wf_policy.dart';
import 'wf_engine.dart';
import 'wf_timekeeper.dart';
import 'wf_net_monitor.dart';
import 'wf_health.dart';
import 'wf_reliability.dart';
import 'wf_event_chain.dart';
import 'wf_integrity.dart';
import 'wf_device_logs.dart';
import 'wf_wipe.dart';
import 'wf_recovery.dart';
import 'wf_privacy.dart';
import 'wf_background_sync.dart';
import 'live_distance.dart' show ServerDistance;
import 'wf_dropped.dart';
import 'wf_push.dart' show WfCommandSeen, WfPush;
import 'wf_error_reporter.dart';
import 'wf_errors.dart';

class WfApi {
  /// Build 92: bumped when a clock-out comes back ALREADY_CLOCKED_OUT (this isolate only; the
  /// card also re-reads the server on every resume).
  static final ValueNotifier<int> alreadyClosedSeen = ValueNotifier<int>(0);
  /// v10.3 (D-101, §22.1): the server's apiUrl after sign-in (built-in address as fallback).
  static String get base => WfNetwork.base;

  // Pref keys the rest of the app can read.
  static const String kSessionId      = 'wf_session_id';
  static const String kLastSessionId  = 'wf_last_session_id';   // v10.5: the session closed last
  static const String kPresenceScheduled = 'wf_presence_scheduled';   // v10.5: capturedAt → scheduledAt
  static const String kAuthExpired    = 'wf_auth_expired';
  static const String kFrozen         = 'wf_account_frozen';
  static const String kUpdateRequired = 'wf_update_required';
  static const String kPendingSignOut = 'wf_pending_sign_out';
  /// D-127: + clock-out id → the server's distance block of that session (JSON).
  static const String kServerDistancePrefix = 'wf_server_distance_';
  static const String kPendingSignOutAt = 'wf_pending_sign_out_at';
  /// 21 Oct (iPhone, signed out right after an app update): why the flag was set and by which
  /// build. A flag without both, or from another build, is stale and is dropped — never a sign-out.
  static const String kPendingSignOutWhy = 'wf_pending_sign_out_why';
  static const String kPendingSignOutBuild = 'wf_pending_sign_out_build';

  /// Pure: does a kept "sign out when the app opens" flag still count? Only with a reason and
  /// when it was set by THIS build (an app update never signs out; a real session end is told
  /// again by the server — 401 / heartbeat sendOnly / command).
  static bool pendingSignOutValid({String? why, String? build, String? currentBuild}) =>
      (why ?? '').isNotEmpty && (build ?? '').isNotEmpty && build == currentBuild;

  static Future<String?> _buildNumber() async {
    try { return (await PackageInfo.fromPlatform()).buildNumber; } catch (_) { return null; }
  }

  /// The server ended the session while no screen was up: the screen signs out when opened.
  /// Pure (build 96, LABLI1 — prod: 96 × 401 on /perf and /usage from a signed-out install):
  /// the app's own reports (speed, usage) go only while this phone is signed in. They are not
  /// send-only routes, so after a sign-out they wait (and are dropped with the phone's data).
  static bool reportsAllowed({required bool hasToken, required bool authExpired, required bool pendingSignOut}) =>
      hasToken && !authExpired && !pendingSignOut;

  static Future<bool> mayReport() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final t = await WfAuth.token();
      return reportsAllowed(hasToken: t != null && t.isNotEmpty, authExpired: prefs.getBool(kAuthExpired) ?? false,
          pendingSignOut: prefs.getBool(kPendingSignOut) ?? false);
    } catch (_) {
      return false;
    }
  }

  static Future<void> markPendingSignOut(SharedPreferences prefs, String why) async {
    debugPrint('🚪 [SIGN-OUT] pending (no screen): $why');
    await prefs.setBool(kPendingSignOut, true);
    await prefs.setString(kPendingSignOutAt, DateTime.now().toUtc().toIso8601String());
    await prefs.setString(kPendingSignOutWhy, why);
    final b = await _buildNumber();
    if (b != null) await prefs.setString(kPendingSignOutBuild, b);
  }

  static Future<void> clearPendingSignOut(SharedPreferences prefs) async {
    for (final k in [kPendingSignOut, kPendingSignOutAt, kPendingSignOutWhy, kPendingSignOutBuild]) {
      await prefs.remove(k);
    }
  }
  static const String kLastHeartbeat  = 'wf_last_heartbeat_at';
  static const String kLastServerTime = 'wf_last_server_time';
  /// v7: the server signed this phone out (another authorized phone signed in,
  /// or the administrator revoked this one): {"code", "message"} as JSON.
  static const String kDeviceSignedOut = 'wf_device_signed_out';

  // ── low level ─────────────────────────────────────────────────────────────

  /// Pure: 502 / 503 / 504 — the gateway while the server restarts (not reported, 27 Oct);
  /// 520–530 — Cloudflare in front of it (tunnel drops, 28 Oct prod monitor ERR-TW3VMT).
  static bool gatewayGap(int status) => status == 502 || status == 503 || status == 504 || (status >= 520 && status <= 530);

  /// Pure: an answer worth the one retry — a gateway gap, or (30 Oct, Work-Force: the build-78 heartbeat
  /// 500s came while the server was switching versions in a deploy) a 500 on a heartbeat. A 500 that
  /// comes back again on the retry is still reported.
  static bool retryStatus(int status, String path) {
    if (gatewayGap(status)) return true;
    final p = path.split('?').first;
    return status == 500 && (p == '/heartbeat' || p == '/device/heartbeat');
  }

  /// 28 Oct (prod monitor ERR-TW3VMT / NET-003): the prod tunnel drops every 5–15 min. These calls are
  /// safe to send twice (the server de-duplicates points by seq), so a gateway answer or a dropped
  /// connection is tried once more after [retryDelay] — at most one such retry a minute.
  static bool retryablePath(String path) {
    final p = path.split('?').first;
    const exact = {'/live', '/heartbeat', '/device/heartbeat', '/locations', '/me/shift', '/config'};
    return exact.contains(p) || exact.any((e) => p.startsWith('$e/'));
  }

  /// Phase D (28 Oct): the calls the server makes for the app on its own (heartbeat, /config, point
  /// uploads, notices read) are counted as success signals; the server's own 5xx as a failure.
  static void _noteUsage(String method, String path, int status) {
    final p = path.split('?').first;
    final f = p.contains('heartbeat')
        ? 'heartbeat'
        : p == '/config'
            ? 'config_load'
            : (method == 'POST' && p == '/locations')
                ? 'location_upload'
                : (method != 'GET' && p.startsWith('/notifications'))
                    ? 'mark_read'
                    : (method != 'GET' && p.startsWith('/tasks'))
                        ? 'task_update'
                        : method == 'POST'
                        ? const {
                            '/consent': 'consent_accept',
                            '/leave': 'leave_request',
                            '/expenses': 'expense_submit',
                            '/travel/start': 'travel_start',
                            '/travel/end': 'travel_end',
                          }[p]
                        : null;
    if (f == null) return;
    if (status >= 200 && status < 400) {
      WfUsage.note(f);
    } else if (status >= 500 && !gatewayGap(status)) {
      WfUsage.note(f, outcome: 'fail');
    }
  }

  static Duration retryDelay = const Duration(milliseconds: 1500);
  static DateTime? _lastRetry;

  static bool _takeRetry(String path) {
    if (!retryablePath(path)) return false;
    final now = DateTime.now();
    if (_lastRetry != null && now.difference(_lastRetry!) < const Duration(minutes: 1)) return false;
    _lastRetry = now;
    return true;
  }

  static Future<http.Response> _send(
      String method, String path, {Object? body, Map<String, String>? extra, bool afterRenew = false}) async {
    // v9.4 (D-94): at a sign-out the queues' requests are kept for the send-only sender
    final captured = WfOutbox.captureJson(method, path, body);
    if (captured != null) return captured;
    final tDiag0 = DateTime.now();   // build 97 (23 Nov, DCODE): where a slow call waits (debug log only)
    final screen = WfReadCache.routeNow();   // 30 Oct: a saved copy's age goes to the screen that asked
    // Work-Force finding #2 (D-86): while the consent notice is not accepted the server answers
    // every call except consent / password / sign-out with 409 CONSENT_REQUIRED. Those calls are
    // answered here, without the network (queues hold them as they do for the server's 409).
    if (!consentFreePath(path) && await consentPending()) {
      unawaited(WfAuthState.consentNeeded());
      return consentHoldResponse();
    }
    // prod test (20 Oct, A32): while the admin-set password must still be changed the server answers
    // 409 to everything else — hold on the phone (no request, no refusal) until it is changed
    if (!consentFreePath(path) && await passwordChangePending()) return passwordHoldResponse();
    // engine step 2 (§37): renew before the 12 h access token runs out (cheap when not due)
    if (!afterRenew && !path.startsWith('/auth/')) await WfRenewal.renewIfDue();
    final tDiagR = DateTime.now();
    final h = await WfAuth.headers();
    final tDiagH = DateTime.now();
    if (tDiagH.difference(tDiag0).inMilliseconds > 1500) {
      debugPrint('⏱️ [WfApi] $method $path waited before sending: checks+renew ${tDiagR.difference(tDiag0).inMilliseconds} ms, headers ${tDiagH.difference(tDiagR).inMilliseconds} ms');
    }
    if (extra != null) h.addAll(extra);
    final uri = Uri.parse('$base$path');
    // v10.3 (§22.1): history uploads are sent compressed when the server asks for it
    final zip = method == 'POST' && path == '/locations' && body != null && WfNetwork.gzip;
    if (zip) h['Content-Encoding'] = 'gzip';
    http.Response r;
    var sw = Stopwatch()..start();   // 17 Oct (owner): NET_WEAK — round trips of the app's own requests
    var retried = false;
    // build 96 (LABLI1): a call broken on the network is sent once more at once on a NEW
    // connection when it is safe to repeat (GET, or a body with a clientRef) — no minute cap
    final repeatable = WfHttp.repeatable(method, body);
    Future<bool> retry({bool network = false}) async {
      if (retried) return false;
      final fresh = network && repeatable;
      if (!fresh && !_takeRetry(path)) return false;
      retried = true;
      if (network) WfHttp.reset();
      await Future.delayed(fresh ? const Duration(milliseconds: 300) : retryDelay);
      sw = Stopwatch()..start();
      return true;
    }
    void diag(Object e) => WfPerf.failedCall(path, sw.elapsedMilliseconds, stage: WfHttp.stageOf(e), family: WfHttp.familyOf(e));
    while (true) {
    try {
      // build 96: the shared keep-alive client (10 s connect, 25 s for the whole reply)
      final c = WfHttp.client;
      if (method == 'GET') {
        r = await c.get(uri, headers: h).timeout(WfHttp.replyTimeout);
      } else if (method == 'PUT') {
        // v8: Task Manager timesheet entries (PUT /timesheet/entries/:id)
        r = await c
            .put(uri, headers: h, body: body == null ? null : jsonEncode(body))
            .timeout(WfHttp.replyTimeout);
      } else {
        r = await c
            .post(uri, headers: h, body: body == null ? null : (zip ? gzip.encode(utf8.encode(jsonEncode(body))) : jsonEncode(body)))
            .timeout(WfHttp.replyTimeout);
      }
      if (sw.elapsedMilliseconds > 3000) debugPrint('⏱️ [WfApi] $method $path network ${sw.elapsedMilliseconds} ms (status ${r.statusCode})');
      if (retryStatus(r.statusCode, path) && await retry()) continue;
      break;
    } on TimeoutException catch (e) {
      diag(e);
      if (repeatable && await retry(network: true)) continue;
      WfPerf.call(path, sw.elapsedMilliseconds);   // build 83 (§36): no answer at all is the slowest call
      WfNetwork.noteNetworkError('timeout');   // v10.12 (P1 net): the reason feeds the honest state
      unawaited(WfDeviceEvents.noteRequestTime(path, timedOut: true));
      final kept = method == 'GET' ? await WfReadCache.serve(path, route: screen) : null;   // owner 17 Oct: never an error
      if (kept != null) return kept;
      throw const SocketException('timeout');
    } on HandshakeException catch (e) {
      diag(e);
      if (await retry(network: true)) continue;
      WfNetwork.noteNetworkError(e);
      // owner (19 Oct, errors): a failed secure connection is not "no internet" — reported (no text)
      WfErrorReporter.apiFailure(path: path, error: e);
      final kept = method == 'GET' ? await WfReadCache.serve(path, route: screen) : null;
      if (kept != null) return kept;
      throw SocketException('ssl: $e');
    } on http.ClientException catch (e) {
      diag(e);
      if (await retry(network: true)) continue;
      WfNetwork.noteNetworkError(e);
      final kept = method == 'GET' ? await WfReadCache.serve(path, route: screen) : null;
      if (kept != null) return kept;
      throw SocketException(e.message);
    } on SocketException catch (e) {
      diag(e);
      if (await retry(network: true)) continue;
      WfNetwork.noteNetworkError(e);
      final kept = method == 'GET' ? await WfReadCache.serve(path, route: screen) : null;
      if (kept != null) return kept;
      rethrow;
    }
    }
    // engine step 2 (§37.3): 401 ACCESS_EXPIRED = renew in the background and send this call again —
    // never a sign-out, never a clock-out. A failed renewal (no network, 5xx, 429) returns the 401
    // as it is: queues keep the record and try later. A refused renewal is handed to the session-end
    // handling with the renewal's own answer.
    if (r.statusCode == 401 && !afterRenew && errorCode(r) == 'ACCESS_EXPIRED') {
      final used = (h['Authorization'] ?? '').replaceFirst('Bearer ', '');
      final rr = await WfRenewal.renew(usedAccessToken: used.isEmpty ? null : used, reason: path);
      if (rr.outcome == RenewOutcome.renewed || rr.outcome == RenewOutcome.notNeeded) {
        return _send(method, path, body: body, extra: extra, afterRenew: true);
      }
      if (rr.outcome == RenewOutcome.refused) {
        final refusal = http.Response(rr.body, rr.status, headers: {'content-type': 'application/json'});
        await _afterResponse(refusal, '/auth/renew');
        return r;
      }
      return r;
    }
    WfPerf.call(path, sw.elapsedMilliseconds, status: r.statusCode);   // build 83 (§36): slow_call
    WfNetwork.noteOk(r.statusCode);   // v10.12 (P1 net): a 5xx means Work-Force, not the internet
    // Diagnostics "Last sync": a heartbeat / config answered by the server counts as a sync
    if (r.statusCode >= 200 && r.statusCode < 400 && (path.startsWith('/heartbeat') || path.startsWith('/device/heartbeat') || path.startsWith('/config'))) {
      unawaited(SharedPreferences.getInstance().then((p) => p.setString('wf_last_sync_any_at', DateTime.now().toIso8601String())).then((_) {}, onError: (_) {}));
    }
    unawaited(WfDeviceEvents.noteRequestTime(path, rttMs: sw.elapsedMilliseconds));
    _noteUsage(method, path, r.statusCode);
    // 28 Oct (§22.3, parity audit): pacing ("next") is read from EVERY reply, not only /locations and /live
    if (r.statusCode >= 200 && r.statusCode < 300 && r.body.contains('"next"')) {
      try { WfNetwork.applyNext((jsonDecode(r.body) as Map)['next']); } catch (_) {}
    }
    await _afterResponse(r, path);
    // owner (19 Oct, errors): every 5xx is reported (path without query / ids, the server's ERR-…)
    // 27 Oct (Work-Force): 502 / 503 / 504 are the proxy while the server restarts (deploys) — the
    // read falls back to the kept copy and queued records wait; only the server's own 5xx are reported
    if (r.statusCode >= 500 && !gatewayGap(r.statusCode)) WfErrorReporter.apiFailure(path: path, status: r.statusCode, body: r.body);
    // Owner (17 Oct): every read is kept; a server that is down / busy answers with the kept copy
    if (method == 'GET') {
      if (r.statusCode >= 200 && r.statusCode < 300) {
        unawaited(WfReadCache.keep(path, r, route: screen));
      } else if (WfReadCache.fallsBack(status: r.statusCode)) {
        final kept = await WfReadCache.serve(path, route: screen);
        if (kept != null) return kept;
      }
    }
    return r;
  }

  /// Pure: calls allowed while consent is outstanding (the server's own exceptions: the notice,
  /// its answer, "shown", the password change; sign-in / sign-out don't go through [_send]).
  static bool consentFreePath(String path) {
    final p = path.split('?').first;
    // Contract (16 Oct, final): auth/password, auth/sign-out (sign-in), setup, GET/POST /consent
    // and /consent/shown — nothing else (POST /device/logs and the outbox are held too)
    return const {'/consent', '/consent/shown', '/auth/password', '/auth/sign-out', '/auth/sign-in', '/setup'}.contains(p);
  }

  /// The local answer for a call held back while consent is outstanding (same shape as the server's).
  static http.Response consentHoldResponse() => http.Response(
      '{"code":"CONSENT_REQUIRED","message":"Please accept the location and selfie notice to continue.","local":true}', 409,
      headers: {'content-type': 'application/json'});

  static http.Response passwordHoldResponse() => http.Response(
      '{"code":"PASSWORD_CHANGE_REQUIRED","message":"Please change the password your company gave you to continue.","local":true}', 409,
      headers: {'content-type': 'application/json'});

  static Future<bool> passwordChangePending() async {
    try {
      final p = await SharedPreferences.getInstance();
      return p.getBool('wf_must_change_password') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> consentPending() async {
    try {
      // owner (19 Oct, MASVS privacy): held only while consent is explicitly outstanding — an unknown
      // state stops recording (WfConsent.allowed) but must not hold records already made
      return WfConsent.sendHeld(await SharedPreferences.getInstance());
    } catch (_) {
      return false;
    }
  }

  static Future<http.Response> post(String path, Object? body) => _send('POST', path, body: body ?? {});
  static Future<http.Response> put(String path, Object? body) => _send('PUT', path, body: body ?? {});
  static Future<http.Response> get(String path, {Map<String, String>? extra}) =>
      _send('GET', path, extra: extra);

  /// App-wide reactions (guide B.9): flags that the UI layer can act on.
  static Future<void> _afterResponse(http.Response r, String path) async {
    if (r.statusCode < 400) {
      // v10.10 (audit week 1): a later success ends a freeze / an update demand the app saw
      // before (the flags used to stay set until the next sign-in)
      if (r.statusCode >= 200 && r.statusCode < 300) {
        unawaited(WfEvidence.noteServerReply(r.headers['date']));   // v10.10 (week 2): trusted-time anchor
        try {
          final prefs = await SharedPreferences.getInstance();
          if (prefs.getBool(kFrozen) ?? false) await prefs.setBool(kFrozen, false);
          // /config answers older builds too (it carries the minimum build), so only a normal call
          // proves the update demand is over
          if (!path.startsWith('/config')) {
            if (prefs.getBool(kUpdateRequired) ?? false) await prefs.setBool(kUpdateRequired, false);
            if (prefs.containsKey(WfAuthState.kUpdateRequiredBuild)) await prefs.remove(WfAuthState.kUpdateRequiredBuild);
            if (prefs.containsKey(WfAppVersion.kRequiredStoreUrl)) await prefs.remove(WfAppVersion.kRequiredStoreUrl);
          }
        } catch (_) {}
      }
      return;
    }
    debugPrint('⚠️ [WfApi] $path → ${r.statusCode} ${r.body.length > 300 ? r.body.substring(0, 300) : r.body}');
    try {
      final prefs = await SharedPreferences.getInstance();
      // Work-Force (21 Oct): a wrong current password on /auth/password is 401 INVALID_CREDENTIALS —
      // a refusal for the form, not a session end.
      // engine step 2 (§37.3): ACCESS_EXPIRED is the 12 h access token — renewed in the background,
      // never "signed out" (it reaches here only when the renewal could not run, e.g. offline)
      if (r.statusCode == 401 && !const {'INVALID_CREDENTIALS', 'ACCESS_EXPIRED'}.contains(errorCode(r))) {
        await prefs.setBool(kAuthExpired, true);
        final code = errorCode(r);
        // v9.6 (D-96): a revoked phone or "Reset device" removes the remembered password at once
        if (code == 'DEVICE_REVOKED' || code == 'TOKEN_REVOKED' || code == 'APP_ACCESS_OFF') await WfSavedLogin.forget();
        if (code == 'APP_ACCESS_OFF') {   // v10.10 (§27): shown on the sign-in screen
          // Contract (15 Oct): the server's own message when it sends one
          var msg = WfAuth.timekeeperMessage;
          try { msg = ((jsonDecode(r.body) as Map)['message'] ?? msg).toString(); } catch (_) {}
          await prefs.setString(kDeviceSignedOut, jsonEncode({'code': code, 'message': msg}));
        }
        if (code == 'SIGNED_IN_ELSEWHERE' || code == 'DEVICE_REVOKED') {
          unawaited(WfSync.notePhone('signed_out_elsewhere'));   // §30.3
          String msg = code == 'SIGNED_IN_ELSEWHERE'
              ? 'You signed in on another phone, so this phone was signed out.'
              : 'This phone is no longer authorized for your account. Please contact your administrator.';
          try { msg = ((jsonDecode(r.body) as Map)['message'] ?? msg).toString(); } catch (_) {}
          await prefs.setString(kDeviceSignedOut, jsonEncode({'code': code, 'message': msg}));
        }
      }
      if (r.statusCode == 423) await prefs.setBool(kFrozen, true);
      if (r.statusCode == 426) {
        await prefs.setBool(kUpdateRequired, true);
        // 28 Oct: the 426 names the store ({storeUrl, minimumBuild}) — kept for "Update Now"
        try {
          final j = jsonDecode(r.body);
          if (j is Map && j['storeUrl'] is String && (j['storeUrl'] as String).isNotEmpty) {
            await prefs.setString(WfAppVersion.kRequiredStoreUrl, j['storeUrl'] as String);
          }
        } catch (_) {}
        unawaited(WfSync.notePhone('update_required'));   // §30.3
      }
      // D-86: no accepted consent on the server (e.g. a new notice version):
      // the notice is shown again at the next sign-in; queued data waits.
      if (r.statusCode == 409 && errorCode(r) == 'CONSENT_REQUIRED') {
        await WfConsent.markRequired(prefs);   // v10.10 (D-86): recording stops until accepted
        await prefs.setBool('location_consent_given', false);
      }
      // v10.5 (audit 7): the app reacts at once (sign-in screen, consent, freeze, update)
      await WfAuthState.onResponse(r, path, errorCode(r));
    } catch (_) {}
  }

  static String errorCode(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['code'] is String) return j['code'] as String;
    } catch (_) {}
    return '';
  }

  // ── time helpers (Mobile API §3.3) ───────────────────────────────────────

  static String? _tzCache;
  static DateTime? _tzCachedAt;

  /// IANA zone of the phone, e.g. "Asia/Karachi".
  static Future<String> tz() async {
    // v10.10: the zone is re-read every 30 s — a cached zone was sent for hours after the phone
    // moved from Karachi to Dubai
    final c = _tzCache, at = _tzCachedAt;
    if (c != null && at != null && DateTime.now().difference(at).abs() < const Duration(seconds: 30)) return c;
    try {
      final dynamic r = await FlutterTimezone.getLocalTimezone();
      final String s = r is String ? r : (r as dynamic).identifier.toString();
      _tzCache = s;
      _tzCachedAt = DateTime.now();
      // the last zone the app saw: the native TIMEZONE event sends it as oldTz
      try {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getString('wf_last_tz') == null) await prefs.setString('wf_last_tz', s);
      } catch (_) {}
      return s;
    } catch (_) {
      return 'UTC';
    }
  }

  static void resetTz() => _tzCache = null;

  static String utcIso(DateTime d) => d.toUtc().toIso8601String();

  /// v10.6 (audit 2): the exact instant a queued record stored (`at_utc`, UTC ISO), or null for
  /// records saved before 10.6 (their local date / time text is read as before).
  static DateTime? atUtcOf(Map<dynamic, dynamic>? m) {
    final v = m?['at_utc'];
    if (v == null || '$v'.isEmpty) return null;
    final d = DateTime.tryParse('$v');
    return d == null ? null : (d.isUtc ? d : d.toUtc()).toLocal();
  }

  /// The instant to store with a new queued record.
  static String atUtcNow() => DateTime.now().toUtc().toIso8601String();

  static Future<Map<String, dynamic>> stamp([DateTime? local]) async {
    final d = local ?? DateTime.now();
    return {'at': utcIso(d), 'tz': await tz(), 'tzOffsetMin': d.timeZoneOffset.inMinutes};
  }

  /// Parses the many old local date/time formats into a local DateTime.
  static DateTime? parseLocal(String? date, [String? time]) {
    final d = (date ?? '').trim();
    final t = (time ?? '').trim();
    if (d.isEmpty && t.isEmpty) return null;

    // A full timestamp in one field.
    for (final s in [d, t]) {
      if (!s.contains(':') || s.length < 15) continue;
      if (s.length >= 16 && (s.contains('T') || RegExp(r'^\d{4}-\d{2}-\d{2} ').hasMatch(s))) {
        final p = DateTime.tryParse(s.replaceFirst(' ', 'T'));
        if (p != null) return p.isUtc ? p.toLocal() : p;
      }
      for (final f in ['dd-MMM-yyyy HH:mm:ss', 'dd-MMM-yy HH:mm:ss', 'MM/dd/yyyy HH:mm:ss']) {
        try {
          return DateFormat(f, 'en_US').parseLoose(s);
        } catch (_) {}
      }
    }

    DateTime? day;
    for (final f in ['yyyy-MM-dd', 'MM/dd/yyyy', 'dd-MMM-yyyy', 'dd-MMM-yy', 'dd/MM/yyyy']) {
      try {
        day = DateFormat(f, 'en_US').parseStrict(d.length > 11 && f == 'yyyy-MM-dd' ? d.substring(0, 10) : d);
        break;
      } catch (_) {}
    }
    day ??= DateTime.now();

    int h = 0, m = 0, s = 0;
    final tm = RegExp(r'(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AaPp][Mm])?').firstMatch(t);
    if (tm != null) {
      h = int.parse(tm.group(1)!);
      m = int.parse(tm.group(2)!);
      s = int.tryParse(tm.group(3) ?? '0') ?? 0;
      final ap = (tm.group(4) ?? '').toUpperCase();
      if (ap == 'PM' && h != 12) h += 12;
      if (ap == 'AM' && h == 12) h = 0;
    }
    return DateTime(day.year, day.month, day.day, h, m, s);
  }

  /// Stable clientRef: the same old record always gives the same UUID, so
  /// re-sending from the existing offline queues is a harmless duplicate.
  /// v9.5: every client ref is scoped to the employee (`<employee id>|<seed>`), so two employees
  /// can never share one. Before, local attendance ids cut the employee to "00" and EMP-0001 and
  /// EMP-0007 sent the SAME ref for their first clock-in of the day; the server answered
  /// "duplicate" and kept nothing. Records already queued with an old id ("ATD-EMP-00-…") keep
  /// their old ref, so a re-send still matches what the server may already hold.
  /// v10.10 (audit P10): a ref is never made without the employee id. Before, a try made before
  /// WfIds.load() (start-up, a background isolate) got an unscoped ref and a later try a scoped
  /// one — two refs for one record, so the server stored it twice. Now such a try throws
  /// [WfNoIdentity] (a SocketException: callers keep the record queued and try again later).
  static String ref(String seed) {
    if (_legacyAtd.hasMatch(seed)) return const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:$seed');
    final emp = WfIds.employeeId;
    if (emp == null) throw const WfNoIdentity();
    return const Uuid().v5(Uuid.NAMESPACE_URL, 'wf:$emp|$seed');
  }

  static final RegExp _legacyAtd = RegExp(r'ATD-EMP-\d{2}-');

  static String newRef() => const Uuid().v4();

  /// Pure (26 Oct schema audit): a typed amount as the server takes it. "500." -> "500",
  /// ".5" -> "0.5"; null when there is no digit ("" or "."). The typing filter lets both through.
  static String? amountWire(String? s) {
    var t = (s ?? '').trim();
    if (!RegExp(r'\d').hasMatch(t)) return null;
    if (t.endsWith('.')) t = t.substring(0, t.length - 1);
    if (t.startsWith('.')) t = '0$t';
    return t;
  }

  /// v10.10 (Mobile API §3.2, audit P7): an answer that means "keep it and try again later":
  /// no answer (0), 408, 429, 5xx — plus 401 (sign in again, the data is kept), 423 (company
  /// frozen) and 426 (update the app). Any other 4xx is final. Before, 408 was missing everywhere
  /// and a timeout answer deleted the record.
  static bool isLater(int status) =>
      status == 0 || status == 401 || status == 408 || status == 423 || status == 426 || status == 429 || status >= 500;

  /// v10.10 (audit week 1): codes that mean "not now" although the status is a 4xx — the module or
  /// feature is switched off for the company (it may come back), or the employee has not accepted
  /// the current consent notice yet. A queue keeps the record; before, three queues deleted it.
  // Contract (16 Oct, final): only 409 CONSENT_REQUIRED holds among the 4xx codes. A 403 (any
  // code, MODULE_DISABLED / FEATURE_NOT_ENTITLED included) is a final refusal of THAT record.
  static const Set<String> holdCodes = {'CONSENT_REQUIRED', 'PASSWORD_CHANGE_REQUIRED', 'PENDING_WAGER'};   // 26 Oct (1.13.9): Timekeeper leave / termination of a wager still waiting for approval waits too   // prod test (19 Oct): held until the password is changed, never refused

  /// [isLater], plus 409 CONSENT_REQUIRED ([code] = the answer's error code, see [errorCode] /
  /// [codeOf]). A 403 never holds: the record is listed as refused and dropped, and the queue
  /// goes on with the next item (other items / queues are never paused by a 403).
  // Contract (15 Oct): AFTER_SIGN_OUT is final whatever the status — drop, never retry.
  /// 16 Oct (server): an upload over the size limit (413 FILE_TOO_LARGE, also a bare proxy 413).
  static bool isTooLarge(int status, [String code = '']) => status == 413 || code == 'FILE_TOO_LARGE';

  /// Phase 1 (Work-Force A9, 17 Oct): a 403 with one of these codes stops the whole ACCOUNT (the
  /// employee is inactive, app access is off, the company is deactivated) — it is not a refusal of
  /// the record. Records are kept (never "Not accepted"); the phone signs out (WfAuthState).
  static const Set<String> accountStopCodes = {'EMPLOYEE_INACTIVE', 'APP_ACCESS_OFF', 'TENANT_DEACTIVATED'};

  static bool isHold(int status, [String code = '']) =>
      code != 'AFTER_SIGN_OUT' &&
      (status != 403 || accountStopCodes.contains(code)) &&
      (isLater(status) || (status == 403 && accountStopCodes.contains(code)) || (status == 409 && holdCodes.contains(code)));

  /// v10.10 (run 1 S7): one rule for a queue's answer — 'sent' (any 2xx), 'keep' (hold / try
  /// later, see [isHold]) or 'refused' (any other answer: list it in WfRefused and drop it).
  static String outcomeOf(int status, [String body = '']) {
    if (status >= 200 && status < 300) return 'sent';
    if (isHold(status, codeOf(body))) return 'keep';
    return 'refused';
  }

  /// The error code of an answer body ('' when none).
  static String codeOf(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['code'] is String) return j['code'] as String;
    } catch (_) {}
    return '';
  }

  /// The message of an answer body ('' when none).
  static String messageOf(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['message'] != null) return '${j['message']}';
    } catch (_) {}
    return '';
  }

  // ── v10.5 (audit 2): clock-in refs unique per record ─────────────────────
  // Before 10.5 a clock-in's clientRef was ref('in|<id>'); the id's day serial restarts after a
  // sign-out / reinstall, so a second clock-in could get the same ref and be taken as a re-send
  // (silently lost). Clock-ins made from 10.5 on also carry their own date and time. Records made
  // before 10.5 keep their old ref, so the 7-day re-check never re-sends them.
  static const String kRefV2Since = 'wf_ref_v2_since';
  static DateTime? _refV2Since;

  /// 17 Oct (Work-Force: one punch = one clientRef for ever): the seed a clock-in was FIRST sent
  /// with, by '<id>|<date>|<time>'. A sign-out wipe removed [kRefV2Since]; made again later than an
  /// open clock-in, it turned that clock-in's seed into 'in|<id>', the verify missed it and the
  /// re-send was stored as a second (offline) clock-in.
  static const String kInSeedPrefix = 'wf_in_seed_';
  static final Map<String, String> _keptSeeds = {};

  static Future<void> loadRefV2() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();   // the shift service and the screen both send clock-ins
    } catch (_) {}
    var s = prefs.getString(kRefV2Since);
    if (s == null) {
      // never newer than what this isolate already used (records made since then keep their seed)
      s = (_refV2Since ?? DateTime.now()).toIso8601String();
      await prefs.setString(kRefV2Since, s);
    }
    _refV2Since = DateTime.tryParse(s);
    _keptSeeds.clear();
    for (final k in prefs.getKeys()) {
      if (!k.startsWith(kInSeedPrefix)) continue;
      final v = prefs.get(k);
      if (v is String) _keptSeeds[k.substring(kInSeedPrefix.length)] = v;
    }
  }

  /// The seed of a clock-in record (its clientRef = ref(seed); its selfie's = ref('file|selfie_in|seed')).
  /// The seed it was first sent with wins ([rememberClockInSeed]).
  static String clockInSeed(String id, dynamic date, dynamic time) {
    final kept = _keptSeeds['$id|$date|$time'];
    if (kept != null) return kept;
    final at = parseLocal(date?.toString(), time?.toString());
    final since = _refV2Since;
    if (since != null && at != null && !at.isBefore(since)) return 'in|$id|$date|$time';
    return 'in|$id';
  }

  /// Keeps [seed] as the clock-in's seed for good — before its first send, so every retry and the
  /// verify use the same clientRef. A seed already kept is never replaced.
  static Future<void> rememberClockInSeed(String id, dynamic date, dynamic time, String seed) async {
    final key = '$id|$date|$time';
    if (_keptSeeds.containsKey(key)) return;
    _keptSeeds[key] = seed;
    try {
      await (await SharedPreferences.getInstance()).setString('$kInSeedPrefix$key', seed);
    } catch (_) {}
  }

  static int? _i(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString().trim());
  }

  static double? _d(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    final p = double.tryParse(v.toString().trim());
    return (p == null || p.isNaN) ? null : p;
  }

  static Map<String, dynamic> _decodeBody(Object? body) {
    if (body == null) return {};
    if (body is Map) return Map<String, dynamic>.from(body);
    final s = body is List<int> ? utf8.decode(body) : body.toString();
    try {
      final j = jsonDecode(s);
      if (j is Map) return Map<String, dynamic>.from(j);
    } catch (_) {}
    try {
      return Map<String, dynamic>.from(Uri.splitQueryString(s));
    } catch (_) {}
    return {};
  }

  static http.Response _ok(Object body, [int code = 200]) =>
      http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

  // ═══════════════════════════════════════════════════════════════════════════
  // EVENTS  (POST /events, §9)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Pure: splits [items] into batches of at most [maxCount] items and about [maxBytes] of JSON
  /// (an item larger than [maxBytes] goes alone). Order is kept.
  static List<List<Map<String, dynamic>>> splitBySize(List<Map<String, dynamic>> items,
      {int maxCount = 200, int maxBytes = 80000}) {
    final out = <List<Map<String, dynamic>>>[];
    var cur = <Map<String, dynamic>>[];
    var size = 0;
    for (final e in items) {
      final n = utf8.encode(jsonEncode(e)).length + 1;
      if (cur.isNotEmpty && (cur.length >= maxCount || size + n > maxBytes)) {
        out.add(cur);
        cur = <Map<String, dynamic>>[];
        size = 0;
      }
      cur.add(e);
      size += n;
    }
    if (cur.isNotEmpty) out.add(cur);
    return out;
  }

  /// Run 2 (F65): the last Android boot id the native side reported (NET / device facts).
  static const String kLastBootId = 'wf_last_boot_id';

  /// The employee's own actions: recorded when they tapped (verified by the user).
  static const Set<String> userActionTypes = {
    'BREAK_START', 'BREAK_END', 'VISIT_START', 'VISIT_COMPLETE', 'CLOCKIN_CHECK', 'NAVIGATION_SUMMARY',
    'CLOCK_IN_BLOCKED',   // run 2 (F15): source "user" (Work-Force)
  };

  /// Pure (run 2, F54/F65): the envelope fields an event lacks — source / confidence by kind, and
  /// the boot id. Fields the event already has are never replaced.
  static Map<String, dynamic> eventDefaults(Map<String, dynamic> m, String? bootId) {
    final t = '${m['type']}';
    final user = userActionTypes.contains(t);
    return {
      if (m['source'] == null) 'source': user ? 'user' : 'poll',
      if (m['confidence'] == null) 'confidence': user ? 'verified' : 'estimated',
      if (m['bootId'] == null && bootId != null && bootId.isNotEmpty) 'bootId': bootId,
    };
  }

  static const Set<String> wireSources = {'os_callback', 'poll', 'inferred', 'user'};
  static const Set<String> wireConfidences = {'verified', 'estimated', 'unverified'};
  static const Set<String> wireNetStates = {
    'wifi', 'mobile', 'ethernet', 'connected_no_internet', 'internet_off', 'no_signal', 'unstable', 'server_unreachable',
  };
  static const Set<String> wireStrengths = {'strong', 'moderate', 'weak'};
  static const Set<String> wireReasons = {
    'dns', 'tls', 'timeout', '5xx', 'refused', 'captive', 'not_validated', 'airplane', 'data_off', 'wifi_off', 'flapping',
  };
  /// Older / native source names → the server's words (anything else unknown is left off and
  /// [eventDefaults] fills it).
  static const Map<String, String> _sourceAlias = {'app_measured': 'poll', 'measured': 'poll', 'os': 'os_callback'};
  static final RegExp _typeRe = RegExp(r'^[A-Z][A-Z0-9_]{1,40}$');

  /// Pure (21 Oct, 400 VALIDATION_FAILED): makes one /events item fit the server schema in place —
  /// type upper-cased, null top-level fields and `data` left off / made {}, `endedAt` parsed and
  /// sent in the same UTC form as `at` (or left off when it is "null" / not a time), and any
  /// source / confidence / state / strength / reason the server does not know mapped or left off.
  /// Only optional fields are changed; the event itself is always kept.
  static Map<String, dynamic> wireSafeEvent(Map<String, dynamic> m, {bool chainIso = false}) {
    final t = '${m['type'] ?? ''}'.trim().toUpperCase();
    if (_typeRe.hasMatch(t)) m['type'] = t;
    if (m['data'] is! Map) m['data'] = <String, dynamic>{};
    m.removeWhere((_, v) => v == null);
    if (m.containsKey('endedAt')) {
      final d = DateTime.tryParse('${m['endedAt']}');
      if (d == null) {
        m.remove('endedAt');
      } else {
        m['endedAt'] = chainIso ? WfEventChain.jsIso(utcIso(d)) : utcIso(d);
      }
    }
    void only(String k, Set<String> ok, [Map<String, String> alias = const {}]) {
      if (!m.containsKey(k)) return;
      final v = '${m[k]}'.trim().toLowerCase();
      final w = alias[v] ?? v;
      if (ok.contains(w)) {
        m[k] = w;
      } else {
        m.remove(k);
      }
    }
    // 21 Oct (iPhone, 400 events.N.source invalid_value): an unknown source is MAPPED to a valid
    // one (the same rule as [eventDefaults]), never sent as it is
    if (m.containsKey('source')) {
      final v = '${m['source']}'.trim().toLowerCase();
      final w = _sourceAlias[v] ?? v;
      m['source'] = wireSources.contains(w) ? w : (userActionTypes.contains('${m['type']}') ? 'user' : 'poll');
    }
    only('confidence', wireConfidences);
    only('state', wireNetStates);
    only('strength', wireStrengths);
    only('reason', wireReasons);
    final eh = m['evidenceHash'];
    if (eh is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(eh)) m['evidenceHash'] = eh.toLowerCase();
    return m;
  }

  /// Pure (21 Oct): the batch positions a 400 answer's `fields[].path` names ("events.3.endedAt",
  /// "events[3].endedAt", "/events/3/source"), and the paths themselves for the refusal note.
  static ({Set<int> indexes, List<String> paths}) badEventPaths(String body) {
    final idx = <int>{};
    final paths = <String>[];
    try {
      final j = jsonDecode(body);
      final err = j is Map && j['error'] is Map ? j['error'] as Map : j;
      final fields = err is Map ? err['fields'] : null;
      if (fields is List) {
        for (final f in fields) {
          final p = f is Map ? '${f['path'] ?? ''}' : '$f';
          if (p.isEmpty) continue;
          paths.add(p);
          final mt = RegExp(r'^/?events[.\[/](\d+)').firstMatch(p);
          if (mt != null) idx.add(int.parse(mt.group(1)!));
        }
      }
    } catch (_) {}
    return (indexes: idx, paths: paths);
  }

  /// Sends events in the new shape. [events] items: {type, at?(local DateTime),
  /// lat?, lng?, data, seed}.
  static Future<http.Response> sendEvents(List<Map<String, dynamic>> events) async {
    await WfIds.ensure();
    if (events.isEmpty) return _ok({'results': []});   // Work-Force finding #1: nothing to send = nothing posted
    await WfPolicy.ensureLoaded();   // run 2 (F13/F65): the switch is known before the chain is decided
    final prefsB = await SharedPreferences.getInstance();
    final z = await tz();
    final list = <Map<String, dynamic>>[];
    for (final e in events) {
      final DateTime at = (e['at'] as DateTime?) ?? DateTime.now();
      // v10.10 (audit P11): every event names its own seed; a random one would make each retry a
      // new event on the server
      final seed = e['seed'];
      if (seed == null || '$seed'.isEmpty) throw ArgumentError('event ${e['type']} has no seed');
      final m = <String, dynamic>{
        'clientRef': ref('${e['type']}|$seed'),
        'type': e['type'],
        // v10.12 (§9.7): with the chain on, `at` is sent as the server rebuilds it for the hash
        // (UTC, exactly 3 millisecond digits)
        'at': WfPolicy.reliabilityV1 ? WfEventChain.jsIso(utcIso(at)) : utcIso(at),
        'tz': z,
        'data': e['data'] ?? <String, dynamic>{},
      };
      // §28: trusted time goes on the event item (breaks, visits … put it in data)
      // (a copy: liftToItem returns the same map when there is no evidence — clearing it emptied
      // every such event, {"events":[{}]}, refused 400 and dropped; Work-Force finding #1)
      final lifted = Map<String, dynamic>.of(WfEvidence.liftToItem(m));
      m
        ..clear()
        ..addAll(lifted);
      final lat = _d(e['lat']), lng = _d(e['lng']);
      if (lat != null && lng != null && !(lat == 0 && lng == 0)) {
        m['lat'] = lat;
        m['lng'] = lng;
        // Work-Force Dev (30 Oct): how old that fix was (breaks; ignored before server 1.24.5)
        // Build 97 (Work-Force Dev, 23 Nov): a fresh fix goes as 0 (1.37 stores 0; absent = unknown)
        final age = _i(e['locationAgeS']);
        if (age != null && age >= 0) m['locationAgeS'] = age;
        // Build 97 (Work-Force Dev contract note, 23 Nov, MOBILE_API §9.2): the fix's accuracy as its
        // own field on break events, as on clock-in and points (1.37.0 drops unknown keys; the next
        // release reads it first, else the signed evidence's "accuracy")
        final acc = _d(e['accuracy']);
        if (WfEvidence.punchTypes.contains(m['type']) && acc != null && acc > 0) m['accuracyM'] = acc;
      }
      // Work-Force #5: a break start / end is a punch — `evidence` is the signed punch text,
      // `evidenceHash` its SHA-256, the trusted time is in `timeEvidence` (liftToItem)
      if (WfEvidence.punchTypes.contains(m['type'])) {
        final te = m['timeEvidence'];
        m.addAll(await WfEvidence.punch(
          clientRef: '${m['clientRef']}',
          atUtc: '${m['at']}',
          lat: m['lat'] as double?,
          lng: m['lng'] as double?,
          accuracy: _d(e['accuracy']),
          mock: e['mock'] is bool ? e['mock'] as bool : null,
          timeEvidence: te is Map ? Map<String, dynamic>.from(te) : null,
        ));
      }
      // v10.12 (P1 send): the agreed envelope fields (§9.4: seq, bootId, elapsedMs, source,
      // confidence, endedAt, timeEvidence, NET_STATE's state/strength/reason/snapshot). Only
      // WfReliability passes `envelope` (reliabilityV1 on); every other event is unchanged.
      final env = e['envelope'];
      if (env is Map) {
        for (final x in env.entries) {
          if (!const {'clientRef', 'type', 'at', 'tz', 'data'}.contains(x.key)) m['${x.key}'] = x.value;
        }
      }
      // Run 2 (F54/F65): the older event senders put no source / confidence / bootId on the
      // envelope, so the timeline called this build's events "older app version, no source".
      // 21 Oct (400 VALIDATION_FAILED, a whole batch dropped): the envelope is made wire-safe in
      // one place before the defaults and the chain hash (endedAt "null", source app_measured …)
      wireSafeEvent(m, chainIso: WfPolicy.reliabilityV1);
      if (WfPolicy.reliabilityV1) m.addAll(eventDefaults(m, prefsB.getString(kLastBootId)));
      list.add(m);
    }
    // Work-Force finding #1: the server needs 1–200 events; an empty batch was posted every
    // minute and refused (400). Nothing to send = nothing posted.
    if (list.isEmpty) return _ok({'results': []});
    // v10.12 (§9.7): every event is linked to the one before it on this install. Run 2 (F50): the
    // links are kept only when the server took the batch — a failed send gives its seq back.
    final r = WfPolicy.reliabilityV1
        ? await WfEventChain.linkAndSend<http.Response>(
            list, () => post('/events', {'events': list}), (r) => r.statusCode >= 200 && r.statusCode < 300)
        : await post('/events', {'events': list});
    if (r.statusCode == 200) await _noteEventReceipts(list, r.body);
    return r;
  }

  /// §30.1: an event the server answered `refused` is listed as not accepted (it leaves the queue
  /// with the batch; `stored` / `duplicate` need nothing more).
  static Future<void> _noteEventReceipts(List<Map<String, dynamic>> sent, String body) async {
    try {
      final results = (jsonDecode(body) as Map)['results'];
      if (results is! List) return;
      for (var i = 0; i < results.length && i < sent.length; i++) {
        if (WfSync.eventStatus(results[i]) != 'refused') continue;
        final x = results[i] as Map;
        await WfRefused.add(stream: 'Phone events', what: '${sent[i]['type']}', status: 200,
            code: '${x['code'] ?? ''}',
            // owner (19 Oct, errors): only plain server words are kept for the screen
            message: WfErrors.safeText('${x['message'] ?? ''}') ? '${x['message']}' : 'not accepted by the server');
      }
    } catch (_) {}
  }

  /// Drop-in for `http.post(url, headers:, body:)` at the old event call
  /// sites: reads the OLD body and sends the matching NEW event(s).
  static Future<http.Response> eventPost(String type, Uri url,
      {Map<String, String>? headers, Object? body, Encoding? encoding}) async {
    final legacy = _decodeBody(body);
    // v10.5 (audit MEDIUM): the event's own fields make its clientRef — never the time it was
    // SENT (synced_time changed on every retry, so a re-send after a lost answer was a new event)
    final seed = jsonEncode(Map<String, dynamic>.from(legacy)..removeWhere((k, _) => const {'synced_time', 'posted', 'sync_attempts'}.contains(k)));
    final events = await _mapLegacyEvent(type, legacy, seed);
    // v10.10 (§9.2): a STATE is sent only when it changes (DEV_OPTIONS came 13× in 40 min on a
    // test phone, unchanged). The last state sent is kept per type; sign-out clears prefs, so the
    // first state after a sign-in is always sent.
    // Run 1 (Work-Force #4): DEV_OPTIONS still came at every app start. Two checks run at start
    // (home screen + pre-clock-in) and both read "not sent yet" before either answer was saved;
    // the state is now claimed in memory before sending, and any 2xx counts as sent.
    final prefsS = await SharedPreferences.getInstance();
    final changed = <Map<String, dynamic>>[];
    final claimed = <String>[];
    for (final e in events) {
      final t = '${e['type']}';
      if (_stateTypes.contains(t)) {
        final k = _stateKey(e), v = jsonEncode(e['data']);
        if (!stateChanged(prefsS.getString(k), _stateClaims[k], v)) continue;
        _stateClaims[k] = v;
        claimed.add(k);
      }
      changed.add(e);
    }
    if (changed.isEmpty) return _ok({'results': []});
    events
      ..clear()
      ..addAll(changed);
    // v10.6 (audit 2): a queued record carries the exact instant it was made (`at_utc`)
    final exact = atUtcOf(legacy);
    if (exact != null) {
      for (final e in events) { e['at'] = exact; }
    }
    http.Response r;
    try {
      r = await sendEvents(events);
    } catch (_) {
      for (final k in claimed) { _stateClaims.remove(k); }
      rethrow;
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      for (final e in events) {
        final t = '${e['type']}';
        if (_stateTypes.contains(t)) await prefsS.setString(_stateKey(e), jsonEncode(e['data']));
      }
    } else {
      for (final k in claimed) { _stateClaims.remove(k); }   // not sent: the next check sends it
    }
    return r;
  }

  /// States being sent or sent in this run of the app (key → data JSON).
  static final Map<String, String> _stateClaims = {};

  /// Pure (§9.2): a state is sent only when it differs from the one last sent ([saved]) and from
  /// one being sent right now ([claimed]).
  static bool stateChanged(String? saved, String? claimed, String now) =>
      (claimed ?? saved) != now;

  // ── v10.10 (audit week 1): events that used to be sent only when online ────
  // GPS_FRAUD, APP_UPDATE and TIME_DIFF were posted once; without internet they were lost. They
  // now carry the instant they were made (at_utc) and wait in [kEventQueue] until they are sent.
  static const String kEventQueue = 'wf_event_queue';
  static const int _eventQueueCap = 500;

  /// Sends one legacy-shaped event now, or keeps it for later (no internet, server busy,
  /// module off). A refusal for good is listed in WfRefused.
  static Future<void> eventPostQueued(String type, Map<String, dynamic> body) async {
    // v10.10 (D-86): nothing is recorded while the consent notice is not accepted
    final prefs = await SharedPreferences.getInstance();
    if (!WfConsent.allowed(prefs)) return;
    final b = Map<String, dynamic>.of(body);
    b['at_utc'] ??= atUtcNow();
    if (!await _sendQueuedEvent(type, b)) await _keepEvent(type, b);
  }

  /// true = done (sent or refused for good), false = keep it.
  static Future<bool> _sendQueuedEvent(String type, Map<String, dynamic> b) async {
    try {
      final r = await eventPost(type, Uri.parse('$base/events'), body: jsonEncode(b)).timeout(const Duration(seconds: 15));
      if (r.statusCode >= 200 && r.statusCode < 300) {
        if (type == 'UI_STUCK') await _uiStuckResult(r.body);
        return true;
      }
      if (isHold(r.statusCode, codeOf(r.body))) return false;
      await WfRefused.add(stream: 'Phone events', what: type, status: r.statusCode, code: codeOf(r.body), message: messageOf(r.body));
      if (type == 'UI_STUCK') unawaited(WfUiStuck.refusedForGood());   // stop until the config changes
      return true;
    } catch (_) {
      return false;   // no internet / timeout
    }
  }

  /// §28: the per-event answer to UI_STUCK. UI_STUCK_OFF → stop until the config changes;
  /// TOO_SOON → dropped quietly (one per screen every 5 min); SCREEN_REQUIRED → our bug, listed.
  static Future<void> _uiStuckResult(String body) async {
    final code = uiStuckResultCode(body);
    if (code == 'UI_STUCK_OFF') {
      await WfUiStuck.refusedForGood();
    } else if (code == 'SCREEN_REQUIRED') {
      debugPrint('⚠️ [UiStuck] server says SCREEN_REQUIRED');
      await WfRefused.add(stream: 'Phone events', what: 'UI_STUCK', status: 200, code: code, message: 'screen missing');
    }
  }

  /// Pure: the code of the first refused result in a /events answer ('' when all ok).
  static String uiStuckResultCode(String body) {
    try {
      final j = jsonDecode(body);
      final results = j is Map ? j['results'] : null;
      if (results is List) {
        for (final x in results) {
          if (x is Map && x['ok'] == false) return '${x['code'] ?? (x['error'] is Map ? (x['error'] as Map)['code'] : '') ?? ''}';
        }
      }
    } catch (_) {}
    return '';
  }

  static Future<void> _keepEvent(String type, Map<String, dynamic> b) async {
    // sync audit (20 Oct, risk 1): under the shared queue lock (the other isolate's add was lost)
    var over = 0;
    await WfQueueLock.edit(kEventQueue, (l) {
      l.add(jsonEncode({'type': type, 'body': b}));
      over = WfDropped.over(l.length, _eventQueueCap);
      return l.length > _eventQueueCap ? l.sublist(l.length - _eventQueueCap) : l;
    });
    await WfDropped.note('events', over);   // Phase 1 (E6): never silent
  }

  static bool _eventQueueBusy = false;

  /// Sends the kept events in order; stops at the first one that must wait.
  static Future<void> drainEventQueue() async {
    if (_eventQueueBusy) return;
    _eventQueueBusy = true;
    try {
      while (true) {
        final l = await WfQueueLock.read(kEventQueue);
        if (l.isEmpty) break;
        Map<String, dynamic> e;
        try { e = Map<String, dynamic>.from(jsonDecode(l.first) as Map); } catch (_) { e = const {}; }
        if (e.isNotEmpty && !await _sendQueuedEvent('${e['type']}', Map<String, dynamic>.from(e['body'] as Map? ?? {}))) break;
        // audit (20 Oct): only the event just sent leaves — a full queue trimmed while it was being
        // sent has another (unsent) event first, which was removed instead
        await WfQueueLock.edit(kEventQueue, (now) => afterSent(now, l.first));
      }
    } catch (e) {
      debugPrint('⚠️ [WfApi] event queue: $e');
    } finally {
      _eventQueueBusy = false;
    }
  }

  /// Pure: the kept event queue [now] after [sent] (the item read first) was sent or refused.
  static List<String> afterSent(List<String> now, String sent) {
    final i = now.indexOf(sent);
    return i < 0 ? now : ([...now]..removeAt(i));
  }

  /// Event types that describe a state (sent on change only, §9.2).
  // Contract (15 Oct): ROOT / EMULATOR / CLONE are states too (sent on change only)
  static const Set<String> _stateTypes = {'DEV_OPTIONS', 'BATTERY_MODE', 'AUTO_TIME', 'TIMEZONE', 'ROOT', 'EMULATOR', 'CLONE'};

  /// The "last state sent" key: per type, and per kind for AUTO_TIME (time vs zone are two states).
  static String _stateKey(Map<String, dynamic> e) {
    final d = e['data'];
    final kind = d is Map && d['kind'] != null ? '_${d['kind']}' : '';
    return 'wf_last_state_${e['type']}$kind';
  }

  static Future<List<Map<String, dynamic>>> _mapLegacyEvent(
      String type, Map<String, dynamic> b, String seed) async {
    // v10.10: the exact instant saved with the record wins over its local wall-clock text — a
    // local time written before a time-zone change was read in the new zone (12.5 h off).
    final savedAt = atUtcOf(b);
    DateTime? at(List<String> keys) {
      if (savedAt != null) return savedAt;
      for (final k in keys) {
        final v = b[k];
        if (v != null && v.toString().trim().isNotEmpty) {
          final p = parseLocal(v.toString());
          if (p != null) return p;
        }
      }
      return null;
    }

    Map<String, dynamic> ev(String t, Map<String, dynamic> data,
        {DateTime? when, dynamic lat, dynamic lng}) =>
        {'type': t, 'data': data, 'at': when, 'lat': lat, 'lng': lng, 'seed': seed};

    switch (type) {
      case 'PROCESS_EXIT':
        final ms = int.tryParse((b['died_at_epoch_ms'] ?? '').toString());
        final died = ms != null ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
        return [
          ev('PROCESS_EXIT', {
            'classification': b['classification'] ?? 'OTHER',
            'reason': (b['reason_text'] ?? b['description'] ?? '').toString(),
            'diedAt': died != null ? utcIso(died) : null,
          }, when: died)
        ];

      case 'GPS_FRAUD':
        return [
          ev('GPS_FRAUD', {
            'level': (b['fraud_level'] ?? 'CLEAN').toString(),
            // field test (Work-Force): -1 = not known → left out, not sent as a number
            if (b['satellites_used'] is num && (b['satellites_used'] as num) >= 0) 'satellites': b['satellites_used'],
            'accuracyM': _d(b['accuracy_meters']) ?? 0,
          }, when: at(['timestamp']))
        ];

      case 'AUTO_TIME':
        final pt = at(['phone_time']) ?? DateTime.now();
        // v10.10 (Work-Force): automatic time ZONE as its own state {enabled, kind:'zone'}
        if (b['kind'] == 'zone') {
          return [ev('AUTO_TIME', {
            'enabled': (b['auto_time_enabled'] ?? '').toString().toUpperCase() == 'YES',
            'kind': 'zone',
          }, when: pt)];
        }
        return [
          ev('AUTO_TIME', {
            'enabled': (b['auto_time_enabled'] ?? '').toString().toUpperCase() == 'YES',
            'phoneTime': utcIso(pt),
          }, when: pt)
        ];

      case 'BATTERY_MODE':
        final raw = (b['battery_mode'] ?? '').toString().toLowerCase();
        final mode = raw.contains('unrestrict')
            ? 'unrestricted'
            : raw.contains('restrict')
            ? 'restricted'
            : raw.contains('optim')
            ? 'optimized'
            : raw;
        return [ev('BATTERY_MODE', {'mode': mode}, when: at(['event_time']))];

      case 'TIME_DIFF':
        final phone = at(['mobile_timestamp']) ?? DateTime.now();
        final server = at(['server_timestamp']);
        return [
          ev('TIME_DIFF', {
            'phoneTime': utcIso(phone),
            'diffSeconds': server == null ? 0 : phone.difference(server).inSeconds,
          }, when: phone)
        ];

      case 'TIMEZONE':
        final offset = (b['device_timezone'] ?? '').toString();
        int offsetMin = DateTime.now().timeZoneOffset.inMinutes;
        final m = RegExp(r'([+-])(\d{2}):?(\d{2})').firstMatch(offset);
        if (m != null) {
          offsetMin = (int.parse(m.group(2)!) * 60 + int.parse(m.group(3)!)) * (m.group(1) == '-' ? -1 : 1);
        }
        return [
          ev('TIMEZONE', {
            'tz': await tz(),
            'offsetMin': offsetMin,
            'allowed': (b['timezone_status'] ?? 'ok').toString() == 'ok',
          }, when: at(['timestamp']))
        ];

      case 'CLOCKIN_CHECK':
        return [
          ev('CLOCKIN_CHECK', {
            'check': (b['check_id'] ?? b['check_title'] ?? '').toString(),
            'status': (b['status'] ?? '').toString().toUpperCase(),
            'detail': (b['detail'] ?? '').toString(),
          }, when: at(['device_time']), lat: b['lat'], lng: b['lng'])
        ];

      case 'DEV_OPTIONS':
        return [
          ev('DEV_OPTIONS', {'on': (b['developer_opions'] ?? b['developer_options'] ?? '').toString() == 'on'},
              when: at(['timestamp']))
        ];

      case 'ROOT':
      case 'EMULATOR':
      case 'CLONE':   // Contract (15 Oct): {detected, signals} — at_utc stays out of the state
        return [
          ev(type, {
            'detected': b['detected'] == true,
            'signals': [for (final x in (b['signals'] as List? ?? const [])) '$x'],
          }, when: atUtcOf(b))
        ];

      case 'CRASH':
        return [
          ev('CRASH', {
            'kind': (b['error_type'] ?? '').toString(),
            'message': (b['error_message'] ?? '').toString(),
            'stack': (b['stack_trace'] ?? '').toString(),
            if ((b['details'] ?? '').toString().isNotEmpty) 'details': b['details'].toString(),
            'screen': (b['screen_name'] ?? '').toString(),
            'appVersion': (b['app_version'] ?? '').toString(),
            'build': (b['app_build'] ?? '').toString(),
          }, when: at(['crash_time']))
        ];

      case 'APP_UPDATE':
      case 'APP_UPDATED':
        // Audit 2 (16 Oct): the server's catalog name is APP_UPDATED (APP_UPDATE was never acted on)
        return [
          ev('APP_UPDATED', {
            'action': (b['update_action'] ?? '').toString().toUpperCase() == 'YES' ? 'update_now' : 'later'
          }, when: at(['action_date']))
        ];

      case 'DEVICE_INFO':
        // v10.10 (audit C1): the phone's own model and Android version (both were always null, so
        // the server could not judge phone health or the Android version)
        String? model, osVersion;
        try {
          if (Platform.isAndroid) {
            final a = await DeviceInfoPlugin().androidInfo;
            model = '${a.manufacturer} ${a.model}'.trim();
            osVersion = 'Android ${a.version.release} (SDK ${a.version.sdkInt})';
          } else if (Platform.isIOS) {
            final i = await DeviceInfoPlugin().iosInfo;
            model = i.utsname.machine;
            osVersion = 'iOS ${i.systemVersion}';
          }
        } catch (_) {}
        return [
          ev('DEVICE_INFO', {
            'appVersion': b['app_version'],
            'appBuild': int.tryParse((b['build_number'] ?? '').toString()),
            'model': model,
            'osVersion': osVersion,
            'storageFreeGb': _d(b['free_storage_gb']),
            'ramFreeGb': _d(b['free_ram_gb']),
          }, when: at(['sync_datetime']))
        ];

      case 'POWER_OFF':
        final t = at(['event_time']);
        return [
          ev('POWER_OFF', {'shutdownAt': t != null ? utcIso(t) : null}, when: t),
        ];

      case 'SYNC_REPORT':
        final sr = Map<String, dynamic>.from(b)
          ..remove('emp_id')
          ..remove('emp_name')
          ..remove('company_code');
        return [ev('SYNC_REPORT', sr, when: at(['sync_time']))];

      case 'FAKE_GPS':
        return [
          ev('FAKE_GPS', {
            'realLat': _d(b['real_latitude']),
            'realLng': _d(b['real_longitude']),
            'fakeLat': _d(b['fake_latitude']),
            'fakeLng': _d(b['fake_longitude']),
            'distanceKm': _d(b['distance_km']),
          }, when: at(['detected_at']), lat: b['real_latitude'], lng: b['real_longitude'])
        ];

      case 'GEOFENCE':
        final name = (b['location_name'] ?? '').toString();
        final loc = await WfConfig.locationByName(name);
        final isIn = (b['event_type'] ?? '').toString().toLowerCase() == 'in';
        return [
          ev(isIn ? 'GEOFENCE_ENTER' : 'GEOFENCE_EXIT', {
            'locationId': loc?['id'],
            'versionNo': loc?['versionNo'],
          }, when: parseLocal(b['violation_date']?.toString(), (isIn ? b['in_time'] : b['out_time'])?.toString()))
        ];

      case 'NAVIGATION_SUMMARY':
        final data = <String, dynamic>{};
        b.forEach((k, v) {
          if (k == 'emp_id' || k == 'emp_name' || k == 'company_code') return;
          final parts = k.split('_');
          final camel = parts.first +
              parts.skip(1).map((p) => p.isEmpty ? '' : p[0].toUpperCase() + p.substring(1)).join();
          data[camel] = v;
        });
        return [ev('NAVIGATION_SUMMARY', data)];

      case 'VISIT_START':
        return [
          ev('VISIT_START', {'visitId': (b['schedule_no'] ?? '').toString()},
              when: at(['start_action_time']))
        ];

      case 'VISIT_COMPLETE':
        return [
          ev('VISIT_COMPLETE', {'visitId': (b['schedule_no'] ?? '').toString()},
              when: at(['complete_action_time']))
        ];

      case 'BREAK_START':
        return [
          ev('BREAK_START', {
            'breakType': (b['break_type'] ?? 'short').toString().toLowerCase(),
            'name': (b['break_type'] ?? 'Break').toString(),
          }, when: at(['start_timestamp']), lat: b['lat'], lng: b['lng'])
        ];

      case 'BREAK_LOG': // old long-break log: one row with start and end
        final day = (b['break_date'] ?? '').toString();
        final st = parseLocal(day, b['start_time']?.toString());
        final en = parseLocal(day, b['end_time']?.toString());
        return [
          ev('BREAK_START', {'breakType': 'lunch', 'name': 'Break'},
              when: st, lat: b['start_lat'], lng: b['start_lng']),
          if ((b['end_time'] ?? '').toString().isNotEmpty && !(b['end_time'].toString().endsWith('00:00:00')))
            ev('BREAK_END', {'selfieFileId': null}, when: en, lat: b['end_lat'], lng: b['end_lng']),
        ];
      case 'APP_SESSION': // v10.10 (§9.2): one foreground stretch of our app ("Time on app")
        return [
          ev('APP_SESSION', {
            'seconds': b['seconds'],
            'startedAt': b['startedAt'],
            'endedAt': b['endedAt'],
          }, when: DateTime.tryParse('${b['endedAt'] ?? ''}'))
        ];
      case 'NOTIFICATION_SHOWN': // field test (F81): the same data the native logger sends
        return [ev('NOTIFICATION_SHOWN', {'title': '${b['title'] ?? ''}'}, when: atUtcOf(b))];
      case 'CLOCK_IN_BLOCKED': // run 2 (F15, §9.7): a clock-in the app itself stopped (record only)
        return [
          ev('CLOCK_IN_BLOCKED', {
            for (final k in const ['reason', 'distanceM', 'siteId', 'message', 'accuracyM'])
              if (b[k] != null) k: b[k],
          }, when: atUtcOf(b), lat: b['lat'], lng: b['lng'])
        ];
      case 'UI_STUCK': // v10.10 (owner point 11): taps that got no answer (WfUiStuck)
        return [
          ev('UI_STUCK', {
            for (final k in const ['screen', 'screenKey', 'taps', 'seconds', 'lastAction', 'appVersion', 'online', 'screenshotFileId'])
              if (b[k] != null) k: b[k],
          }, when: atUtcOf(b))
        ];
    }
    // Unknown types are stored and ignored by the server (§9.2).
    return [ev(type, Map<String, dynamic>.from(b))];
  }

  /// Short break end: selfie through /files, then BREAK_END.
  static Future<http.Response> breakEnd({
    required String breakType,
    required String startTimestamp,
    required String endTimestamp,
    required double endLat,
    required double endLng,
    required Uint8List selfie,
  }) async {
    final seed = 'break_end|$breakType|$startTimestamp|$endTimestamp';
    final end = parseLocal(endTimestamp) ?? DateTime.now();
    String? fileId;
    if (selfie.isNotEmpty) {
      fileId = await uploadFile(selfie, kind: 'selfie_break', seed: seed, at: end, lat: endLat, lng: endLng);
    }
    return sendEvents([
      {
        'type': 'BREAK_END',
        'at': end,
        'lat': endLat,
        'lng': endLng,
        'seed': seed,
        'data': {'selfieFileId': fileId},
      }
    ]);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // FILES  (POST /files, §7.4)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Uploads a JPEG. Returns the fileId (null only when a 2xx reply carries none).
  /// Audit 2 (16 Oct): the server has no STORAGE_FULL code; every refusal is a WfApiError.
  /// Throws SocketException when offline so callers keep their queue.
  static Future<String?> uploadFile(Uint8List bytes,
      {required String kind, required String seed, DateTime? at, double? lat, double? lng}) async {
    await WfIds.ensure();
    if (WfOutbox.capturing) {   // v9.4: kept for the send-only sender (placeholder file id)
      return WfOutbox.captureFile(bytes, {
        'kind': kind, 'clientRef': ref('file|$kind|$seed'), 'at': utcIso(at ?? DateTime.now()),
        if (lat != null && lng != null && !(lat == 0 && lng == 0)) 'lat': lat.toString(),
        if (lat != null && lng != null && !(lat == 0 && lng == 0)) 'lng': lng.toString(),
      }, '$kind.jpg');
    }
    // Work-Force finding #2: no upload while consent is outstanding (callers keep their queue)
    if (await consentPending()) throw const SocketException('consent required');
    final h = await WfAuth.headers();
    h.remove('Content-Type');
    final req = http.MultipartRequest('POST', Uri.parse('$base/files'))
      ..headers.addAll(h)
      ..fields['kind'] = kind
      ..fields['clientRef'] = ref('file|$kind|$seed')
      ..fields['at'] = utcIso(at ?? DateTime.now());
    if (lat != null && lng != null && !(lat == 0 && lng == 0)) {
      req.fields['lat'] = lat.toString();
      req.fields['lng'] = lng.toString();
    }
    req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: '$kind.jpg'));
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 60))).timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw const SocketException('timeout');
    } on HandshakeException catch (e) {
      throw SocketException('ssl: $e');          // v10.5: like every other call (kept queued)
    } on http.ClientException catch (e) {
      throw SocketException(e.message);
    }
    await _afterResponse(r, '/files');
    if (r.statusCode == 200 || r.statusCode == 201) {
      final j = jsonDecode(r.body);
      return (j is Map ? j['fileId'] : null)?.toString();
    }
    // v10.5 (audit 13): the server's status and code, so callers can tell "later" from "never"
    // 16 Oct (server): 413 FILE_TOO_LARGE (fields[0].path 'file') in plain words — a queue refuses
    // the record (4xx, not "later"), it is never retried forever
    if (isTooLarge(r.statusCode, errorCode(r))) throw const WfApiError(413, 'FILE_TOO_LARGE', 'The file is too large', field: 'file');
    String msg = 'Upload refused (${r.statusCode})';
    String? errRef;
    try {
      final j = jsonDecode(r.body) as Map;
      msg = '${j['message'] ?? msg}';
      errRef = WfErrors.referenceIn(j);
    } catch (_) {}
    throw WfApiError(r.statusCode, errorCode(r), msg, fromServer: true, referenceId: errRef);
  }

  /// Contract (15 Oct): pref key prefix → the clientRef of the clock-out with that attendance id.
  static const String kOutRefPrefix = 'wf_out_ref_';

  /// Build 97: an automatic clock-out's last good fix, frozen when its record was made (raw
  /// wf_last_fix JSON, per clock-in id) — WfNativeClockOut keeps it, the sender reads it first.
  static const String kOutFixPrefix = 'wf_out_fix_';

  /// Build 97 (A16 23 Nov): the last known place sent with an automatic clock-out that had no fix of
  /// its own — the sync list showed "No location" for it while the server had the place.
  static const String kOutSentFix = 'wf_out_sent_fix';

  /// Pure (build 97): [m] with [id] → "lat,lng", keeping the [max] newest.
  static Map<String, String> withSentFix(Map<String, String> m, String id, double lat, double lng, {int max = 60}) {
    final out = Map<String, String>.of(m)..remove(id);
    out[id] = '${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}';
    while (out.length > max) {
      out.remove(out.keys.first);
    }
    return out;
  }

  /// Selfie after automatic clock-out (old selfiepost/post multipart fields).
  /// Contract (15 Oct): POST /files kind selfie_post_shift, then POST /attendance/selfie with the
  /// auto clock-out's clientRef. Only when that clientRef is not known (an old queued record) the
  /// former POST_SHIFT_SELFIE event is sent instead.
  static Future<http.Response> postShiftSelfie(Uint8List bytes, Map<String, String> fields) async {
    final captured = atUtcOf(fields) ?? parseLocal(fields['captured_at']) ?? DateTime.now();   // v10.6 (audit 2)
    final lat = _d(fields['latitude']), lng = _d(fields['longitude']);
    final seed = 'post_shift|${fields['captured_at']}|${fields['attendance_out_id']}';
    try {
      final fileId = await uploadFile(bytes,
          kind: 'selfie_post_shift', seed: seed, at: captured, lat: lat, lng: lng);
      final prefs = await SharedPreferences.getInstance();
      final outId = (fields['attendance_out_id'] ?? '').trim();
      final outRef = outId.isEmpty ? null : prefs.getString('$kOutRefPrefix$outId');
      if (outRef != null && outRef.isNotEmpty && fileId != null) {
        return await post('/attendance/selfie', {
          'clientRef': outRef,
          'selfieFileId': fileId,
          'at': utcIso(captured),
          'kind': 'selfie_post_shift',
        });
      }
      return await sendEvents([
        {
          'type': 'POST_SHIFT_SELFIE',
          'at': captured,
          'lat': lat,
          'lng': lng,
          'seed': seed,
          // v10.5 (audit 16): the session just closed by the automatic clock-out
          'data': {'sessionId': prefs.getString(kSessionId) ?? prefs.getString(kLastSessionId), 'selfieFileId': fileId},
        }
      ]);
    } on WfApiError catch (e) {
      // v10.5: 5xx / 423 / 429 → retry later (503); other refusals are final (their status)
      final later = isHold(e.status, e.code);
      return http.Response(jsonEncode({'code': e.code, 'message': e.message}), later ? 503 : e.status);
    }
  }

  /// Presence-check selfie (old presencecheckpost/selfie).
  static Future<http.Response> postPresenceSelfie(
      Uint8List bytes, double lat, double lng, String capturedAt, {String? atUtc}) async {
    // v10.6 (audit 2): the stored instant first (rows from before 10.6: the local text)
    final captured = atUtcOf({'at_utc': atUtc}) ?? parseLocal(capturedAt) ?? DateTime.now();
    final seed = 'presence|$capturedAt';
    // v10.5 (audit 17): the real time the check was asked (before: the capture time twice)
    final prefs = await SharedPreferences.getInstance();
    Map sched = {};
    try { sched = jsonDecode(prefs.getString(kPresenceScheduled) ?? '{}') as Map; } catch (_) {}
    final scheduled = DateTime.tryParse('${sched[capturedAt] ?? ''}') ?? captured;
    final hasFix = !(lat.abs() < 0.001 && lng.abs() < 0.001);   // never 0,0
    try {
      final fileId = await uploadFile(bytes,
          kind: 'selfie_presence', seed: seed, at: captured, lat: lat, lng: lng);
      final r = await sendEvents([
        {
          'type': 'PRESENCE_CHECK',
          'at': captured,
          'lat': hasFix ? lat : null,
          'lng': hasFix ? lng : null,
          'seed': seed,
          'data': {
            'scheduledAt': utcIso(scheduled),
            'respondedAt': utcIso(captured),
            'selfieFileId': fileId,
          },
        }
      ]);
      if (r.statusCode == 200) {
        sched.remove(capturedAt);
        await prefs.setString(kPresenceScheduled, jsonEncode(sched));
      }
      return r;
    } on WfApiError catch (e) {
      // v10.5: 5xx / 423 / 429 → retry later (503); other refusals are final (their status)
      final later = isHold(e.status, e.code);
      return http.Response(jsonEncode({'code': e.code, 'message': e.message}), later ? 503 : e.status);
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ATTENDANCE  (§7.1, §7.2)
  // ═══════════════════════════════════════════════════════════════════════════

  static Future<int?> _battery() async {
    try {
      return await Battery().batteryLevel;
    } catch (_) {
      return null;
    }
  }

  /// 28 Oct (§9, parity audit): charging now — null when the phone cannot tell.
  static Future<bool?> _powerSave() async {
    try {
      return await Battery().isInBatterySaveMode;
    } catch (_) {
      return null;
    }
  }

  /// Build 94: true only when neither battery optimisation nor background restriction holds the app
  /// back; false when either does; null when neither could be read (iPhone, old builds).
  static bool? backgroundAllowedOf(bool? batteryOptimised, bool? backgroundRestricted) {
    if (batteryOptimised == true || backgroundRestricted == true) return false;
    if (batteryOptimised == null && backgroundRestricted == null) return null;
    return true;
  }

  static Future<bool?> _charging() async {
    try {
      final s = await Battery().batteryState;
      return s == BatteryState.charging || s == BatteryState.full ? true : (s == BatteryState.discharging ? false : null);
    } catch (_) {
      return null;
    }
  }

  /// Pure (28 Oct, §9): the accuracy of the saved last fix when it is the position sent.
  static double? fixAccuracy(String? lastFixJson, double lat, double lng) {
    try {
      final j = jsonDecode(lastFixJson ?? '') as Map;
      if ((j['lat'] as num).toDouble() != lat || (j['lng'] as num).toDouble() != lng) return null;
      final a = (j['acc'] as num?)?.toDouble();
      return a != null && a > 0 ? a : null;
    } catch (_) {
      return null;
    }
  }

  /// Old clock-in payload → POST /files (selfie) + POST /attendance/clock-in.
  /// A successful answer is returned with an empty body so the old
  /// classifier reads it as success; the sessionId is saved in prefs.
  static Future<http.Response> clockInFromLegacy(Map<String, dynamic> p) async {
    await WfIds.ensure();
    await _freshPrefs();   // build 97: as the clock-out
    final id = (p['attendance_in_id'] ?? '').toString();
    // v10.6 (audit 2): the stored instant first; older rows: their local date / time text
    final when = atUtcOf(p) ?? parseLocal(p['attendance_in_date']?.toString(), p['attendance_in_time']?.toString()) ??
        DateTime.now();
    final lat = _d(p['lat_in']), lng = _d(p['lng_in']);

    await loadRefV2();
    final seed = clockInSeed(id, p['attendance_in_date'], p['attendance_in_time']);
    await rememberClockInSeed(id, p['attendance_in_date'], p['attendance_in_time'], seed);
    String? fileId;
    final b64 = (p['profile'] ?? '').toString();
    if (b64.isNotEmpty) {
      try {
        fileId = await uploadFile(base64Decode(b64),
            kind: 'selfie_in', seed: seed, at: when, lat: lat, lng: lng);
      } on WfApiError catch (e) {
        // v10.5: server busy → the clock-in waits in the queue with its selfie; refused → sent without
        if (isLater(e.status)) throw SocketException('files ${e.status}');
        debugPrint('⚠️ [WfApi] clock-in selfie upload refused: $e');
      }
    }

    final loc = await WfConfig.locationByName((p['location_name'] ?? '').toString());
    // v10.5 (audit 11): a record sent later from the queue is an offline clock-in (the employee
    // already started working; §7.1 never refuses it) — only a just-made one is "online".
    final fresh = DateTime.now().difference(when).inMinutes.abs() <= 2;
    final offline = (p['attendance_mode'] ?? 'online').toString() == 'offline' || !fresh;
    // Accuracy + mock of the fix (Mobile API §3.5). Never 0,0: without a position, `location` is
    // null (§24); a fresh fix is looked up only for a record made just now, never for an old one.
    // Work-Force #6: an offline clock-in sent later had no accuracyM — the fix it was made with
    // is kept with the row (WfEvidence.rememberFix) and used when the last fix is another one
    final fix = await _withKeptFix(await _fixFor(lat, lng, when, lookUp: !offline && fresh), 'in|$id');
    final body = <String, dynamic>{
      'clientRef': ref(seed),
      ...await stamp(when),
      ...WfEngine.fields,   // engine step 1
      ...await WfEngine.consentFields(),   // §39: only when asked at this clock-in
      'location': fix == null
          ? null
          : {
              'lat': fix.lat,
              'lng': fix.lng,
              'accuracyM': fix.accuracy,
              'mock': fix.mock,
              'provider': 'fused',
              'satellites': null,
              // Work-Force Dev (30 Oct): seconds from the fix's own time to the punch (ignored before 1.24.5)
              if (punchAgeS(kept: await WfEvidence.recallFixAge('in|$id'), fromFix: fix.ageS) case final age?) 'ageS': age,
            },
      'locationId': loc?['id'],
      'visitId': null,
      'selfieFileId': fileId,
      // v10.10 (§7.6): photo taken but not uploaded → accepted with "selfie_missing"; sent later
      if (b64.isNotEmpty && fileId == null) 'selfieTaken': true,
      'batteryPct': await _battery(),
      'offline': offline,
      // Contract (15 Oct): phone tests (root / emulator / clone / SDK) + the punch fix's mock / accuracy
      'checks': {
        ...await lastChecks(when),
        ...WfIntegrity.checksBody(await WfIntegrity.read(), mock: fix?.mock, accuracyM: fix?.accuracy),
      },
    };
    unawaited(WfIntegrity.reportChanges());
    // §28: trusted time as `timeEvidence` (`evidence` is the signed punch text), kept from when the
    // clock-in was saved
    final te = await WfEvidence.recall('in|$id', madeJustNow: fresh);
    if (te != null) body['timeEvidence'] = te;
    body.addAll(await _signedPunch(body, fix, te));   // Work-Force #5
    var r = await post('/attendance/clock-in', body);
    if (r.statusCode == 200) {
      unawaited(WfEvidence.forget('in|$id'));
      unawaited(WfEvidence.forgetFix('in|$id'));
    }
    if (r.statusCode == 200 && body['selfieTaken'] == true) {
      await WfLateSelfie.add(clientRef: '${body['clientRef']}', kind: 'selfie_in', seed: seed,
          bytes: base64Decode(b64), at: when);
    }
    r = await _confirmIfDuplicate(r, body['clientRef']?.toString());   // v9.5
    if (r.statusCode == 200) {
      try {
        final j = jsonDecode(r.body);
        // 16 Oct rules: a clock-in sent later can be stored but refused (overtime not allowed)
        var refusedMsg = WfOvertimeRules.refusedMessage(r.body);
        final rc = WfSync.clockReceipt(r.body);   // §30.1
        if (refusedMsg == null && rc.status == 'refused') {
          refusedMsg = WfOvertimeRules.refusedText(
              j is Map && WfOvertimeRules.weakGpsRefusal(j) ? 'WEAK_GPS' : rc.code);   // E2E 21 Nov
        }
        if (refusedMsg != null) await WfOvertimeRules.noteRefused(id, refusedMsg);
        // D-182 (§38): accepted as after-shift overtime → "paid only after approval", once
        final note = fresh ? WfOvertimeRules.afterShiftNoteOf(j) : null;
        if (note != null) WfOvertimeRules.showServerNote(note);   // build 97: not twice (local note)
        if (j is Map && j['overtime'] is Map) {
          // build 97 (1.36): a fresh reply's autoClockOutAt is the open session's end
          await WfOvertimeRules.noteServer(j['overtime'], openSession: fresh);
          unawaited(WfShiftClock.arm());
        }
        // Engine Stage 1 (§37): the reply's engine is the truth for this session
        if (j is Map && fresh) await WfEngine.fromClockInReply(j);
        if (j is Map && j['sessionId'] != null) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(kSessionId, j['sessionId'].toString());
          await prefs.setString('wf_session_in_$id', j['sessionId'].toString());
        }
      } catch (_) {}
    }
    return r;
  }

  /// Pure (contract 16 Oct, final): /attendance/verify replies
  /// {found:[{ref,id,event_type,at,received_at}], missing:[ref]}. Returns ref → server time
  /// (received_at, else at, else ''); a bare string in found[] counts too. A ref also listed in
  /// missing[] is never counted as found.
  static Map<String, String> verifyFound(String body) {
    final out = <String, String>{};
    try {
      final j = jsonDecode(body);
      if (j is! Map) return out;
      for (final f in (j['found'] is List ? j['found'] as List : const [])) {
        if (f is Map && f['ref'] != null) {
          out['${f['ref']}'] = '${f['received_at'] ?? f['at'] ?? ''}';
        } else if (f is String && f.isNotEmpty) {
          out[f] = '';
        }
      }
      for (final m in (j['missing'] is List ? j['missing'] as List : const [])) {
        out.remove('$m');
      }
    } catch (_) {}
    return out;
  }

  /// v9.5: a 200 with `duplicate: true` counts as sent ONLY when /attendance/verify confirms the
  /// server holds this record for this employee. Otherwise the record stays pending (503 here →
  /// the queue keeps it and sends it again).
  static Future<http.Response> _confirmIfDuplicate(http.Response r, String? clientRef) async {
    if (r.statusCode != 200 || clientRef == null) return r;
    try {
      final j = jsonDecode(r.body);
      if (j is! Map || j['duplicate'] != true) return r;
      final v = await post('/attendance/verify', {'refs': [clientRef]});
      if (v.statusCode == 200) {
        if (verifyFound(v.body).containsKey(clientRef)) return r;
      }
      debugPrint('⚠️ [WfApi] duplicate not confirmed by verify — kept pending: $clientRef');
      return http.Response('{"code":"DUPLICATE_NOT_CONFIRMED","message":"Not on the server yet"}', 503);
    } catch (_) {
      return r;
    }
  }

  /// v10.5 (audit 11): the pre-clock-in check results, sent in `checks` (before: fixed values).
  static Future<void> noteCheck(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> m = {};
    try { m = Map<String, dynamic>.from(jsonDecode(prefs.getString('wf_last_checks') ?? '{}') as Map); } catch (_) {}
    m[key] = value;
    m['at'] = DateTime.now().toUtc().toIso8601String();
    await prefs.setString('wf_last_checks', jsonEncode(m));
  }

  /// The checks of the last pre-clock-in run when it was made within 30 minutes before [when];
  /// otherwise only what the phone can tell now (time zone against the allowed list).
  static Future<Map<String, dynamic>> lastChecks(DateTime when) async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, dynamic>{};
    try {
      final m = Map<String, dynamic>.from(jsonDecode(prefs.getString('wf_last_checks') ?? '{}') as Map);
      final at = DateTime.tryParse('${m['at'] ?? ''}');
      if (at != null && when.toUtc().difference(at).inMinutes.abs() <= 30) {
        for (final k in const ['devOptions', 'autoTime', 'timezoneAllowed']) {
          if (m[k] is bool) out[k] = m[k];
        }
      }
    } catch (_) {}
    if (!out.containsKey('timezoneAllowed')) {
      final allowed = prefs.getStringList('wf_allowed_timezones');
      if (allowed != null && allowed.isNotEmpty) out['timezoneAllowed'] = allowed.contains(await tz());
    }
    return out;
  }

  /// The position to send with a clock event and its accuracy / mock flag.
  /// The old payloads carry only lat/lng: the accuracy comes from the phone's
  /// last fix when it is the same place (≤ 150 m, ≤ 10 min from the event).
  /// Without a usable lat/lng (null or 0,0) and when online, a fresh fix is
  /// taken (10 s). Returns null when there is no position at all.
  static Future<_Fix?> _fixFor(double? lat, double? lng, DateTime when, {required bool lookUp}) async {
    Position? last;
    try {
      last = await Geolocator.getLastKnownPosition();
    } catch (_) {}
    if (lat != null && lng != null && !(lat.abs() < 0.001 && lng.abs() < 0.001)) {
      if (last != null &&
          Geolocator.distanceBetween(lat, lng, last.latitude, last.longitude) <= 150 &&
          last.timestamp.difference(when).inMinutes.abs() <= 10) {
        // E2E 21 Nov: the shift-end / overtime clock-out sent no age — the matched fix's own age
        return _Fix(lat, lng, last.accuracy > 0 ? last.accuracy : null, last.isMocked, fixAgeAt(last.timestamp, when));
      }
      return _Fix(lat, lng, null, null);   // D-173: not checked → null, never false
    }
    if (!lookUp) return null;
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 10)),
      );
      return _Fix(p.latitude, p.longitude, p.accuracy > 0 ? p.accuracy : null, p.isMocked, fixAgeAt(p.timestamp, when));
    } catch (_) {
      return null;
    }
  }

  /// Pure (E2E 21 Nov): seconds from a fix taken at [fixAt] to a punch at [when]; 0 when the fix
  /// is from the same second or (clock skew) a little after it; null when it is after by > 10 s.
  @visibleForTesting
  static int? fixAgeAt(DateTime fixAt, DateTime when) {
    final d = when.toUtc().difference(fixAt.toUtc()).inSeconds;
    if (d < -10) return null;
    return d < 0 ? 0 : d;
  }

  /// Pure (E2E 21 Nov): the `ageS` to send — a reused last-good fix's, else the one kept when the
  /// record was saved (0 = fresh, sent too: it was dropped and the server stored null), else the fix's own.
  @visibleForTesting
  static int? punchAgeS({int? lastKnown, int? kept, int? fromFix}) =>
      lastKnown ?? ((kept != null && kept >= 0) ? kept : fromFix);

  /// Work-Force #6: [fix] gets the accuracy kept when the record was saved. E2E 21 Nov: that one
  /// wins over the phone's last-known position at send time (a coarse ±222 m network fix was sent
  /// for a clock-in the device check had judged at ±14 m, and the server refused it WEAK_GPS).
  static Future<_Fix?> _withKeptFix(_Fix? fix, String key) async {
    if (fix == null) return fix;
    final kept = await WfEvidence.recallFix(key);
    final acc = kept?['accuracy'];
    if (acc is! num) return fix;
    final km = kept?['mock'];
    return _Fix(fix.lat, fix.lng, acc.toDouble(),
        fix.mock == true || km == true ? true : (fix.mock ?? (km is bool ? km : null)), fix.ageS);
  }

  /// Work-Force #5: {evidence: signed punch text, evidenceHash} for a clock-in / clock-out body.
  static Future<Map<String, String>> _signedPunch(Map<String, dynamic> body, _Fix? fix, Map<String, dynamic>? te) =>
      WfEvidence.punch(
        clientRef: '${body['clientRef']}',
        atUtc: '${body['at']}',
        lat: fix?.lat,
        lng: fix?.lng,
        accuracy: fix?.accuracy,
        mock: fix?.mock,
        timeEvidence: te,
      );

  /// Old clock-out reason → new reason (guide B.5.3).
  /// Audit 2 (16 Oct): the server's `reason` is a REQUIRED enum — the answer is always one of
  /// [clockOutReasons]; anything unknown (or empty) is 'user'.
  static const clockOutReasons = {
    'user', 'shift_end', 'overtime_end', 'location_off', 'midnight', 'stale_session',
    'admin_signout', 'app_data_cleared', 'permission_revoked', 'auto_time_off',
    'mock_location',   // D-125 (17 Oct, live): the 2-minute fake-GPS clock-out
  };

  static String mapReason(String? old) {
    final raw = (old ?? '').trim().toLowerCase();
    if (clockOutReasons.contains(raw)) return raw;
    final r = raw.replaceAll(RegExp(r'[_\-]+'), ' ');
    if (r.contains('admin')) return 'admin_signout';
    if (r.contains('overtime')) return 'overtime_end';
    if (r.contains('shift end')) return 'shift_end';
    // Phase 0 (17 Oct, owner's ruling; D-125 live): the 2-minute fake-GPS clock-out
    if (r.contains('fake gps')) return 'mock_location';
    if (r.contains('location')) return 'location_off';
    if (r.contains('midnight') || r.contains('11:58')) return 'midnight';
    if (r.contains('stale')) return 'stale_session';
    if (r.contains('data cleared') || r.contains('app data')) return 'app_data_cleared';
    if (r.contains('permission')) return 'permission_revoked';
    if (r.contains('auto time')) return 'auto_time_off';
    return 'user';
  }

  /// Pure. Owner 10 Nov: the last good fix ({lat, lng, acc, mock, atMs}) for an automatic clock-out at
  /// [when]: taken at or before it, not before [clockIn] (only when that clock-in is before [when] —
  /// a later one belongs to another session), and at most 30 min old. ageS ≥ 1 (the server reads
  /// 0 as "fresh"). null when there is none.
  @visibleForTesting
  static ({double lat, double lng, double? acc, bool? mock, int ageS})? lastKnownForOut(
      String? raw, DateTime when, DateTime? clockIn) {
    try {
      final m = jsonDecode(raw ?? '') as Map;
      final lat = (m['lat'] as num?)?.toDouble(), lng = (m['lng'] as num?)?.toDouble();
      final atMs = (m['atMs'] as num?)?.toInt();
      if (lat == null || lng == null || atMs == null || (lat.abs() < 0.001 && lng.abs() < 0.001)) return null;
      final at = DateTime.fromMillisecondsSinceEpoch(atMs, isUtc: true);
      final w = when.toUtc();
      if (at.isAfter(w.add(const Duration(seconds: 5)))) return null;
      if (w.difference(at) > const Duration(minutes: 30)) return null;
      final ci = clockIn?.toUtc();
      if (ci != null && !ci.isAfter(w) && at.isBefore(ci)) return null;
      final age = w.difference(at).inSeconds;
      final acc = (m['acc'] as num?)?.toDouble();
      final mock = m['mock'];
      return (lat: lat, lng: lng, acc: acc != null && acc > 0 ? acc : null, mock: mock is bool ? mock : null,
          ageS: age < 1 ? 1 : age);
    } catch (_) {
      return null;
    }
  }

  /// Build 97 (prod 23 Nov: one queued clock-out sent twice, once with a location and once
  /// without): the screen and the shift service each keep their own copy of the preferences, so
  /// the body was built from whichever copy that side had — a session ack or a kept fix saved by
  /// the other side was missing. Read them as they are now before a clock body is built.
  static Future<void> _freshPrefs() async {
    try {
      await (await SharedPreferences.getInstance()).reload();
    } catch (_) {}
  }

  /// Pure (build 97): [lastKnownForOut] of the fix frozen with the record ([frozen]) first, else
  /// of the phone's last fix now ([current]).
  @visibleForTesting
  static ({double lat, double lng, double? acc, bool? mock, int ageS})? lastKnownForOutOf(
          String? frozen, String? current, DateTime when, DateTime? clockIn) =>
      lastKnownForOut(frozen, when, clockIn) ?? lastKnownForOut(current, when, clockIn);

  /// Old clock-out payload → POST /files (selfie) + POST /attendance/clock-out.
  static Future<http.Response> clockOutFromLegacy(Map<String, dynamic> p) async {
    await WfIds.ensure();
    await _freshPrefs();   // build 97: the other isolate's session ack / kept fix count too
    final id = (p['attendance_out_id'] ?? '').toString();
    final when = atUtcOf(p) ?? parseLocal(p['attendance_out_date']?.toString(), p['attendance_out_time']?.toString()) ??
        DateTime.now();
    final lat = _d(p['lat_out']), lng = _d(p['lng_out']);

    String? fileId;
    final b64 = (p['clock_out_image'] ?? '').toString();
    if (b64.isNotEmpty) {
      try {
        fileId = await uploadFile(base64Decode(b64),
            kind: 'selfie_out', seed: 'out|$id', at: when, lat: lat, lng: lng);
      } on WfApiError catch (e) {
        if (isLater(e.status)) throw SocketException('files ${e.status}');
        debugPrint('⚠️ [WfApi] clock-out selfie upload refused: $e');
      }
    }

    final prefs = await SharedPreferences.getInstance();
    // Device audit (20 Oct): only the session of THIS clock-out's own clock-in ack. The current
    // session may already be a later shift's (offline out → in), so it is never used as a guess;
    // without one the server pairs by the clock-out's own time.
    final sessionId = prefs.getString('wf_session_in_$id');
    final loc = await WfConfig.locationByName((p['location_name'] ?? '').toString());
    // Phase 0 (17 Oct audit C2): like the clock-in, a clock-out sent more than 2 min after it was
    // made is offline (the server decides from this flag only). A queued one went out as online.
    final offline = (p['attendance_mode'] ?? 'online').toString() == 'offline' ||
        DateTime.now().difference(when).inMinutes.abs() > 2;
    // v10.5: a fresh fix only for a clock-out made just now, never for an old queued one
    var fix = await _withKeptFix(
        await _fixFor(lat, lng, when, lookUp: !offline && DateTime.now().difference(when).inMinutes.abs() <= 2), 'out|$id');   // WF #6
    // Owner 10 Nov: an automatic clock-out without a fresh fix (location off, permission removed…)
    // sends the phone's last good fix of the same session, with its age — never one from before the clock-in.
    // Phone test 10 Nov: the native location-off path saves a point with no accuracy (location is off, so it
    // can't be checked) and the server answered WEAK_GPS — such a point is replaced by the last good fix too.
    int? lastKnownAgeS;
    if ((fix == null || fix.accuracy == null) && mapReason(p['reason']?.toString()) != 'user') {
      // build 97 (prod 23 Nov: 42% of offline shift-end clock-outs had no location): the fix frozen
      // with the record when it was made first — by the time it is sent, the phone's last fix is
      // often newer than the clock-out and the 30-min rule dropped it
      final lk = lastKnownForOutOf(prefs.getString('$kOutFixPrefix$id'), prefs.getString('wf_last_fix'), when,
          DateTime.tryParse(prefs.getString('wf_last_clock_in_at') ?? ''));
      if (lk != null) {
        fix = _Fix(lk.lat, lk.lng, lk.acc, lk.mock);
        lastKnownAgeS = lk.ageS;
      }
    }
    final body = <String, dynamic>{
      'clientRef': ref('out|$id|${p['attendance_out_date']}|${p['attendance_out_time']}'),
      'sessionId': sessionId,
      'reason': mapReason(p['reason']?.toString()),
      ...await stamp(when),
      // clock-out is always allowed: without a position no location is sent (never 0,0)
      'location': fix == null ? null : {'lat': fix.lat, 'lng': fix.lng, 'accuracyM': fix.accuracy, 'mock': fix.mock, 'provider': 'fused',
        // Work-Force Dev (30 Oct): a reused check fix says how old it was (ignored before 1.24.5)
        if (punchAgeS(lastKnown: lastKnownAgeS, kept: await WfEvidence.recallFixAge('out|$id'), fromFix: fix.ageS)
            case final age?) 'ageS': age},
      'locationId': loc?['id'],
      'selfieFileId': fileId,
      if (b64.isNotEmpty && fileId == null) 'selfieTaken': true,   // v10.10 (§7.6)
      'batteryPct': await _battery(),
      'offline': offline,
      'distanceKm': _d(p['total_distance']),
      // §7 earlyOut (D-107 C): the reason chosen when leaving before the shift end (kept on the row)
      if (WfEarlyOut.fromStored(p['early_out']) != null) 'earlyOut': WfEarlyOut.fromStored(p['early_out']),
      // Contract (15 Oct): checks as clock-in
      'checks': {
        ...await lastChecks(when),
        ...WfIntegrity.checksBody(await WfIntegrity.read(), mock: fix?.mock, accuracyM: fix?.accuracy),
      },
    };
    // Contract (15 Oct): remember this clock-out's clientRef — the post-shift selfie attaches to it
    if (id.isNotEmpty) await prefs.setString('$kOutRefPrefix$id', '${body['clientRef']}');
    final te = await WfEvidence.recall('out|$id', madeJustNow: DateTime.now().difference(when).inMinutes.abs() <= 2);   // §28
    if (te != null) body['timeEvidence'] = te;
    body.addAll(await _signedPunch(body, fix, te));   // Work-Force #5
    var r = await post('/attendance/clock-out', body);
    if (r.statusCode == 200) {
      unawaited(WfEvidence.forget('out|$id'));
      unawaited(WfEvidence.forgetFix('out|$id'));
    }
    if (r.statusCode == 200 && body['selfieTaken'] == true) {
      await WfLateSelfie.add(clientRef: '${body['clientRef']}', kind: 'selfie_out', seed: 'out|$id',
          bytes: base64Decode(b64), at: when);
    }
    r = await _confirmIfDuplicate(r, body['clientRef']?.toString());   // v9.5
    if (r.statusCode == 200 && body['earlyOut'] != null) WfEarlyOut.afterReply(r.body);   // §7: pending → quiet note
    if (r.statusCode == 200) {
      // §30.1: stored but refused (e.g. the clock-out of a refused clock-in) → "Not accepted"
      final rc = WfSync.clockReceipt(r.body);
      final rm = WfOvertimeRules.refusedMessage(r.body);
      // Audit 2 (16 Oct): ALREADY_CLOCKED_OUT is a 200 refused reply — the session is already
      // closed on the server, so this clock-out is done (not a "Not accepted" record)
      if (rc.code == 'ALREADY_CLOCKED_OUT' || alreadyClockedOut(r.body)) {
        debugPrint('ℹ️ [WfApi] clock-out: session already closed on the server');
        // Build 92 (prod 12 Nov): a late clock-out found its session closed — the Home card reads
        // the server's state again at once (and offers a session still open there)
        alreadyClosedSeen.value++;
      } else if (rc.status == 'refused' || rm != null) {
        await WfRefused.add(stream: 'Attendance', what: 'Clock-out', status: 200, code: rc.code,
            message: rm ?? 'The server did not accept this clock-out (${rc.code}).', at: when);
      }
    }
    // D-127 (17 Oct): the server's official distance of this session (shown by the clock-out)
    if (r.statusCode == 200) {
      try {
        final j = jsonDecode(r.body);
        final sd = ServerDistance.fromJson(j is Map ? j['distance'] : null);
        if (sd != null) await prefs.setString(kServerDistancePrefix + id, jsonEncode(sd.toJson()));
      } catch (_) {}
    }
    if (r.statusCode == 200 || const {'NOT_CLOCKED_IN', 'ALREADY_CLOCKED_OUT'}.contains(errorCode(r))) {
      if (sessionId != null) await prefs.setString(kLastSessionId, sessionId);   // v10.5: for POST_SHIFT_SELFIE
      await prefs.remove('wf_session_in_$id');   // v10.5: no longer needed (was never removed)
      await prefs.remove('$kOutFixPrefix$id');   // build 97: the frozen fix went with it
      // build 97 (A16 23 Nov): the last known place it went with, for the sync list
      final sent = fix;
      if (lastKnownAgeS != null && sent != null) {
        try {
          final m = Map<String, String>.from(jsonDecode(prefs.getString(kOutSentFix) ?? '{}') as Map);
          await prefs.setString(kOutSentFix, jsonEncode(withSentFix(m, id, sent.lat, sent.lng)));
        } catch (_) {}
      }
      if (prefs.getString(kSessionId) == sessionId) await prefs.remove(kSessionId);
    }
    return r;
  }

  /// Audit 2 (16 Oct): true for the 200 `{refused:true, code:'ALREADY_CLOCKED_OUT'}` reply (also
  /// read from a nested `error.code` / `receipt.code`).
  static bool alreadyClockedOut(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map) return false;
      String? c(dynamic m) => m is Map ? m['code']?.toString() : null;
      return c(j) == 'ALREADY_CLOCKED_OUT' || c(j['error']) == 'ALREADY_CLOCKED_OUT' || c(j['receipt']) == 'ALREADY_CLOCKED_OUT';
    } catch (_) {
      return false;
    }
  }

  /// Guide B.8.2 "Close" in the recovery dialog.
  /// v10.5 (audit 5): ONE clock-out for the session the employee chose to close — the server's
  /// own sessionId, and a clientRef from it, so a repeat never makes a second clock-out.
  /// Build 97 (iPhone 23 Nov: reinstalled mid-shift, "Your shift is still open" → "Clock out now"):
  /// the employee closes it here and now, so it carries what any clock-out made now carries — the
  /// place, battery, checks and the signed punch. It went out with the time only (prod stored the
  /// 19:07 clock-out with no location, battery or checks).
  static Future<http.Response> closeForeignSession(String sessionId) async {
    await WfIds.ensure();
    final now = DateTime.now();
    final fix = await _closeFix(now);
    final body = closeBodyOf(
      clientRef: ref('close|$sessionId'),
      sessionId: sessionId,
      stamp: await stamp(now),
      fix: fix == null ? null : (lat: fix.lat, lng: fix.lng, acc: fix.accuracy, mock: fix.mock, ageS: fix.ageS),
      battery: await _battery(),
      checks: {
        ...await lastChecks(now),
        ...WfIntegrity.checksBody(await WfIntegrity.read(), mock: fix?.mock, accuracyM: fix?.accuracy),
      },
    );
    body.addAll(await _signedPunch(body, fix, null));   // Work-Force #5, as every clock-out
    return post('/attendance/clock-out', body);
  }

  /// Build 97: the place for [closeForeignSession] — a fresh fix if one comes within 6 s (the
  /// recovery call has 12 s in all), else the device check's (≤ 5 min); none → no location, never 0,0.
  static Future<_Fix?> _closeFix(DateTime when) async {
    try {
      final p = await WfFreshFix.forPunch(wait: const Duration(seconds: 6));
      if (p == null) return null;
      return _Fix(p.latitude, p.longitude, p.accuracy > 0 ? p.accuracy : null, p.isMocked, fixAgeAt(p.timestamp, when));
    } catch (_) {
      return null;
    }
  }

  /// Pure (build 97): the body of [closeForeignSession], shaped as [clockOutFromLegacy]'s.
  @visibleForTesting
  static Map<String, dynamic> closeBodyOf({
    required String clientRef,
    required String sessionId,
    required Map<String, dynamic> stamp,
    required ({double lat, double lng, double? acc, bool? mock, int? ageS})? fix,
    required int? battery,
    required Map<String, dynamic> checks,
  }) =>
      {
        'clientRef': clientRef,
        'sessionId': sessionId,
        'reason': 'app_data_cleared',
        ...stamp,
        // clock-out is always allowed: without a position no location is sent (never 0,0)
        'location': fix == null
            ? null
            : {
                'lat': fix.lat, 'lng': fix.lng, 'accuracyM': fix.acc, 'mock': fix.mock, 'provider': 'fused',
                if (punchAgeS(fromFix: fix.ageS) case final age?) 'ageS': age,
              },
        'batteryPct': battery,
        'offline': false,
        'checks': checks,
      };

  // ═══════════════════════════════════════════════════════════════════════════
  // LOCATIONS  (POST /locations, §8.2)
  // ═══════════════════════════════════════════════════════════════════════════

  /// [rows]: the old SQLite rows (db_id, locationtracking_date/time, lat_in, lng_in).
  /// The SQLite row id is the never-resetting per-install seq.
  static Future<http.Response> postLocations(List<Map<String, dynamic>> rows) async {
    // engine step 1 (dev check 13 Nov): points go out from the background engine's isolate, where
    // the /config copy was never loaded — engine / bootId / elapsedMs were left off every point.
    await WfPolicy.ensureLoaded();
    final prefs = await SharedPreferences.getInstance();
    int? battery = await _battery();
    final spAcc = WfPolicy.reliabilityV1;
    final points = <Map<String, dynamic>>[];
    for (final r in rows) {
      // v10.2 (§21.2): the point's own seq and GPS time, exactly as saved on the phone
      final seq = r['seq'] ?? r['db_id'] ?? r['id'];
      if (seq == null) continue;
      final saved = DateTime.tryParse('${r['at_utc'] ?? ''}');
      final at = saved ?? parseLocal(r['locationtracking_date']?.toString(), r['locationtracking_time']?.toString()) ??
          DateTime.now();
      points.add({
        'seq': seq,
        'at': utcIso(at),
        'lat': _d(r['lat_in']),
        'lng': _d(r['lng_in']),
        // Work-Force: a point with no fix sends no accuracy (0 read as "perfect")
        'accuracyM': (_d(r['accuracy']) ?? 0) > 0 ? _d(r['accuracy']) : null,
        'speedMps': _d(r['speed']),
        'bearing': _d(r['bearing']),
        'altitudeM': _d(r['altitude']),
        // v10.12 (P1 send): optional, only with reliabilityV1 on and a value saved (§8.2)
        if (spAcc && _d(r['speed_accuracy']) != null) 'speedAccuracyMps': _d(r['speed_accuracy']),
        'battery': _i(r['battery']) ?? battery,
        'charging': null,
        'mock': _i(r['is_mock']) == 1,
        'provider': 'fused',
        // engine step 1: the engine that recorded this point (only once the server knows the field)
        ...WfEngine.fieldsFor(WfPolicy.snapshot, engine: r['engine']?.toString(), version: r['engine_version']?.toString()),
        // engine step 1: the boot clock at the fix (server plan: stored per point)
        if (WfEngine.supportedBy(WfPolicy.snapshot) && r['boot_id'] != null && _i(r['elapsed_ms']) != null) ...{
          'bootId': '${r['boot_id']}', 'elapsedMs': _i(r['elapsed_ms'])},
        'screenOn': r['screen_on'] == null ? null : _i(r['screen_on']) == 1,   // run 2 (F62)
        // Work-Force (30 Oct, §8.2): recorded with no connection — sent only when the phone knew it
        if (_i(r['offline']) == 1) 'offline': true,
        // Work-Force (30 Oct, §8.2): the phone's cached last-known position after the live request
        // timed out — not a new fix (fixAgeS is left out: Android re-dates the cached fix)
        if (_i(r['last_known']) == 1) 'lastKnown': true,
        // v10.5 (audit 13): a point without a usable position is a 'weak' fix (the only kind the
        // server accepts without lat/lng) instead of a 400 that blocked every later point
        'kind': (_d(r['lat_in']) == null || _d(r['lng_in']) == null || (_d(r['lat_in'])!.abs() < 0.001 && _d(r['lng_in'])!.abs() < 0.001))
            ? 'weak'
            : _i(r['is_mock']) == 1 ? 'mock' : (r['kind'] == 'heartbeat' ? 'heartbeat' : 'move'),
      });
      if (points.last['kind'] == 'weak') { points.last['lat'] = null; points.last['lng'] = null; }
    }
    // v10.10 (audit P8): each point is filed under the session it was recorded in. Points from an
    // earlier session (or none) go in their own request; never under the session open now.
    final bySession = <String?, List<Map<String, dynamic>>>{};
    for (var i = 0; i < points.length; i++) {
      final row = rows.firstWhere((r) => (r['seq'] ?? r['db_id'] ?? r['id']) == points[i]['seq'], orElse: () => const {});
      final sid = row.containsKey('session_id') ? row['session_id'] as String? : prefs.getString(kSessionId);
      bySession.putIfAbsent(sid, () => []).add(points[i]);
    }
    // Work-Force finding #1: never post an empty batch (the server needs ≥ 1 point; 400)
    if (points.isEmpty) return _ok({'accepted': 0});
    if (bySession.length <= 1) {
      return post('/locations', {'sessionId': bySession.keys.isEmpty ? null : bySession.keys.first, 'points': points});
    }
    http.Response? last;
    for (final e in bySession.entries) {
      last = await post('/locations', {'sessionId': e.key, 'points': e.value});
      if (last.statusCode != 200) return last;   // the caller keeps every point and tries again
    }
    return last!;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // HEARTBEAT  (§9.3)
  // ═══════════════════════════════════════════════════════════════════════════

  static Map<String, dynamic>? _lastBeat;
  static DateTime? _configStaleReloadAt;   // 26 Oct (stale-data audit): sync.configCurrent false

  /// v9.3: forget what is held in memory (sign-out wipe).
  static void resetMemory() {
    WfIds.employeeId = null;
    WfIds.employeeCode = null;
    _lastBeat = null;
    _tzCache = null;
    WfConfig._inFlight = null;
    WfConfig._forcedNext = null;   // 26 Oct (stale-data audit)
    WfToday.reset();               // 26 Oct (stale-data audit): no shift / day of the last employee
    _configStaleReloadAt = null;
    _stateClaims.clear();   // run 1: the first state after the next sign-in is sent again
  }

  /// Pure (F79): the configVersion the heartbeat sends — the stored /config's, else the saved
  /// ETag without its quotes; null only when neither exists.
  static String? heartbeatConfigVersion(dynamic fromConfig, String? etag) {
    final v = fromConfig?.toString().trim();
    if (v != null && v.isNotEmpty) return v;
    // 14 Nov (server c427149, MOBILE_API §6): the ETag is "<configVersion>-<8-char session hash>";
    // only the configVersion part is a version.
    final e = etag?.replaceAll('"', '').replaceFirst(RegExp(r'^W/'), '').trim().replaceFirst(RegExp(r'-[0-9a-fA-F]{8}$'), '');
    return e == null || e.isEmpty ? null : e;
  }

  /// POST /heartbeat, at most once a minute (callers poll more often).
  /// Acts on the commands RELOAD_CONFIG, REFRESH, SYNC_NOW, SIGN_OUT, SIGNED_IN_ELSEWHERE, UPDATE_APP,
  /// WIPE, SESSION_CLOSED and SEND_LOGS.
  static Future<Map<String, dynamic>?> heartbeat({bool force = false, double? lat, double? lng}) async {
    final prefs = await SharedPreferences.getInstance();
    final last = DateTime.tryParse(prefs.getString(kLastHeartbeat) ?? '');
    if (!force && _lastBeat != null && last != null && DateTime.now().difference(last).inSeconds < 60) {
      return _lastBeat;
    }
    if (await WfAuth.token() == null) return null;

    final clockedIn = prefs.getBool('isClockedIn') ?? false;
    final cfg = await WfConfig.cached();
    final cfgVersion = heartbeatConfigVersion(cfg?['configVersion'], prefs.getString(WfConfig.kEtag));
    debugPrint('💓 [HEARTBEAT] configVersion=$cfgVersion');
    final loc = (lat != null && lng != null)
        ? {'lat': lat, 'lng': lng, 'accuracyM': fixAccuracy(prefs.getString(LocationBulkTracker.prefLastFix), lat, lng)}
        : null;
    final unsent = await WfDiagnostics.heartbeatUnsent();
    final r = await post('/heartbeat', {
      'at': utcIso(DateTime.now()),
      'sessionId': clockedIn ? prefs.getString(kSessionId) : null,
      'clockedIn': clockedIn,
      'onBreak': prefs.getBool('isOnBreak') ?? false,
      'location': loc,
      'battery': await _battery(),
      'charging': await _charging(),
      // Build 94 (phone health, Command Center): power saver on, and whether the phone lets the
      // app run in the background (battery optimisation off and not background-restricted)
      'powerSave': await _powerSave(),
      'backgroundAllowed': backgroundAllowedOf(await WfDiagnostics.batteryOptimised(), await WfDiagnostics.backgroundRestricted()),
      // v10.12 (P1 send): the current network state (§9.5) only with reliabilityV1 on
      'network': WfPolicy.reliabilityV1 ? WfNetMonitor.heartbeatNetwork() : null,
      // F79: never null — right after an app start the stored /config may not be read yet; the
      // saved ETag is the same version (Work-Force: plain string equality, without the quotes)
      'configVersion': cfgVersion,
      // engine step 1: the engine running now ("applied on N of M" in Mobile App Control)
      ...WfEngine.fields,
      // v9.4 (D-94): real counts of records on this phone not yet accepted by the server
      // §30.2: the five agreed kinds (0 when empty) + refused records the employee has seen
      'pending': WfSync.pendingBody(await WfOutbox.pendingCounts()),
      'refusedAck': await WfSync.refusedAck(),
      // Server batch: the diagnostics `unsent` summary, at most once per 15 min (old servers drop it)
      if (unsent != null) 'unsent': unsent,
    });
    if (r.statusCode != 200) return null;
    final j = jsonDecode(r.body);
    if (j is! Map) return null;
    final beat = Map<String, dynamic>.from(j);
    _lastBeat = beat;
    // Phase 0 (17 Oct audit B2): sendOnly = this token is in its flush pass — the employee was
    // signed out on the server (sign-out, wipe, reset, app switched off) while the phone did not
    // hear it. Before, the reply was read as normal and notePhone('') cleared the signed-out
    // state. Now: only what is already saved is sent; the phone signs out like after SIGN_OUT.
    final sendOnly = beat['sendOnly'] == true;
    if (sendOnly) await handleCommand('SIGN_OUT', const {'source': 'sendOnly'});
    // Stage 2 (D-87): unread count of the employee's inbox → the bell badge.
    WfInbox.setUnread(beat['unreadNotifications']);
    // v8 (D-90): Task Manager on/off and the Chats badge follow each heartbeat.
    WfTasks.fromHeartbeat(beat['unreadChats']);   // v8.1: badge from the heartbeat (null = no Task Manager)
    WfTasks.taskNotificationsFromHeartbeat(beat['unreadTaskNotifications']);   // 17 Oct: side-menu badge
    await prefs.setString(kLastHeartbeat, DateTime.now().toIso8601String());
    if (beat['serverTime'] != null) await prefs.setString(kLastServerTime, beat['serverTime'].toString());

    // Contract (15 Oct): stateMismatch → log + home notice only; attendance is never changed here.
    await WfSync.noteServer(beat['sync']);   // §30.2: the server's side of the sync state
    // 26 Oct (stale-data audit): the server says our /config is not the current one → re-read it
    // (at most once a minute; the beat itself is at most once a minute too)
    final syncState = beat['sync'];
    if (syncState is Map && syncState['configCurrent'] == false) {
      final now = DateTime.now(), lastAt = _configStaleReloadAt;
      if (lastAt == null || now.difference(lastAt).inSeconds >= 60 || now.isBefore(lastAt)) {
        _configStaleReloadAt = now;
        unawaited(WfConfig.load(force: true));
      }
    }
    if (!sendOnly) unawaited(WfSync.notePhone(''));
    unawaited(WfRecovery.applyStateMismatch(beat['stateMismatch'], phoneClockedIn: clockedIn));
    if (beat['overtime'] is Map) {
      await WfOvertimeRules.noteServer(beat['overtime'], remaining: !clockedIn, openSession: clockedIn);
      if (clockedIn) unawaited(WfShiftClock.arm());
    }
    for (final c in (beat['commands'] as List? ?? const [])) {
      // push (17 Oct): the same command id comes by push too — it runs once
      if (c is Map && !await WfCommandSeen.claim(c['id']?.toString())) continue;
      await handleCommand((c is Map ? c['type'] : c)?.toString() ?? '', c is Map ? Map<String, dynamic>.from(c) : null);
    }
    // Contract (15 Oct): SEND_LOGS requests that waited for the network; ROOT / EMULATOR / CLONE on change
    // Phase 0: from the screen side only (their native checks and the log ring live there)
    if (!WfBackgroundSync.inBackground) {
      unawaited(WfDeviceLogs.drain());
      unawaited(WfIntegrity.reportChanges());
    }
    // Events the native (Kotlin) services queued while the app was closed.
    unawaited(drainNativeOutbox());
    // Run 2 (F48): the server answers again — send any record still waiting (clock-out first)
    unawaited(WfOutbox.syncIfPending());
    // v10.12 (P1 send): NET_STATE / STORAGE_LOW / time events and /device/health (switch off = nothing)
    if (WfPolicy.reliabilityV1) {
      unawaited(WfReliability.drain());
      if (!WfBackgroundSync.inBackground) unawaited(WfHealth.sendIfDue());   // reads MainActivity's channels
    }
    unawaited(WfLateSelfie.drain());   // v10.10 (§7.6)
    unawaited(WfDropped.report());   // Phase 1 (E6): records a full queue dropped are reported
    // Clocked in: the tracker must run (also after the app was closed and reopened)
    // and every queued point — also the ones the native service queued — is uploaded.
    // (the shift service's tracker is driven by its own tick — never a second loop there)
    if (clockedIn && !sendOnly && !WfBackgroundSync.inBackground) unawaited(LocationBulkTracker.instance.start());   // also starts the live feed (v10.3)
    unawaited(LocationBulkTracker.instance.syncPendingRecords());
    // v10.0 (D-98): shops, visits and location fixes made offline in Field Operations
    unawaited(WfFieldOps.syncQueue());
    // v10.2 (D-100): Start / End Travel made offline
    unawaited(WfTravel.syncQueue());
    // v10.5 (§7.3): break events made offline; a break past its planned end is ended
    unawaited(WfBreaks.expireIfDue().then((_) => WfBreaks.syncQueue()));
    // v10.5: Scheduler visit actions made offline
    unawaited(WfVisitActions.syncQueue());
    return beat;
  }

  /// GET /consent — the notice to show at sign-in (§10, D-86):
  /// {version, text, textAr, accepted}; null when the server cannot be reached.
  static Future<Map<String, dynamic>?> consentNotice() async {
    try {
      final r = await get('/consent');
      if (r.statusCode != 200) return null;
      final j = jsonDecode(r.body);
      if (j is Map) unawaited(WfPrivacy.note(j));   // Phase 0: the privacy-policy link
      return j is Map ? Map<String, dynamic>.from(j) : null;
    } on SocketException {
      return null;
    } catch (e) {
      debugPrint('⚠️ [WfApi] consent notice: $e');
      return null;
    }
  }

  /// POST /consent — the employee's answer. Refusing ends the sign-in on the
  /// server. True when the server recorded it (204).
  /// 28 Oct (parity audit): the code of the last refused answer (e.g. CONSENT_VERSION_CHANGED).
  static String? lastConsentCode;

  static Future<bool> answerConsent(String version, bool accepted) async {
    lastConsentCode = null;
    try {
      final r = await post('/consent', {'version': version, 'accepted': accepted, 'at': utcIso(DateTime.now())});
      final ok = r.statusCode == 204 || r.statusCode == 200;
      if (!ok && r.statusCode == 409) lastConsentCode = errorCode(r);
      if (ok) debugPrint('✅ [WfApi] consent ${accepted ? 'accepted' : 'refused'} (version $version)');
      return ok;
    } on SocketException {
      return false;
    } catch (e) {
      debugPrint('⚠️ [WfApi] consent answer: $e');
      return false;
    }
  }

  /// Owner request (consent records page): tells the server the notice [version] was displayed, so
  /// "Waiting" means "seen but not answered". Once per version per install; a 404 (route not yet
  /// deployed) or no network is ignored and retried the next time the notice is shown.
  static Future<void> consentShown(String version) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (version.isEmpty || prefs.getString('wf_consent_shown_version') == version) return;
      final r = await post('/consent/shown', {'version': version, 'at': utcIso(DateTime.now())});
      if (r.statusCode == 200 || r.statusCode == 204) {
        await prefs.setString('wf_consent_shown_version', version);
      } else if (r.statusCode == 409 && errorCode(r) == 'CONSENT_VERSION_CHANGED') {
        // Audit 2 (16 Oct): the notice changed on the server since it was fetched — this version
        // is stale, never retried; the new notice is fetched (and reported) the next time it shows
        await prefs.setString('wf_consent_shown_version', version);
        debugPrint('ℹ️ [WfApi] consent/shown: notice version $version is out of date');
      }
    } catch (_) {}
  }

  static bool _draining = false;

  /// v10.6 (audit 6): Kotlin appends events to its OWN file `<files>/wf_native_outbox/pending.jsonl`
  /// (WfNative.enqueueEvent). Dart takes it with an atomic rename (`draining-<ms>.jsonl`), so
  /// Kotlin's next event starts a new file — nobody rewrites what the other side writes. A taken
  /// file is sent in batches of 200 (the native id is the event's seed: re-sends are no-ops) and
  /// deleted after a 200; a failure keeps it for the next heartbeat. The old preference queue
  /// (before 10.6) is read and cleared once.
  static Future<Directory> nativeQueueDir() async => Directory('${(await getApplicationSupportDirectory()).path}/wf_native_outbox');

  /// Phase 1 (E7): sends [events]; a refusal for good of a batch is split in halves until each
  /// refused event is listed on its own. true = a "later" answer (keep everything for later).
  static Future<bool> _sendNativeSplitting(List<Map<String, dynamic>> events) async {
    if (events.isEmpty) return false;
    final r = await sendEvents(events);
    if (r.statusCode >= 200 && r.statusCode < 300) return false;   // audit (20 Oct): any 2xx (a 201/202 was refused and dropped)
    if (isHold(r.statusCode, codeOf(r.body))) return true;
    if (events.length == 1) {
      debugPrint('⚠️ [WfApi] native event refused for good (${r.statusCode}): ${events.first['type']}');
      await WfRefused.add(stream: 'Phone events', what: '${events.first['type']}',
          status: r.statusCode, code: codeOf(r.body), message: messageOf(r.body));
      return false;
    }
    final half = events.length ~/ 2;
    if (await _sendNativeSplitting(events.sublist(0, half))) return true;
    return _sendNativeSplitting(events.sublist(half));
  }

  static Future<void> drainNativeOutbox() async {
    if (await WfAuth.token() == null) return;
    await drainEventQueue();   // v10.10 (audit week 1): the kept GPS_FRAUD / APP_UPDATE / TIME_DIFF
    if (_draining) return;
    _draining = true;
    try {
      final dir = await nativeQueueDir();
      if (!await dir.exists()) await dir.create(recursive: true);
      // 0. the old shared preference (Kotlin no longer writes it): moved into a taken file once
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final old = prefs.getString('wf_native_outbox');
      if (old != null && old.isNotEmpty) {
        final lines = (jsonDecode(old) as List).whereType<Map>().map(jsonEncode).join('\n');
        if (lines.isNotEmpty) await File('${dir.path}/draining-0-legacy.jsonl').writeAsString('$lines\n', flush: true);
        await prefs.remove('wf_native_outbox');
      }
      // 1. take the current file (atomic rename on the same file system)
      final pending = File('${dir.path}/pending.jsonl');
      // Prod test (19 Oct): the screen and the shift service drain at the same time (each isolate
      // has its own _draining) — a file the other one took or sent first is simply skipped
      try {
        if (await pending.exists() && await pending.length() > 0) {
          await pending.rename('${dir.path}/draining-${DateTime.now().millisecondsSinceEpoch}.jsonl');
        }
      } on FileSystemException catch (_) {}
      // 2. send every taken file, oldest first
      final taken = (await dir.list().where((f) => f is File && f.path.contains('draining-')).cast<File>().toList())
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in taken) {
        final all = <Map<String, dynamic>>[];
        final List<String> lines;
        try {
          lines = await f.readAsLines();
        } on FileSystemException catch (_) {
          continue;   // the other isolate already sent and removed it
        }
        for (final l in lines) {
          if (l.trim().isEmpty) continue;
          try { all.add(Map<String, dynamic>.from(jsonDecode(l) as Map)); } catch (_) {}
        }
        // v10.10 (D-86): events recorded while consent was outstanding are never sent
        final ws = WfConsent.windows(prefs);
        if (ws.isNotEmpty) {
          final before = all.length;
          all.removeWhere((e) {
            final at = DateTime.tryParse(e['at']?.toString() ?? '');
            return at != null && WfConsent.inWindows(at, ws);
          });
          final n = before - all.length;
          if (n > 0) await WfRefused.add(stream: 'Phone events', what: '$n event(s)', message: 'made before consent');
        }
        var ok = true;
        // v10.10: ≤ 200 events and ≤ ~80 KB per POST (the server's body limit is ~100 KB; crash
        // events alone can be 12 KB each)
        for (final batch in splitBySize(all)) {
          // Phase 1 (17 Oct audit E7): a refused batch is split until the refused event is found —
          // one bad event no longer takes up to 200 good ones with it
          final held = await _sendNativeSplitting(batch.map((e) => <String, dynamic>{
                'type': e['type'],
                'at': DateTime.tryParse(e['at']?.toString() ?? '') ?? DateTime.now(),
                'lat': e['lat'],
                'lng': e['lng'],
                'seed': 'native|${e['id']}',
                'data': e['data'] is Map ? Map<String, dynamic>.from(e['data'] as Map) : <String, dynamic>{},
              }).toList());
          if (held) { ok = false; break; }
        }
        if (!ok) break;
        try { await f.delete(); } on FileSystemException catch (_) {}   // already removed by the other isolate
        debugPrint('📤 [WfApi] native queue: sent ${all.length}');
      }
    } on SocketException {
      // offline: the taken files stay
    } catch (e) {
      debugPrint('⚠️ [WfApi] native queue: $e');
    } finally {
      _draining = false;
    }
  }

  /// Events waiting in the native queue (for the "not sent yet" counts).
  static Future<int> nativeQueueCount() async {
    try {
      final dir = await nativeQueueDir();
      if (!await dir.exists()) return 0;
      var n = 0;
      await for (final f in dir.list()) {
        if (f is File && f.path.endsWith('.jsonl')) n += (await f.readAsLines()).where((l) => l.trim().isNotEmpty).length;
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  /// Heartbeat command or push data.type (§9.3, §13).
  /// Phase 0 (17 Oct audit): from the shift service (no screen) a sign-out / wipe / closed session
  /// stops RECORDING at once; the screen finishes it the next time the app is opened.
  static Future<void> handleCommand(String type, [Map<String, dynamic>? cmd]) async {
    final prefs = await SharedPreferences.getInstance();
    switch (type.toUpperCase()) {
      case 'RELOAD_CONFIG':   // owner (17 Oct): open screens follow too
        unawaited(WfRefresh.apply(WfRefresh.configTopics, source: 'RELOAD_CONFIG'));
        // 26 Oct (stale-data audit): run by the shift service (no screen) — the open app replays it on resume
        if (WfBackgroundSync.inBackground && !WfBackgroundSync.hasScreen) unawaited(WfPush.keepForResume(WfRefresh.configTopics));
        break;
      case 'REFRESH': {   // owner (17 Oct): HR changed something — reload only what changed
        final topics = WfRefresh.topicsOf(cmd);
        unawaited(WfRefresh.apply(topics, source: '${cmd?['source'] ?? 'heartbeat'}'));
        if (WfBackgroundSync.inBackground && !WfBackgroundSync.hasScreen) unawaited(WfPush.keepForResume(topics));
        break;
      }
      case 'SYNC_NOW':   // Phase 0 (Work-Force A7): reserved by the server — send everything waiting
        unawaited(WfOutbox.syncAll());
        break;
      case 'SIGN_OUT':
      case 'SIGNED_IN_ELSEWHERE':   // Phase 0 (A7): the same — this phone is no longer the employee's
        // D-132 (19 Oct, §5.6): the server already clocked the shift out at closedAt — the phone
        // never sends a clock-out; it sends what is unsent, closes locally, wipes and says why
        await WfSessionEnd.note(cmd, code: type.toUpperCase());
        await markPendingSignOut(prefs, 'command ${type.toUpperCase()} (${cmd?['source'] ?? 'heartbeat'})');
        if (WfBackgroundSync.inBackground) {
          await WfBackgroundSync.stopRecording('signed_out');
          break;
        }
        // on screen: at once (it waited for the next 30 s check before)
        if (_wiping) break;
        _wiping = true;
        final ended = cmd != null && cmd.containsKey('clockOut');   // the server ended the session itself
        final msg = await WfSessionEnd.keptMessage();
        Timer(const Duration(milliseconds: 300), () async {
          try {
            await WfWipe.signOutAndWipe(message: msg, tellServer: !ended, askUnsent: false,
                reason: 'command ${type.toUpperCase()} (${cmd?['source'] ?? 'heartbeat'})');
          } finally {
            _wiping = false;
          }
        });
        break;
      case 'UPDATE_APP':
        // Phase 0: remembered for THIS build only — after the update the reminder stops by itself
        await prefs.setBool('wf_update_prompt', true);
        try { await prefs.setString('wf_update_prompt_build', (await PackageInfo.fromPlatform()).buildNumber); } catch (_) {}
        // server 1.17 (28 Oct): "Remind to update" sends payload {storeUrl, reason: 'reminder'} — the
        // closable prompt opens that store page, at once when Home is open
        final pl = cmd?['payload'] is Map ? cmd!['payload'] as Map : cmd;
        final su = pl?['storeUrl'];
        if (su is String && su.isNotEmpty) await prefs.setString(WfAppVersion.kReminderStoreUrl, su);
        WfAuthState.onUpdateReminder?.call();
        break;
      case 'WIPE':   // Contract (15 Oct): like SIGN_OUT, with the wipe (unsent records are kept and sent)
        if (WfBackgroundSync.inBackground) {
          // no screen here: the wipe runs when the app is opened (the sign-out check sees the flag)
          await markPendingSignOut(prefs, 'command WIPE (${cmd?['source'] ?? 'heartbeat'})');
          await WfBackgroundSync.stopRecording('wipe');
          break;
        }
        if (_wiping) break;
        _wiping = true;
        Timer(const Duration(milliseconds: 300), () async {
          try {
            await WfWipe.signOutAndWipe(message: 'Your administrator signed this phone out and removed your data from it.',
                reason: 'command WIPE (${cmd?['source'] ?? 'heartbeat'})');
          } finally {
            _wiping = false;
          }
        });
        break;
      case 'SESSION_CLOSED':   // 16 Oct (§9.3): closed by the server at shift end — no clock-out is sent
        await WfOvertimeRules.noteServerClosed(cmd);
        // Phase 0: no screen here — the phone stops recording for the closed session now
        if (WfBackgroundSync.inBackground) await WfBackgroundSync.stopRecording('session_closed');
        break;
      case 'SEND_LOGS':   // Contract (15 Oct)
        await WfDeviceLogs.onCommand(cmd?['requestId']?.toString());
        break;
    }
  }

  static bool _wiping = false;

  /// Old servertime/get → {"server_time": "yyyy-MM-dd HH:mm:ss"} (local).
  static Future<http.Response> legacyServerTime(Uri _, {Map<String, String>? headers}) async {
    final beat = await heartbeat(force: true);
    final st = DateTime.tryParse((beat?['serverTime'] ?? '').toString());
    if (st == null) return http.Response('{}', 503);
    return _ok({'server_time': DateFormat('yyyy-MM-dd HH:mm:ss').format(st.toLocal())});
  }

  /// Old logout/get → items with a 'requested' row when the server sent SIGN_OUT.
  static Future<http.Response> legacyLogoutCheck(Uri _, {Map<String, String>? headers}) async {
    await heartbeat();
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(kPendingSignOut) ?? false) {
      final why = prefs.getString(kPendingSignOutWhy);
      final build = prefs.getString(kPendingSignOutBuild);
      if (!pendingSignOutValid(why: why, build: build, currentBuild: await _buildNumber())) {
        // 21 Oct (iPhone): a flag kept from before an app update / without a reason never signs out
        debugPrint('🚪 [SIGN-OUT] stale pending sign-out dropped (why=$why build=$build) — staying signed in');
        await clearPendingSignOut(prefs);
        return _ok({'items': []});
      }
      final ts = prefs.getString(kPendingSignOutAt) ?? DateTime.now().toUtc().toIso8601String();
      return _ok({
        'items': [
          {'id': ts, 'status': 'Requested', 'request_timestamp': ts}
        ]
      });
    }
    return _ok({'items': []});
  }

  /// Old updatelogout/put → nothing to send any more; clears the local flag.
  static Future<http.Response> legacyLogoutAck(Uri _, {Map<String, String>? headers, Object? body, Encoding? encoding}) async {
    final prefs = await SharedPreferences.getInstance();
    await clearPendingSignOut(prefs);
    return http.Response('', 204);
  }

  /// Old sessionrecovery/post (BEACON / HEARTBEAT / STATE / RESOLVE).
  static Future<http.Response> legacySessionRecovery(Uri _, {Map<String, String>? headers, Object? body, Encoding? encoding}) async {
    final b = _decodeBody(body);
    switch ((b['action'] ?? '').toString().toUpperCase()) {
      case 'HEARTBEAT':
        final beat = await heartbeat(force: true, lat: _d(b['lat']), lng: _d(b['lng']));
        return beat == null ? http.Response('{}', 503) : _ok({'status': 'SUCCESS'});
      case 'STATE':
        final cfg = await WfConfig.load(force: true);
        final s = cfg?['session'];
        if (s is! Map) return _ok({'status': 'SUCCESS', 'session_status': 'NONE'});
        final cin = DateTime.tryParse((s['clockInAt'] ?? '').toString());
        return _ok({
          'status': 'SUCCESS',
          'session_status': (s['status'] ?? '').toString().toUpperCase(),
          'install_id_out': (s['installId'] ?? '').toString(),
          'attendance_id_out': (s['sessionId'] ?? '').toString(),   // v10.5: the server's session id
          'on_break': s['onBreak'] == true ? 1 : 0,
          'clock_in_time': cin == null ? '' : DateFormat('yyyy-MM-dd HH:mm:ss').format(cin.toLocal()),
          'in_row_exists': 1,
          'out_row_exists': 0,
        });
      case 'RESOLVE':
        final sid = (b['attendance_id'] ?? '').toString();
        if ((b['resolution'] ?? '').toString().toUpperCase() == 'CLOSE' && sid.isNotEmpty) {
          final r = await closeForeignSession(sid);
          final gone = r.statusCode == 409 && const {'NOT_CLOCKED_IN', 'ALREADY_CLOCKED_OUT'}.contains(errorCode(r));   // already closed elsewhere
          return r.statusCode == 200 || gone ? _ok({'status': 'SUCCESS'}) : r;
        }
        return _ok({'status': 'SUCCESS'});
      default: // BEACON — clock-in/out already reach the server themselves
        return _ok({'status': 'SUCCESS'});
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // PUSH TOKEN  (§13)
  // ═══════════════════════════════════════════════════════════════════════════

  static Future<http.Response> pushToken(Uri _, {Map<String, String>? headers, Object? body, Encoding? encoding}) async {
    final b = _decodeBody(body);
    final token = (b['FCM_TOKEN'] ?? b['token'] ?? '').toString();
    if (token.isEmpty) return http.Response('', 400);
    return post('/push-token', {'token': token});
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CONFIG, old shape  (§6)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Drop-in for `http.get(url, headers:)` at the old settings call sites.
  /// Answers {"items":[...]} with the old column names, built from /config.
  static Future<http.Response> legacyGet(String kind, Uri _, {Map<String, String>? headers}) async {
    final cfg = await WfConfig.load();
    if (cfg == null) throw const SocketException('config unavailable');
    // Audit 23 Oct (SB-09): today / week / routes follow the company day, not the phone's
    return _ok({'items': WfConfig.legacyItems(kind, cfg, today: await WfConfig.companyToday())});
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// WfConfig — GET /config, cached for offline use, mapped to the old prefs
// ═════════════════════════════════════════════════════════════════════════════

class WfConfig {
  static const String _kConfig = 'wf_config';
  static const String _kEtag = 'wf_config_etag';
  static const String kEtag = _kEtag;   // F79: read by the heartbeat
  static const String _kFetchedAt = 'wf_config_fetched_at';

  /// When the phone last got /config from the server (a 304 counts: the copy was confirmed).
  static Future<DateTime?> fetchedAt() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return DateTime.tryParse(p.getString(_kFetchedAt) ?? '');
    } catch (_) {
      return null;
    }
  }

  /// Whether the company's selfie policy asks for a selfie at clock-in / clock-out
  /// (GET /config → selfie.clockIn / selfie.clockOut). Without a config yet: true.
  static Future<bool> selfieRequired({required bool clockIn}) async => selfieRuleAt(await cached(), DateTime.now(), clockIn: clockIn);

  /// Pure. Work-Force (28 Oct): the day's own shifts[].dayRules.selfie (the shift running at [now]),
  /// else the top-level selfie block (today's, for older builds). Without a config yet: true.
  static bool selfieRuleAt(Map<dynamic, dynamic>? cfg, DateTime now, {required bool clockIn}) {
    final shift = WfShiftClock.runningShift(now, (cfg?['shifts'] as List?) ?? const []);
    final dr = shift?['dayRules'];
    final day = dr is Map ? dr['selfie'] : null;
    final sp = day is Map ? day : cfg?['selfie'];
    if (sp is! Map) return true;
    return (clockIn ? sp['clockIn'] : sp['clockOut']) == true;
  }

  static bool _tzReady = false;

  /// v10.5 (audit MEDIUM): today's date in the COMPANY's time zone (/config company.timezone), for
  /// screens that ask the server for "a day" (team, Field Operations). The phone's own date can
  /// differ (allowed GCC zones, travel); without /config the phone's date.
  static Future<DateTime> companyToday() async {
    try {
      final zone = ((await cached())?['company'] as Map?)?['timezone']?.toString();
      if (zone != null && zone.isNotEmpty) {
        if (!_tzReady) {
          tz_data.initializeTimeZones();
          _tzReady = true;
        }
        // Contract (15 Oct): the SERVER's time (last heartbeat serverTime + elapsed), not the phone clock
        final n = tz.TZDateTime.from((await WfToday.companyNow()).toUtc(), tz.getLocation(zone));
        return DateTime(n.year, n.month, n.day);
      }
    } catch (_) {}
    return WfToday.companyToday();
  }

  static Future<Map<String, dynamic>?> cached() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kConfig);
      if (raw == null || raw.isEmpty) return null;
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?>? _inFlight;
  static bool _inFlightForced = false;
  static Future<Map<String, dynamic>?>? _forcedNext;

  /// Cached copy if younger than [maxAge]; otherwise GET /config with
  /// If-None-Match. Falls back to the cached copy when offline.
  static Future<Map<String, dynamic>?> load(
      {bool force = false, Duration maxAge = const Duration(minutes: 5)}) {
    final running = _inFlight;
    // 26 Oct (stale-data audit): a forced load never rides on a non-forced one already running
    // (that one may answer from the 5-min copy) — one forced load follows it; callers share it
    if (running != null && force && !_inFlightForced) {
      return _forcedNext ??= running
          .catchError((_) => null)
          .then((_) => load(force: true))
          .whenComplete(() => _forcedNext = null);
    }
    if (running != null) return running;
    _inFlightForced = force;
    return _inFlight = _load(force, maxAge).whenComplete(() => _inFlight = null);
  }

  /// 26 Oct (stale-data audit): pure — a 200 is a real change only when the body differs from the
  /// saved copy and the ETags (when both are known) differ too; an identical copy announces nothing
  /// (a screen that reloads /config on configChanged could otherwise loop).
  static bool configDiffers(String? oldBody, String newBody, String? oldEtag, String? newEtag) {
    if (oldBody == null || oldBody.isEmpty) return true;
    if (oldBody == newBody) return false;
    final a = (oldEtag ?? '').trim(), b = (newEtag ?? '').trim();
    if (a.isNotEmpty && b.isNotEmpty && a == b) return false;
    return true;
  }

  /// 26 Oct (stale-data audit): the company day (yyyy-MM-dd) applyToLegacyPrefs last ran for —
  /// cached_entry_time / cached_end_time are TODAY's shift, so a new day re-applies the kept copy.
  static const String kLegacyDay = 'wf_config_legacy_day';

  /// Pure: the legacy prefs must be written again for [today] (never written, or for another day).
  static bool legacyDayStale(String? savedDay, String today) => savedDay == null || savedDay != today;

  /// 26 Oct (stale-data audit): re-applies the kept /config when the company day changed since it
  /// was last applied (a 304, or the Home card's tick after midnight). True when it re-applied.
  /// Not while clocked in: a night shift running past midnight keeps its own times (the automatic
  /// clock-out follows /config shifts[] anyway); the first check after the clock-out applies it.
  static Future<bool> followCompanyDay({Map<String, dynamic>? cfg}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('isClockedIn') ?? false) return false;
      final today = await companyToday();
      if (!legacyDayStale(prefs.getString(kLegacyDay), WfToday.dayKey(today))) return false;
      final c = cfg ?? await cached();
      if (c == null) return false;
      await applyToLegacyPrefs(c, today: today);
      WfRefresh.configChanged();   // a new day: today's shift / overtime differ from yesterday's
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>?> _load(bool force, Duration maxAge) async {
    final prefs = await SharedPreferences.getInstance();
    final c = await cached();
    final fetched = DateTime.tryParse(prefs.getString(_kFetchedAt) ?? '');
    if (!force && c != null && fetched != null && DateTime.now().difference(fetched) < maxAge) {
      return c;
    }
    if (await WfAuth.token() == null) return c;
    try {
      final etag = prefs.getString(_kEtag);
      final r = await WfApi.get('/config',
          extra: (c != null && etag != null && etag.isNotEmpty) ? {'If-None-Match': etag} : null);
      if (r.statusCode == 304 && c != null) {
        await prefs.setString(_kFetchedAt, DateTime.now().toIso8601String());
        await followCompanyDay(cfg: c);   // 26 Oct (stale-data audit): same copy, maybe a new day
        return c;
      }
      if (r.statusCode == 200) {
        final cfg = Map<String, dynamic>.from(jsonDecode(r.body) as Map);
        final oldBody = prefs.getString(_kConfig), oldEtag = prefs.getString(_kEtag);
        final newEtag = r.headers['etag'] ?? (cfg['configVersion'] ?? '').toString();
        await prefs.setString(_kConfig, r.body);
        await prefs.setString(_kEtag, newEtag);
        await prefs.setString(_kFetchedAt, DateTime.now().toIso8601String());
        final oldEnd = prefs.getString('cached_end_time') ?? '';
        final oldEntry = prefs.getString('cached_entry_time') ?? '';
        final dayWas = prefs.getString(kLegacyDay);
        await applyToLegacyPrefs(cfg);
        await WfPolicy.reload();   // 26 Oct (stale-data audit): the rules' in-memory copy follows at once
        await WfUsage.load();   // Phase D (28 Oct): the "usage" switch
        await WfPerf.load();   // build 83 (§36): the "perf" switch and thresholds
        unawaited(WfTimekeeper.recheckRole());   // 26 Oct (stale-data audit): a Timekeeper role given back shows again
        // owner (17 Oct): open screens that show config data follow it — 26 Oct (stale-data audit):
        // only when the copy really changed (a screen reloading on it must not loop)
        if (configDiffers(oldBody, r.body, oldEtag, newEtag) || dayWas != prefs.getString(kLegacyDay)) {
          WfRefresh.configChanged();
        }
        // The shift changed on the server (e.g. while the employee is clocked in): tell the
        // clock-in screen the same way a push refresh does, so it re-schedules the automatic
        // clock-out at the new shift end (TimerCard._onFcmRefresh).
        final newEnd = prefs.getString('cached_end_time') ?? '';
        final newEntry = prefs.getString('cached_entry_time') ?? '';
        if ((newEnd != oldEnd || newEntry != oldEntry) && FcmService.isRegistered) {
          debugPrint('⏰ [WfConfig] shift changed $oldEntry–$oldEnd → $newEntry–$newEnd');
          FcmService.instance.lastRefresh.value = FcmRefreshEvent(
            at: DateTime.now(), reason: 'config', oldEndTime: oldEnd, newEndTime: newEnd, oldEntryTime: oldEntry, newEntryTime: newEntry);
        }
        return cfg;
      }
      return c;
    } catch (e) {
      debugPrint('⚠️ [WfConfig] load failed: $e');
      return c;
    }
  }

  // ── helpers ───────────────────────────────────────────────────────────────

  static String _hm(dynamic iso) {
    final d = DateTime.tryParse((iso ?? '').toString());
    return d == null ? '' : DateFormat('HH:mm').format(d.toLocal());
  }

  static const _dow = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
  static const _dayName = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  // Audit 23 Oct (SB-09): [today] = the company day (companyToday()); the phone date only as fallback
  static Map<String, dynamic>? todayShift(Map<String, dynamic> cfg, {DateTime? today}) {
    final todayStr = DateFormat('yyyy-MM-dd').format(today ?? DateTime.now());
    for (final s in (cfg['shifts'] as List? ?? const [])) {
      if (s is Map && s['date']?.toString() == todayStr) return Map<String, dynamic>.from(s);
    }
    return null;
  }

  /// v10.5 (audit MEDIUM): the location the employee picked (its id), preferred over a name match.
  static const String kSelectedLocationId = 'selected_location_uuid';

  /// Pure (MOBILE_API §6 / §7.1, 28 Oct): `employee.mustPickPlace` with geo-fencing and sites to choose
  /// from, and no chosen site that is one of them → the clock-in would be refused PLACE_REQUIRED.
  static bool placeMissing(Map<dynamic, dynamic>? cfg, String? pickedId) {
    final emp = cfg?['employee'];
    if (emp is! Map || emp['mustPickPlace'] != true) return false;
    final locs = (cfg?['locations'] as List?) ?? const [];
    if (locs.isEmpty) return false;   // nothing to choose from: the server decides
    return !locs.any((l) => l is Map && '${l['id']}' == (pickedId ?? ''));
  }

  static Future<Map<String, dynamic>?> locationByName(String name) async {
    final cfg = await cached();
    if (cfg == null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = prefs.getString(kSelectedLocationId);
      final picked = prefs.getString('selected_location_name') ?? '';
      if (id != null && id.isNotEmpty && picked.trim().toLowerCase() == name.trim().toLowerCase()) {
        for (final l in (cfg['locations'] as List? ?? const [])) {
          if (l is Map && '${l['id']}' == id) return Map<String, dynamic>.from(l);
        }
      }
    } catch (_) {}
    final n = name.trim().toLowerCase();
    Map<String, dynamic>? first;
    for (final l in (cfg['locations'] as List? ?? const [])) {
      if (l is! Map) continue;
      final m = Map<String, dynamic>.from(l);
      first ??= m;
      if (n.isNotEmpty &&
          ((m['name'] ?? '').toString().toLowerCase() == n || (m['code'] ?? '').toString().toLowerCase() == n)) {
        return m;
      }
    }
    return null;
  }

  static Map<String, dynamic> _legacyLocation(Map<String, dynamic> l) {
    final shape = (l['shape'] is Map) ? Map<String, dynamic>.from(l['shape'] as Map) : <String, dynamic>{};
    final type = (shape['type'] ?? 'circle').toString();
    double lat = 0, lng = 0, radius = 0;
    String coords = '';
    if (type == 'circle') {
      final c = shape['center'] is Map ? shape['center'] as Map : const {};
      lat = (c['lat'] as num?)?.toDouble() ?? 0;
      lng = (c['lng'] as num?)?.toDouble() ?? 0;
      radius = (shape['radiusM'] as num?)?.toDouble() ?? 0;
    } else if (type == 'polygon') {
      final pts = (shape['coordinates'] as List? ?? const []).whereType<Map>().toList();
      if (pts.isNotEmpty) {
        lat = pts.map((p) => (p['lat'] as num).toDouble()).reduce((a, b) => a + b) / pts.length;
        lng = pts.map((p) => (p['lng'] as num).toDouble()).reduce((a, b) => a + b) / pts.length;
      }
      coords = jsonEncode({'coordinates': pts});
    } else if (type == 'rectangle') {
      final ne = shape['ne'] is Map ? shape['ne'] as Map : const {};
      final sw = shape['sw'] is Map ? shape['sw'] as Map : const {};
      lat = (((ne['lat'] as num?) ?? 0) + ((sw['lat'] as num?) ?? 0)) / 2;
      lng = (((ne['lng'] as num?) ?? 0) + ((sw['lng'] as num?) ?? 0)) / 2;
      coords = jsonEncode({'ne': ne, 'sw': sw});
    }
    return {
      'location_id': l['id'],
      'location_code': l['code'],
      'location_name': l['name'],
      'building_office': l['building'] ?? '',
      'location_address': l['address'] ?? '',
      'lat_in': lat,
      'lng_in': lng,
      'radius': radius,
      'shape_type': type,
      'shape_coords': coords,
      'version_no': l['versionNo'],
    };
  }

  /// The old ORDS rows each old caller expects.
  static List<Map<String, dynamic>> legacyItems(String kind, Map<String, dynamic> cfg, {DateTime? today}) {
    final day = today ?? DateTime.now();   // Audit 23 Oct (SB-09): the company day when given
    final emp = cfg['employee'] is Map ? Map<String, dynamic>.from(cfg['employee'] as Map) : <String, dynamic>{};
    final shift = todayShift(cfg, today: day);
    final ot = cfg['overtime'] is Map ? cfg['overtime'] as Map : const {};
    final clockIn = cfg['clockIn'] is Map ? cfg['clockIn'] as Map : const {};
    final tracking = cfg['tracking'] is Map ? cfg['tracking'] as Map : const {};

    switch (kind) {
      case 'geofence':
        return (cfg['locations'] as List? ?? const [])
            .whereType<Map>()
            .map((l) => _legacyLocation(Map<String, dynamic>.from(l)))
            .toList();

      case 'gps_interval':
        return [
          {'post_interval_seconds': tracking['intervalSeconds'] ?? 30}
        ];

      case 'selfie_policy':
        final sp = cfg['selfie'] is Map ? cfg['selfie'] as Map : const {};
        return [
          {
            'shift_grace_time': '${sp['clockOutWindowMinutes'] ?? 0}',
            // v10.5 (audit 16): selfie.postShift, not clockOut (§30.5: now asked after every clock-out)
            'shift_notif_count': sp['postShift'] == true ? '1' : '0',
          }
        ];

      case 'presence':
        final p = cfg['presenceCheck'] is Map ? cfg['presenceCheck'] as Map : const {};
        return [
          {
            'notif_count': p['enabled'] == true ? (p['checksPerShift'] ?? 0) : 0,
            'notif_time': '${p['responseMinutes'] ?? 0}MIN',
            'emp_name': emp['name'] ?? '',
            'emp_id': emp['code'] ?? '',
          }
        ];

      case 'shift':
        final todayKey = DateTime(day.year, day.month, day.day);   // Audit 23 Oct (SB-09)
        final future = <int, Map<String, dynamic>>{};
        final past = <int, Map<String, dynamic>>{};
        for (final sh in (cfg['shifts'] as List? ?? const [])) {
          if (sh is! Map) continue;
          final date = DateTime.tryParse((sh['date'] ?? '').toString());
          if (date == null) continue;
          final breaks = (sh['breaks'] as List? ?? const []).whereType<Map>().toList();
          final working = (sh['kind'] ?? 'workday').toString() == 'workday';
          final row = <String, dynamic>{
            'day_of_week': _dow[date.weekday - 1],
            'is_working_day': working ? 'Yes' : 'No',
            'start_time': working ? _hm(sh['start']) : '',
            'end_time': working ? _hm(sh['end']) : '',
            'spans_midnight': sh['spansMidnight'] == true ? 'Yes' : 'No',
            'break_start': breaks.isNotEmpty ? (breaks.first['start'] ?? '').toString() : '',
            'break_end': breaks.isNotEmpty ? (breaks.first['end'] ?? '').toString() : '',
          };
          // Today onwards wins; yesterday only fills a missing weekday.
          if (date.isBefore(todayKey)) {
            past[date.weekday] = row;
          } else {
            future.putIfAbsent(date.weekday, () => row);
          }
        }
        past.forEach((k, v) => future.putIfAbsent(k, () => v));
        return future.values.toList();

      case 'routes':
        final todayStr = DateFormat('yyyy-MM-dd').format(day);   // Audit 23 Oct (SB-09)
        // v10.5 (audit 14): only routes allocated for today's weekday (days: 0 = Sunday; none = every day)
        final weekday = day.weekday % 7;
        bool today(dynamic days) => days is! List || days.isEmpty || days.map((e) => '$e').contains('$weekday');
        final allocated = (cfg['routes'] as List? ?? const []).whereType<Map>().map((r) {
          final stops = (r['stops'] as List? ?? const []).whereType<Map>().toList();
          // v10.5 (audit 14): start and end are the route's own origin / destination (§6); every
          // stop is a waypoint. Without them (older server) the first / last stop as before.
          final hasEnds = r['origin'] is Map && r['destination'] is Map;
          final o = hasEnds ? r['origin'] as Map : (stops.isNotEmpty ? stops.first : const {});
          final d = hasEnds ? r['destination'] as Map : (stops.length > 1 ? stops.last : o);
          final mid = hasEnds ? stops : (stops.length > 2 ? stops.sublist(1, stops.length - 1) : <Map>[]);
          final w = r['window'] is Map ? r['window'] as Map : const {};
          return <String, dynamic>{
            'route_id': r['id'],
            'route_name': r['name'],
            'route_desc': r['code'] ?? '',
            'route_status': 'Approved',
            'status': 'Approved',
            'route_date': todayStr,
            'start_time': w['start'] ?? '',
            'end_time': w['end'] ?? '',
            'travel_mode': r['travelMode'] ?? 'driving',
            'route_color': r['color'],
            'origin_lat': o['lat'],
            'origin_lng': o['lng'],
            'origin_address': o['address'] ?? '',
            'dest_lat': d['lat'],
            'dest_lng': d['lng'],
            'dest_address': d['address'] ?? '',
            'total_waypoints': mid.length,
            'waypoints': jsonEncode(mid
                .asMap()
                .entries
                .map((e) => {
              'lat': e.value['lat'],
              'lng': e.value['lng'],
              'waypoint_name': 'Stop ${e.key + 1}',
              'waypoint_address': e.value['address'] ?? '',
            })
                .toList()),
            'polyline': r['polyline'],
            'buffer_m': r['bufferM'],
            'days': r['days'],
          };
        }).toList();
        // route visits (Scheduler) use the geometry of any route; the allocation list only today's
        return [...allocated.where((r) => today(r['days'])), ...routeVisitRows(cfg, allocated)];

      case 'visits':
        final locs = <String, Map<String, dynamic>>{};
        for (final l in (cfg['locations'] as List? ?? const []).whereType<Map>()) {
          locs[(l['id'] ?? '').toString()] = _legacyLocation(Map<String, dynamic>.from(l));
        }
        final routeNames = <String, String>{
          for (final r in (cfg['routes'] as List? ?? const []).whereType<Map>()) (r['id'] ?? '').toString(): (r['name'] ?? '').toString(),
        };
        return (cfg['visits'] as List? ?? const []).whereType<Map>().map((v) {
          final loc = locs[(v['targetId'] ?? '').toString()] ?? const <String, dynamic>{};
          // v7.1: the place is the location's (or route's) name; v['name'] is the
          // schedule's title (e.g. "5"), shown under the place.
          final place = (loc['location_name'] ?? routeNames[(v['targetId'] ?? '').toString()] ?? '').toString();
          final title = (v['name'] ?? '').toString();
          return <String, dynamic>{
            ...loc,
            'schedule_no': v['id'],
            'schedule_code': v['scheduleCode'],
            'target': v['target'],            // v9.1: 'location' | 'route' (Locations vs Routes)
            'target_id': v['targetId'],
            'schedule_date': v['date'],
            'start_time': _hm(v['start']),
            'end_time': _hm(v['end']),
            'location_name': place.isNotEmpty ? place : title,
            'title': place.isNotEmpty && title != place ? title : '',
          };
        }).toList();

      case 'visit_status':
        return const []; // not on the new server; the screen falls back to its local status

      case 'employee':
        return [
          {
            'emp_id': null,
            'emp_code': emp['code'],
            'emp_name': emp['name'],
            'job': emp['designation'],
            'geo_fencing': emp['geofencing'] == false ? 'no' : 'yes',
            'company_code': (cfg['company'] is Map ? (cfg['company'] as Map)['code'] : null),
            'image_url': emp['photoUrl'],
            'END_TIME': shift == null ? '' : _hm(shift['end']),
            'ENTRY_TIME': shift == null ? '' : _hm(shift['start']),
            'OVER_TIME': (ot['enabled'] == true && emp['overtimeEligible'] != false) ? 'yes' : 'no',
            'SHIFT': (shift != null && shift['spansMidnight'] == true) ? 'Night' : 'Day',
            'ALLOW_CHECK_IN_BEFORE_SHIFT': '${clockIn['minutesBeforeShift'] ?? 0}MIN',
            'timekeeper': 'no',
          }
        ];
    }
    return const [];
  }

  /// Writes the values the old code reads from SharedPreferences.
  /// v9.1: planned visits to a ROUTE (Scheduler) show under Routes on their day.
  /// The route's stops come from /config.routes when the route is also allocated;
  /// otherwise the row has the name, day and window only ("Scheduled", no navigation).
  static List<Map<String, dynamic>> routeVisitRows(Map<String, dynamic> cfg, List<Map<String, dynamic>> allocated) {
    final byId = {for (final r in allocated) '${r['route_id']}': r};
    return (cfg['visits'] as List? ?? const []).whereType<Map>().where((v) => v['target'] == 'route').map((v) {
      final base = byId['${v['targetId']}'];
      return <String, dynamic>{
        ...?base,
        'route_id': v['targetId'],
        'route_name': base?['route_name'] ?? v['name'] ?? 'Route',
        'route_desc': [v['scheduleCode'], if (base != null && v['name'] != null && v['name'] != base['route_name']) v['name']].whereType<Object>().join(' · '),
        'route_status': base == null ? 'Scheduled' : 'Approved',
        'status': base == null ? 'Scheduled' : 'Approved',
        'route_date': v['date'],
        'start_time': _hm(v['start']),
        'end_time': _hm(v['end']),
        'schedule_no': v['id'],
        'schedule_code': v['scheduleCode'],
      };
    }).toList();
  }

  /// E2E 21 Nov: whether a clock-out selfie is asked (read by LocationMonitorService).
  static const String kSelfieOutRequired = 'wf_selfie_out_required';

  static Future<void> applyToLegacyPrefs(Map<String, dynamic> cfg, {DateTime? today}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // 26 Oct (stale-data audit): today's shift by the company day, not the phone's date
      final day = today ?? await companyToday();
      final e = legacyItems('employee', cfg, today: day).first;

      // E2E 21 Nov: the native shift-end clock-out asked for a selfie although the company asks
      // none at clock-out — it reads this now (the running shift's rule, else the company's)
      await prefs.setBool(kSelfieOutRequired, selfieRuleAt(cfg, DateTime.now(), clockIn: false));
      if ((e['ENTRY_TIME'] as String).isNotEmpty) await prefs.setString('cached_entry_time', e['ENTRY_TIME'] as String);
      if ((e['END_TIME'] as String).isNotEmpty) await prefs.setString('cached_end_time', e['END_TIME'] as String);
      await prefs.setString('cached_overtime', e['OVER_TIME'] as String);
      await prefs.setString('cached_shift', e['SHIFT'] as String);
      await prefs.setString('cached_shift_type', e['SHIFT'] == 'Night' ? 'Night Shift' : 'Day Shift');
      await prefs.setString('cached_allow_check_in_before_shift', e['ALLOW_CHECK_IN_BEFORE_SHIFT'] as String);
      await prefs.setString('geoFencing', e['geo_fencing'] as String);
      await WfCompanyDemo.note(cfg['company']);   // §33: /config.company.demo
      await SecureScreen.applyConfig(prefs, cfg);   // owner 18 / 23 Nov (build 97): allow screenshots, every screen

      final interval = legacyItems('gps_interval', cfg).first['post_interval_seconds'];
      // v10.2 (D-100): never below 10 s
      if (interval is num && interval > 0) await prefs.setInt('gps_post_interval_seconds', interval < 10 ? 10 : interval.toInt());
      // Read by LocationBulkTracker: batch upload interval and the weakest fix accepted.
      final tracking = cfg['tracking'];
      if (tracking is Map) {
        final every = tracking['uploadEverySeconds'];
        if (every is num && every >= 10) await prefs.setInt('wf_upload_every_seconds', every.toInt());
        // v10.2 (§21.1): movement gate, turns and the heartbeat while standing still
        final minD = tracking['minDistanceM'], turn = tracking['turnDegrees'], beat = tracking['heartbeatSeconds'];
        if (minD is num && minD >= 0) await prefs.setDouble('wf_tracking_min_distance_m', minD.toDouble());
        if (turn is num && turn > 0) await prefs.setDouble('wf_tracking_turn_degrees', turn.toDouble());
        if (beat is num && beat >= 10) await prefs.setInt('wf_tracking_heartbeat_seconds', beat.toInt());
        final maxAcc = tracking['maxAccuracyM'];
        if (maxAcc is num && maxAcc > 0) await prefs.setDouble('wf_max_accuracy_m', maxAcc.toDouble());
      }

      final sites = legacyItems('geofence', cfg);
      await prefs.setString('cached_locations', jsonEncode(sites));
      // Owner (17 Oct): a removed site is removed from the phone too; a changed one follows
      if (cfg['locations'] is List) await WfRefresh.reconcileSite(prefs, sites);
      // Owner (17 Oct): name / designation follow the portal without a new sign-in
      if (cfg['employee'] is Map) await WfRefresh.applyProfile(prefs, cfg['employee'] as Map);

      final schedule = <String, dynamic>{};
      for (final r in legacyItems('shift', cfg)) {
        final i = WfConfig._dow.indexOf(r['day_of_week'] as String);
        if (i < 0) continue;
        schedule[_dayName[i]] = {
          'working': r['is_working_day'],
          'start_time': r['start_time'],
          'end_time': r['end_time'],
          'spans_midnight': r['spans_midnight'],
          'break_start': r['break_start'],
          'break_end': r['break_end'],
        };
      }
      if (schedule.isNotEmpty) await prefs.setString('cached_shift_schedule', jsonEncode(schedule));
      // Owner (17 Oct): no shift any more → the old saved times go too (before the clock is re-armed)
      await WfRefresh.reconcileShift(prefs, cfg, today: day);
      await prefs.setString(kLegacyDay, WfToday.dayKey(day));   // 26 Oct (stale-data audit)

      // v10.5 (audit 11): the open session's automatic clock-out follows the new shift times
      unawaited(WfShiftClock.arm());

      final allowed = (cfg['company'] is Map ? (cfg['company'] as Map)['allowedTimezones'] : null);
      if (allowed is List) await prefs.setStringList('wf_allowed_timezones', allowed.map((e) => e.toString()).toList());

      // v9.5: the employee identity for local ids and client refs (also for phones signed in before 9.5)
      final emp = cfg['employee'];
      if (emp is Map && emp['id'] != null) await WfIds.set('${emp['id']}', emp['code']?.toString());

      // v10.4 (§23.1): ID and phone formats of the company's country (kept for offline forms)
      await WfIdentity.apply(cfg['identity']);

      // v10.3 (D-101): how the app connects (API address, live feed, intervals) — kept for offline restarts
      await WfNetwork.apply(cfg['network']);

      // v10.2 (D-100): the travel the server has running (when nothing of ours is waiting)
      final travel = cfg['travel'];
      if (travel is Map) await WfTravel.applyServer(travel['current']);

      final features = cfg['features'];
      if (features is Map) {
        await prefs.setString('wf_features', jsonEncode(features));
        await WfModules.apply(features);   // v8.1: shops / crm / timekeeper only from /config
      }
      final app = cfg['app'];
      if (app is Map) await prefs.setString('wf_app_version_control', jsonEncode(app));
    } catch (e) {
      debugPrint('⚠️ [WfConfig] applyToLegacyPrefs: $e');
    }
  }
}


/// A position for a clock event (see WfApi._fixFor).
class _Fix {
  final double lat;
  final double lng;
  final double? accuracy;
  final bool? mock;   // null = the phone could not tell (D-173)
  /// E2E 21 Nov: seconds from the fix's own time to the punch, when known (0 = fresh).
  final int? ageS;
  const _Fix(this.lat, this.lng, this.accuracy, this.mock, [this.ageS]);
}


// ═════════════════════════════════════════════════════════════════════════════
// STAGE 2 — employee self-service (Mobile API §17, D-87)
//
//   Leave (full day / half day), loans & salary advances, expense claims and
//   the employee's inbox. Requests are decided by HR in the company portal;
//   the app shows the state (pending → approved | rejected; withdrawn by the
//   employee while pending; cancelled by HR; paid / repaid via payroll) and
//   the approval history.
//
//   Every create sends a clientRef made ONCE per draft (WfSelf.newDraftRef):
//   sending the same draft again returns the first request (duplicate: true),
//   so a timeout can simply be retried.
// ═════════════════════════════════════════════════════════════════════════════

/// A refused call: HTTP status + the server's {code, message}.
class WfApiError implements Exception {
  final int status;
  final String code;
  final String message;
  /// v10.4: the field the server named (400 VALIDATION_FAILED fields[0].path), e.g. ownerCnic.
  final String? field;
  /// v10.8: the whole error body when a screen needs more (CRM 409 POSSIBLE_DUPLICATE candidates).
  final Map<String, dynamic>? data;
  /// owner (19 Oct, errors): true when [message] is the server's text (shown only for the codes
  /// WfErrors allows); app-made refusals keep false.
  final bool fromServer;
  final String? _ref;
  const WfApiError(this.status, this.code, this.message, {this.field, this.data, this.fromServer = false, String? referenceId})
      : _ref = referenceId;
  /// owner (19 Oct, errors): the server's ERR-XXXXXX of a 5xx ({code, message, referenceId}).
  String? get referenceId => _ref ?? WfErrors.referenceIn(data);
  @override
  String toString() => message;
}

/// Company plan switches from /config.features (hide what the plan does not have).
class WfFeatures {
  static Future<Map<String, dynamic>> all() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('wf_features');
      if (raw != null) {
        final j = jsonDecode(raw);
        if (j is Map) return Map<String, dynamic>.from(j);
      }
    } catch (_) {}
    return const {};
  }

  /// Leave / loans / expenses default to hidden until /config says otherwise;
  /// the inbox defaults to shown.
  static Future<bool> on(String key) async {
    final f = await all();
    if (!f.containsKey(key)) return key == 'notifications';
    return f[key] == true;
  }
}

/// Unread inbox count for the bell (from /heartbeat and the inbox calls).
class WfInbox {
  static final ValueNotifier<int> unread = ValueNotifier<int>(0);
  static void setUnread(dynamic v) {
    final n = v is int ? v : int.tryParse('${v ?? ''}');
    if (n != null && n >= 0) unread.value = n;
  }
}

/// v10.5 (audit MEDIUM): one clientRef per draft — but a NEW one when the employee changed the
/// request after a failed attempt (the server would otherwise return the first version).
class WfDraft {
  String ref = WfApi.newRef();
  String? _tried;
  String refFor(List<Object?> fields) {
    final k = jsonEncode(fields.map((f) => f is DateTime ? f.toIso8601String() : f).toList());
    if (_tried != null && _tried != k) ref = WfApi.newRef();
    _tried = k;
    return ref;
  }
}

class WfSelf {
  WfSelf._();

  /// One per draft: keep it until the request is accepted, then make a new one.
  static String newDraftRef() => WfApi.newRef();

  /// v10.5 (audit MEDIUM): "Already sent as <code>" when the server answered with the original
  /// record of this clientRef (duplicate: true, §24); otherwise [fresh].
  static String sentText(Map<String, dynamic> r, String fresh) =>
      r['duplicate'] == true ? 'Already sent as ${r['code'] ?? 'an earlier request'} — nothing new was created.' : fresh;


  static Map<String, dynamic> _json(http.Response r) {
    dynamic j;
    try {
      j = r.body.isEmpty ? {} : jsonDecode(r.body);
    } catch (_) {
      j = {};
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{'items': j};
    }
    final code = j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}';
    var msg = j is Map && j['message'] != null ? j['message'].toString() : '';
    if (j is Map && j['message'] is List) msg = (j['message'] as List).join('\n');
    if (msg.isEmpty) {
      msg = switch (r.statusCode) {
        401 => 'Please sign in again.',
        403 => 'This is not part of your company’s plan.',
        404 => 'Not found.',
        423 => 'Your company account is on hold. Please contact your HR.',
        426 => 'Please update the app.',
        _ => 'Something went wrong (${r.statusCode}). Please try again.',
      };
    }
    throw WfApiError(r.statusCode, code, msg, fromServer: true, referenceId: WfErrors.referenceIn(j));
  }

  static Future<Map<String, dynamic>> _get(String path) async => _json(await WfApi.get(path));
  static Future<Map<String, dynamic>> _post(String path, [Object? body]) async => _json(await WfApi.post(path, body ?? {}));

  /// Audit 2: a path id is URL-encoded (a stray "/", "?" or "#" can never change the route).
  static String _p(String id) => Uri.encodeComponent(id);

  static String _q(Map<String, String?> q) {
    final parts = q.entries.where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}').toList();
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  static String day(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  // ── leave ────────────────────────────────────────────────────────────────
  /// {leaveYear, today, types:[{id, code, name, nameAr, color, description, isPaid,
  ///  allowHalfDay, document:{required: never|always|above_days, aboveDays}, balance}]}
  static Future<Map<String, dynamic>> leaveTypes() => _get('/leave/types');

  /// dayPart: full | first_half | second_half →
  /// {days:[{date, fraction, kind, holiday}], total, isPaid, documentRequired, balance, warnings}
  /// 6 Nov (§17.1, server 1.32): leaveTypeId may be null for a half day (the approver settles it);
  /// the answer adds halfTimes {start, mid, end} and isPaid is null for a half day without a type.
  static Future<Map<String, dynamic>> leavePreview({String? leaveTypeId, required DateTime from, required DateTime to, String dayPart = 'full'}) =>
      _post('/leave/preview', {if (leaveTypeId != null) 'leaveTypeId': leaveTypeId, 'from': day(from), 'to': day(to), 'dayPart': dayPart});

  static Future<Map<String, dynamic>> leaveCreate({required String clientRef, String? leaveTypeId, required DateTime from,
      required DateTime to, String dayPart = 'full', required String reason, String? documentFileId}) =>
      _post('/leave', {'clientRef': clientRef, if (leaveTypeId != null) 'leaveTypeId': leaveTypeId, 'from': day(from), 'to': day(to), 'dayPart': dayPart,
        'reason': reason, 'documentFileId': documentFileId});

  /// {summary:{total, pending, approved, rejected, approvedDays, pendingDays}, items:[…]}
  static Future<Map<String, dynamic>> leaveList({String? state, String? year}) => _get('/leave${_q({'state': state, 'year': year})}');
  static Future<Map<String, dynamic>> leaveGet(String id) => _get('/leave/${_p(id)}');
  static Future<Map<String, dynamic>> leaveWithdraw(String id, {String? reason}) => _post('/leave/${_p(id)}/withdraw', {'reason': reason});

  // ── loans and salary advances ────────────────────────────────────────────
  /// {currency, decimals, requestsOpen, basicSalary, advance:{maxAmount, percentOfBasic, installments},
  ///  loan:{maxAmount, monthsOfBasic, maxInstallments}, maxOpen, open, canRequest, blockedReason, firstMonth}
  static Future<Map<String, dynamic>> loanRules() => _get('/loans/rules');

  /// kind: loan | advance (an advance is one instalment). amount as text, e.g. "15000".
  static Future<Map<String, dynamic>> loanCreate({required String clientRef, required String kind, required String amount,
      int? installments, String? startMonth, required String reason}) =>
      _post('/loans', {'clientRef': clientRef, 'kind': kind, 'amount': amount, 'installments': kind == 'advance' ? 1 : installments,
        'startMonth': startMonth, 'reason': reason});

  /// {summary:{total, pending, pendingAmount, approvedAmount, rejectedAmount, outstanding, currency}, items:[…]}
  static Future<Map<String, dynamic>> loanList({String? state}) => _get('/loans${_q({'state': state})}');
  static Future<Map<String, dynamic>> loanGet(String id) => _get('/loans/${_p(id)}');
  static Future<Map<String, dynamic>> loanWithdraw(String id, {String? reason}) => _post('/loans/${_p(id)}/withdraw', {'reason': reason});

  // ── expense claims ───────────────────────────────────────────────────────
  /// {currency, categories:[{id, code, name, nameAr, limitPerLine, receipt:{required: never|always|above_amount, aboveAmount}}]}
  static Future<Map<String, dynamic>> expenseCategories() => _get('/expenses/categories');

  /// lines: [{categoryId, date: DateTime, description, amount: "1200", receiptFileId?}]
  static Future<Map<String, dynamic>> expenseCreate({required String clientRef, required String title, required List<Map<String, dynamic>> lines}) =>
      _post('/expenses', {
        'clientRef': clientRef,
        'title': title,
        'lines': [
          for (final l in lines)
            {'categoryId': l['categoryId'], 'date': l['date'] is DateTime ? day(l['date'] as DateTime) : l['date'], 'description': l['description'],
              'amount': l['amount'], 'receiptFileId': l['receiptFileId']},
        ],
      });

  /// {summary:{total, pending, pendingAmount, approvedAmount, paidAmount, rejectedAmount, currency}, items:[…]}
  static Future<Map<String, dynamic>> expenseList({String? state}) => _get('/expenses${_q({'state': state})}');
  static Future<Map<String, dynamic>> expenseGet(String id) => _get('/expenses/${_p(id)}');
  static Future<Map<String, dynamic>> expenseWithdraw(String id, {String? reason}) => _post('/expenses/${_p(id)}/withdraw', {'reason': reason});

  // ── files: receipts and leave documents (PDF / JPEG / PNG ≤ 5 MB) ────────
  /// kind: expense_receipt | leave_document | complaint_file | visit_photo. Returns the fileId.
  static Future<String> uploadDocument(Uint8List bytes, {required String kind, required String fileName}) async {
    if (bytes.length > 5 * 1024 * 1024) throw const WfApiError(413, 'FILE_TOO_LARGE', 'The file must be 5 MB or smaller.');
    if (await WfApi.consentPending()) {
      throw const WfApiError(409, 'CONSENT_REQUIRED', 'Please accept the location and selfie notice to continue.');
    }
    final h = await WfAuth.headers();
    h.remove('Content-Type');
    final req = http.MultipartRequest('POST', Uri.parse('${WfApi.base}/files'))
      ..headers.addAll(h)
      ..fields['kind'] = kind
      ..fields['clientRef'] = WfApi.newRef()
      ..fields['at'] = WfApi.utcIso(DateTime.now());
    req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: fileName));
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 90))).timeout(const Duration(seconds: 90));
    } on TimeoutException {
      throw const SocketException('timeout');
    } on http.ClientException catch (e) {
      throw SocketException(e.message);
    }
    final j = _json(r);
    return j['fileId'].toString();
  }

  /// The employee's own leave document / receipt: (bytes, content type).
  static Future<(Uint8List, String)> download(String path) async {
    final r = await WfApi.get(path);
    if (r.statusCode != 200) _json(r);
    return (r.bodyBytes, r.headers['content-type'] ?? 'application/octet-stream');
  }

  static Future<(Uint8List, String)> leaveDocument(String id) => download('/leave/${_p(id)}/document');
  static Future<(Uint8List, String)> expenseReceipt(String id, int lineNo) => download('/expenses/${_p(id)}/receipts/$lineNo');

  // ── inbox ────────────────────────────────────────────────────────────────
  /// {unread, items:[{id, kind, event, title, body, refType, refId, at, readAt}]}
  /// v10.5 (§24): paging with `before` AND `beforeId` (two notices of the same moment are never skipped).
  static Future<Map<String, dynamic>> notifications({bool unreadOnly = false, String? before, String? beforeId, int limit = 50}) async {
    final j = await _get('/notifications${_q({'unread': unreadOnly ? 'true' : null, 'before': before, 'beforeId': beforeId, 'limit': '$limit'})}');
    if (j['_cached'] != true) WfInbox.setUnread(j['unread']);   // 26 Oct (stale-data audit): an offline copy never sets the bell
    return j;
  }

  static Future<void> markRead(List<String> ids) async {
    if (ids.isEmpty) return;
    final j = await _post('/notifications/read', {'ids': ids});
    WfInbox.setUnread(j['unread']);
  }

  static Future<void> markAllRead() async {
    final j = await _post('/notifications/read-all');
    WfInbox.setUnread(j['unread']);
  }

  // ══ v7 (owner 2026-09-30): the rest of the self-service on our server ═══

  // ── profile (replaces empinfo/get) ───────────────────────────────────────
  /// {id, code, name, nameAr, designation, department, branch, company, managerName, hiringDate,
  ///  employmentType, phone, email, idType, idNumber (masked), emergency…, photoUrl, teams:[…]}
  static Future<Map<String, dynamic>> me() => _get('/me');

  /// v8.1: POST /auth/password (204). The server checks the rules and answers with a message.
  static Future<void> changePassword({required String current, required String next}) async {
    _json(await WfApi.post('/auth/password', {'current': current, 'next': next}));
  }

  // ── my attendance (§18.9) ────────────────────────────────────────────────
  /// {from, to, summary:{days, present, late, absent, leave, workedMinutes, overtimeMinutes}, items:[{date, status, clockIn, clockOut, workedMinutes, lateMinutes, late, earlyMinutes, overtimeMinutes, overtimeStatus, events}]}
  static Future<Map<String, dynamic>> attendanceHistory({DateTime? from, DateTime? to}) =>
      _get('/attendance/history${_q({'from': from == null ? null : day(from), 'to': to == null ? null : day(to)})}');

  /// Owner (15 Oct): one day in full — clockSessions[] (wf_day_sessions.dart) plus the day totals.
  static Future<Map<String, dynamic>> attendanceDay(DateTime date) => _get('/me/day/${day(date)}');

  // ── payslips (replaces salaryslip/get) ───────────────────────────────────
  /// {items:[{runId, month, runType, status, currency, gross, deductions, net, lockedAt, paidAt}]}
  static Future<Map<String, dynamic>> payslips() => _get('/payslips');
  /// {month, currency, gross, deductions, net, days:{…}, snapshot:{…}, lines:[{kind, label, amount, quantity}]}
  static Future<Map<String, dynamic>> payslip(String runId) => _get('/payslips/${_p(runId)}');
  static Future<(Uint8List, String)> payslipPdf(String runId) => download('/payslips/${_p(runId)}/pdf');

  // ── complaints (HR cases; replaces gpscomplaint/post) ────────────────────
  /// type: grievance | harassment (always confidential) | payroll_query | attendance_query | service_request
  static Future<Map<String, dynamic>> complaintCreate({required String clientRef, required String type, required String subject,
          required String description, DateTime? incidentDate, List<String> fileIds = const []}) =>
      _post('/complaints', {
        'clientRef': clientRef, 'type': type, 'subject': subject, 'description': description,
        if (incidentDate != null) 'incidentDate': day(incidentDate), if (fileIds.isNotEmpty) 'fileIds': fileIds,
      });
  /// {summary:{total, open, resolved, cancelled}, items:[{id, code, type, subject, status, confidential, resolution, submittedAt, history:[…]}]}
  static Future<Map<String, dynamic>> complaints() => _get('/complaints');
  static Future<Map<String, dynamic>> complaint(String id) => _get('/complaints/${_p(id)}');

  // ── suggestions (replaces gpssuggestion/post) ────────────────────────────
  /// category: workplace | process | safety | wellbeing | customer | other
  static Future<Map<String, dynamic>> suggestionCreate({required String clientRef, required String category, required String text, bool anonymous = false}) =>
      _post('/suggestions', {'clientRef': clientRef, 'category': category, 'text': text, 'anonymous': anonymous});
  /// {items:[{id, code, category, text, status, response, decidedAt, submittedAt}]} (own, not anonymous ones)
  static Future<Map<String, dynamic>> suggestions() => _get('/suggestions');

  // ── news and policies (replaces gpsnew/get) ──────────────────────────────
  /// {unread, toAcknowledge, items:[{id, code, kind, title, titleAr, preview, pinned, requiresAck, publishedAt, hasFile, readAt, acknowledgedAt}]}
  /// Run 2 (F47): the last list per kind is kept and shown offline ('_cached': true).
  static Future<Map<String, dynamic>> announcements({String? kind}) async {
    final key = 'wf_ann_cache_${kind ?? 'all'}';
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = await _get('/announcements${_q({'kind': kind})}');
      await prefs.setString(key, jsonEncode(j));
      return j;
    } catch (e) {
      if (e is WfApiError) rethrow;   // a real refusal is not hidden behind an old copy
      final raw = prefs.getString(key);
      if (raw == null) rethrow;
      return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true};
    }
  }
  /// Opening one marks it read. {…, body, bodyAr, fileName, fileType}
  static Future<Map<String, dynamic>> announcement(String id) => _get('/announcements/${_p(id)}');
  static Future<Map<String, dynamic>> announcementAck(String id) => _post('/announcements/${_p(id)}/acknowledge');
  static Future<(Uint8List, String)> announcementFile(String id) => download('/announcements/${_p(id)}/file');

  // ── my team (leaders; replaces attendanceanalytics / gpsattendancereport) ─
  /// {date, summary:{total, present, late, absent, onLeave, notIn, off, onDuty}, items:[{id, code, name, designation, state, clockIn, clockOut, lateMinutes, onDuty, lastContactAt, battery}]}
  static Future<Map<String, dynamic>> team({DateTime? date}) => _get('/team${_q({'date': date == null ? null : day(date)})}');

  // ── planned visits: the result (visitId from /config visits[].id) ────────
  /// outcome: done | not_done | rescheduled (reason required unless done); photos via uploadDocument(kind: 'visit_photo')
  static Future<Map<String, dynamic>> visitResult({required String visitId, required String clientRef, required String outcome, String? reason,
          String? notes, List<String> photoFileIds = const [], double? lat, double? lng, DateTime? at}) =>
      _post('/visits/${Uri.encodeComponent(visitId)}/result', {
        'clientRef': clientRef, 'outcome': outcome, if (reason != null && reason.isNotEmpty) 'reason': reason,
        if (notes != null && notes.isNotEmpty) 'notes': notes, if (photoFileIds.isNotEmpty) 'photoFileIds': photoFileIds,
        'at': WfApi.utcIso(at ?? DateTime.now()), if (lat != null) 'lat': lat, if (lng != null) 'lng': lng,   // v10.5: the time of the tap
      });
}


// ═════════════════════════════════════════════════════════════════════════════
// WfGeo — map services through OUR server only (Mobile API §18.10, v7).
// The app never calls Nominatim, OSRM or the phone's platform geocoder.
// ═════════════════════════════════════════════════════════════════════════════
class WfGeoPlace {
  final double lat;
  final double lng;
  final String name;
  final String address;
  final bool exhausted;   // the company's map actions are used up: address = coordinates
  const WfGeoPlace(this.lat, this.lng, this.name, this.address, {this.exhausted = false});
  static String coords(double lat, double lng) => '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}';
}

class WfRoute {
  final List<List<double>> path;   // [lat, lng] pairs
  final double distanceM;
  final double durationS;
  const WfRoute(this.path, this.distanceM, this.durationS);
}

class WfGeo {
  /// v10.5 (audit MEDIUM): "open in a maps app" without Google — the phone's map app via a geo:
  /// link (any installed app), else OpenStreetMap in the browser.
  /// Run 2 (F44): [label] names the pin — without it the map app labelled the nearest business
  /// ("Roasters Coffee house" for the KFC site).
  static Uri mapLink(dynamic lat, dynamic lng, [String? label]) => Uri.parse(
      'geo:$lat,$lng?q=$lat,$lng${label == null || label.trim().isEmpty ? '' : '(${Uri.encodeComponent(label.trim())})'}');
  static Uri osmLink(dynamic lat, dynamic lng) => Uri.parse('https://www.openstreetmap.org/?mlat=$lat&mlon=$lng#map=17/$lat/$lng');

  /// v10.5 (audit 14): the route line the server sends in /config (Google encoded polyline,
  /// precision 5) → [[lat, lng], …]. Drawing it costs no metered directions call.
  static List<List<double>> decodePolyline(String? encoded) {
    final out = <List<double>>[];
    if (encoded == null || encoded.isEmpty) return out;
    int index = 0, lat = 0, lng = 0;
    try {
      while (index < encoded.length) {
        for (var k = 0; k < 2; k++) {
          int shift = 0, result = 0, b;
          do {
            b = encoded.codeUnitAt(index++) - 63;
            result |= (b & 0x1f) << shift;
            shift += 5;
          } while (b >= 0x20);
          final d = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
          if (k == 0) { lat += d; } else { lng += d; }
        }
        out.add([lat / 1e5, lng / 1e5]);
      }
    } catch (_) {
      return const [];
    }
    return out;
  }

  WfGeo._();
  static final Map<String, WfGeoPlace> _memo = {};

  /// POST /geo/reverse. Offline or refused → the coordinates as the address (never throws).
  static Future<WfGeoPlace> reverse(double lat, double lng) async {
    final key = '${lat.toStringAsFixed(4)},${lng.toStringAsFixed(4)}';
    final hit = _memo[key];
    if (hit != null) return hit;
    final fallback = WfGeoPlace(lat, lng, '', WfGeoPlace.coords(lat, lng), exhausted: true);
    if (lat == 0 && lng == 0) return fallback;
    try {
      final r = await WfApi.post('/geo/reverse', {'lat': lat, 'lng': lng}).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return fallback;
      final j = jsonDecode(r.body) as Map;
      final exhausted = j['exhausted'] == true;
      final addr = (j['address'] ?? '').toString();
      final p = WfGeoPlace(lat, lng, (j['name'] ?? '').toString(), exhausted || addr.isEmpty ? WfGeoPlace.coords(lat, lng) : addr,
          exhausted: exhausted);
      if (!exhausted) _memo[key] = p;
      return p;
    } catch (_) {
      return fallback;
    }
  }

  /// POST /geo/directions (2–27 points). mode: driving | walking | bicycle | two_wheeler.
  /// Throws WfApiError (e.g. 409 GEOFENCING_ACTIONS_EXHAUSTED) or SocketException.
  static Future<WfRoute> directions(List<List<double>> points, {String mode = 'driving'}) async {
    final r = await WfApi.post('/geo/directions', {
      'points': [for (final p in points) {'lat': p[0], 'lng': p[1]}],
      'mode': mode,
    }).timeout(const Duration(seconds: 25));
    final j = WfSelf._json(r);
    return WfRoute(
      [for (final p in (j['path'] as List? ?? const [])) [(p[0] as num).toDouble(), (p[1] as num).toDouble()]],
      (j['distanceM'] as num?)?.toDouble() ?? 0,
      (j['durationS'] as num?)?.toDouble() ?? 0,
    );
  }

  /// OSRM-style profile names used by the old screens → our travel modes.
  static String modeOf(String profile) => switch (profile) {
        'foot' || 'walking' || 'walk' => 'walking',
        'bike' || 'bicycle' || 'cycling' => 'bicycle',
        'motorbike' || 'two_wheeler' => 'two_wheeler',
        _ => 'driving',
      };
}


/// One opened map (Mobile API §12): which tiles to show and how to fetch them.
class WfMapSession {
  final String provider;          // osm (v10.4: OpenStreetMap only)
  final String? osmReason;        // null | exhausted | no_key | osm_only (v10.4: always OpenStreetMap)
  final String tileUrl;           // our server's tile address (Authorization header required)
  final Map<String, String> headers;
  final double? homeLat, homeLng;
  final bool offline;             // /maps/open failed: only tiles already cached on the phone show
  const WfMapSession(this.provider, this.osmReason, this.tileUrl, this.headers, this.homeLat, this.homeLng,
      {this.offline = false});

  /// The short note under the map (null = nothing to say).
  String? get note => offline
      ? 'Offline — showing map areas already saved on this phone.'
      : osmReason == 'exhausted'
          ? 'Your company\'s map views for this month are used up — showing the basic map.'
          : null;
}

/// Maps through OUR server only (§12): POST /maps/open once per opened map screen
/// (one map action, like the portal), tiles from /maps/tiles/{z}/{x}/{y}.png with the
/// sign-in token. The phone never calls a map service itself. v10.4 (§23.2): OpenStreetMap
/// only — every map draws with flutter_map and our server's tile proxy; no Google SDK.
class WfMaps {
  WfMaps._();
  static const String _tilePath = '/maps/tiles/{z}/{x}/{y}.png';

  static Future<WfMapSession> open() async {
    final h = await WfAuth.headers();
    final headers = <String, String>{if (h['Authorization'] != null) 'Authorization': h['Authorization']!};
    final fallbackUrl = '${WfApi.base}$_tilePath';
    try {
      final r = await WfApi.post('/maps/open', {}).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return WfMapSession('osm', null, fallbackUrl, headers, null, null, offline: true);
      final j = jsonDecode(r.body) as Map;
      final home = j['home'] is Map ? j['home'] as Map : const {};
      final url = (j['tileUrl'] is String && (j['tileUrl'] as String).startsWith(WfApi.base)) ? j['tileUrl'] as String : fallbackUrl;
      return WfMapSession('${j['provider'] ?? 'osm'}', j['osmReason']?.toString(), url, headers,
          (home['lat'] as num?)?.toDouble(), (home['lng'] as num?)?.toDouble());
    } catch (_) {
      return WfMapSession('osm', null, fallbackUrl, headers, null, null, offline: true);
    }
  }
}

/// App updates (v7): from /config app.latestBuild / storeUrl. 28 Oct: Google Play itself is asked
/// too (WfPlayUpdate, forced update); /config.update is the "update by …" banner.
class WfAppVersion {
  WfAppVersion._();
  static Future<Map<String, dynamic>> _app() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('wf_app_version_control');
      if (raw != null) return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
    return const {};
  }
  static Future<bool> updateAvailable(int currentBuild) async {
    final latest = (await _app())['latestBuild'];
    return latest is num && latest > currentBuild;
  }
  /// v10.5 (§11): an update is REQUIRED only below `minimumBuild` once `forceFrom` has passed
  /// (the server then answers 426); a newer `latestBuild` alone is a reminder the employee may close.
  static Future<bool> updateRequired(int currentBuild) async {
    final a = await _app();
    final min = a['minimumBuild'];
    if (min is! num || currentBuild >= min) return false;
    final from = DateTime.tryParse('${a['forceFrom'] ?? ''}');
    return from == null || !DateTime.now().toUtc().isBefore(from.toUtc());
  }
  /// 28 Oct: the store address from the last 426 — preferred over /config's.
  static const String kRequiredStoreUrl = 'wf_update_store_url';
  /// server 1.17: the store page of the last "Remind to update" (UPDATE_APP payload).
  static const String kReminderStoreUrl = 'wf_update_reminder_store_url';

  static Future<String?> storeUrl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in const [kRequiredStoreUrl, kReminderStoreUrl]) {
        final r = prefs.getString(k);
        if (r != null && r.isNotEmpty) return r;
      }
    } catch (_) {}
    try {
      final upd = (await WfConfig.cached())?['update'];
      final s = upd is Map ? upd['storeUrl'] : null;
      if (s is String && s.isNotEmpty) return s;
    } catch (_) {}
    final u = (await _app())['storeUrl'];
    return u is String && u.isNotEmpty ? u : null;
  }

  /// Pure (Work-Force 28 Oct, §11): /config.update = {version, requiredBy, message, storeUrl} or null —
  /// a banner until requiredBy (after it the server answers 426 and the blocking screen takes over).
  static ({String message, DateTime? requiredBy})? notice(Map<dynamic, dynamic>? cfg, DateTime now, {int? currentBuild}) {
    final u = cfg?['update'];
    if (u is! Map) return beforeForce(cfg?['app'], now, currentBuild);
    final by = DateTime.tryParse('${u['requiredBy'] ?? ''}');
    if (by != null && !now.toUtc().isBefore(by.toUtc())) return null;
    final m = '${u['message'] ?? ''}'.trim();
    final v = '${u['version'] ?? ''}'.trim();
    final text = m.isNotEmpty ? m : (v.isNotEmpty ? 'A new version ($v) is available. Please update.' : 'A new version is available. Please update.');
    return (message: text, requiredBy: by);
  }

  /// Pure (MOBILE_API §11): below the minimum build before `forceFrom` — "Please update before {date}"
  /// (from forceFrom on, the server answers 426 and the blocking screen takes over).
  static ({String message, DateTime? requiredBy})? beforeForce(dynamic app, DateTime now, int? currentBuild) {
    if (app is! Map || currentBuild == null) return null;
    final min = app['minimumBuild'];
    final from = DateTime.tryParse('${app['forceFrom'] ?? ''}');
    if (min is! num || currentBuild >= min || from == null || !now.toUtc().isBefore(from.toUtc())) return null;
    return (message: 'A new version of the app is needed. Please update.', requiredBy: from);
  }

  /// Pure (MOBILE_API §6): `/config.maintenance = {on, message, until}` — a notice only, never blocks.
  static String? maintenance(Map<dynamic, dynamic>? cfg, DateTime now) {
    final m = cfg?['maintenance'];
    if (m is! Map || m['on'] != true) return null;
    final until = DateTime.tryParse('${m['until'] ?? ''}');
    if (until != null && !now.toUtc().isBefore(until.toUtc())) return null;
    final t = '${m['message'] ?? ''}'.trim();
    return t.isNotEmpty ? t : 'Planned maintenance — some screens may be slow for a while. The app keeps working.';
  }

  /// Pure (§11): the closable reminder at most once a day ([lastShownDay] = 'yyyy-MM-dd').
  static bool reminderDue(String? lastShownDay, DateTime now) {
    final d = now.toLocal();
    final today = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return lastShownDay != today;
  }
  static const String kReminderDay = 'wf_update_reminder_day';
}

/// v9.5: who the records belong to — the server's employee id (uuid) and code (EMP-0007).
/// Set at sign-in and from /config; loaded at app start (main.dart) before anything is recorded.
/// v10.10: thrown by [WfApi.ref] while the employee id is unknown — a "try again later", never a drop.
class WfNoIdentity extends SocketException {
  const WfNoIdentity() : super('employee id not loaded yet');
}

class WfIds {
  WfIds._();
  static String? employeeId;
  static String? employeeCode;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      employeeId = prefs.getString('wf_employee_id');
      employeeCode = prefs.getString('wf_employee_code');
      if (employeeId == null) {
        final raw = prefs.getString('wf_config');
        final emp = raw == null ? null : (jsonDecode(raw) as Map)['employee'];
        if (emp is Map && emp['id'] != null) await set('${emp['id']}', emp['code']?.toString());
      }
    } catch (_) {}
  }

  /// v10.10: load the ids if this isolate has not yet (before any clientRef is made).
  static Future<void> ensure() async {
    if (employeeId == null) await load();
  }

  static Future<void> set(String id, String? code) async {
    employeeId = id;
    if (code != null && code.isNotEmpty) employeeCode = code;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('wf_employee_id', id);
      if (code != null && code.isNotEmpty) await prefs.setString('wf_employee_code', code);
    } catch (_) {}
  }

  /// The employee part of a local attendance id: the FULL code (EMP-0007), never cut.
  /// Without a code (should not happen): the first 8 characters of the employee id.
  /// Only when neither is known: the old number (behaviour before 9.5).
  static String attendancePart(String legacyEmpId) {
    final c = employeeCode?.trim();
    if (c != null && c.isNotEmpty) return c.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
    final id = employeeId;
    if (id != null && id.length >= 8) return 'E${id.substring(0, 8)}';
    return 'EMP-${legacyEmpId.padLeft(2, '0')}';
  }
}

