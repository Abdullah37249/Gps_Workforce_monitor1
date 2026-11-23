// wf_renewal.dart — engine plan step 2 (owner "start renewal", 14 Nov 2026):
// background sign-in renewal. Server contract: MOBILE_API §37 "Renewal (§4.5)", live in 1.35.1.
//
//   sign-in with `renewal: true` → token (access, 12 h) + accessExpiresAt + renewalToken (60 days)
//                                  + renewalExpiresAt
//   POST /auth/renew {renewalToken} (no Authorization) → a NEW pair; the renewal token rotates
//   401 ACCESS_EXPIRED on any call → renew in the background and retry the call once
//   lost reply → the same renewal token again within 5 min returns the SAME pair
//   refusal (RENEWAL_INVALID / _EXPIRED / _REUSED, SIGNED_IN_ELSEWHERE, …) → the renewal token is
//   dead; the existing session-end handling decides (never a clock-out; recording continues).
//
// Rules kept (owner / server, 10 Nov): never a sign-out mid-shift because a renewal FAILED (no
// network, 5xx, 429); seq stays keyed by install id (untouched here).
//
// Order on success: the renewal token is saved FIRST, then the access token. A crash between the two
// leaves the old access token (it answers ACCESS_EXPIRED) and a renewal token whose pair was never
// used — renewing with it is allowed. The reverse order could use the new pair while the old
// renewal token is still saved, and the next renew would be RENEWAL_REUSED (session ended).
//
// Several Dart engines run in one app (screen, background tracker, headless clock-out / events).
// They share the secure store, so a short lock in it keeps two of them from renewing at once, and
// the token is read again inside the lock: if another engine already renewed, nothing is sent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'wf_auth.dart';
import 'wf_company_check.dart';

/// What one renew attempt ended with.
enum RenewOutcome {
  renewed,      // a new pair is saved — retry the call
  notNeeded,    // another engine renewed meanwhile (the saved access token changed)
  noToken,      // this sign-in has no renewal token (older sign-in / builds without renewal)
  failed,       // network / 5xx / 429 / busy lock — keep everything, try again later
  refused,      // the server refused the renewal token — session-end handling decides
}

class RenewResult {
  final RenewOutcome outcome;
  final int status;
  final String code;
  final String body;
  const RenewResult(this.outcome, {this.status = 0, this.code = '', this.body = ''});
}

class WfRenewal {
  WfRenewal._();

  static const kRenewalToken = 'wf_renewal_token';
  static const kAccessExpiresAt = 'wf_access_expires_at';
  static const kRenewalExpiresAt = 'wf_renewal_expires_at';
  static const kLock = 'wf_renewal_lock';

  /// Renew early when less than this is left on the access token (server: "e.g. < 1 h").
  static const earlyWindow = Duration(hours: 1);
  static const lockFor = Duration(seconds: 40);

  /// Codes of /auth/renew that mean "this renewal token is dead" (MOBILE_API §37.5).
  static const refusalCodes = {
    'RENEWAL_INVALID', 'RENEWAL_EXPIRED', 'RENEWAL_REUSED', 'SIGNED_IN_ELSEWHERE', 'DEVICE_REVOKED',
    'EMPLOYEE_INACTIVE', 'APP_ACCESS_OFF', 'PASSWORD_RESET', 'TRIAL_ENDED', 'TENANT_DEACTIVATED',
    'TOKEN_EXPIRED', 'TOKEN_REVOKED',
  };

  // ── pure ────────────────────────────────────────────────────────────────

  /// Pure: the renewal fields of a sign-in / renew reply, or null when the reply has none.
  static ({String token, String renewalToken, DateTime? accessExpiresAt, DateTime? renewalExpiresAt})? pairOf(
      Map? j) {
    if (j == null) return null;
    final t = j['token'], rt = j['renewalToken'];
    if (t is! String || t.isEmpty || rt is! String || rt.isEmpty) return null;
    return (
      token: t,
      renewalToken: rt,
      accessExpiresAt: DateTime.tryParse('${j['accessExpiresAt'] ?? ''}'),
      renewalExpiresAt: DateTime.tryParse('${j['renewalExpiresAt'] ?? ''}'),
    );
  }

  /// Pure: renew now, before any call fails? Only with a known expiry inside [earlyWindow].
  static bool dueEarly(DateTime? accessExpiresAt, DateTime now) =>
      accessExpiresAt != null && accessExpiresAt.difference(now) < earlyWindow;

  /// Pure: what a /auth/renew answer means.
  static RenewOutcome outcomeOf(int status, String code) {
    if (status == 200) return RenewOutcome.renewed;
    if ((status == 401 || status == 403) && refusalCodes.contains(code)) return RenewOutcome.refused;
    // 401/403 with a code we don't know: treat as refused only when the server says it is about
    // the renewal; anything else (429, 5xx, proxy pages) is a failure to try again later
    if ((status == 401 || status == 403) && code.startsWith('RENEWAL_')) return RenewOutcome.refused;
    return RenewOutcome.failed;
  }

  /// Pure: wait before the next try after [failures] failed attempts (30 s, 1, 2, 4 … max 15 min).
  static Duration backoff(int failures, {int? retryAfterSec}) {
    if (retryAfterSec != null && retryAfterSec > 0) return Duration(seconds: min(retryAfterSec, 3600));
    final s = 30 * pow(2, max(0, failures - 1)).toInt();
    return Duration(seconds: min(s, 900));
  }

  // ── state ───────────────────────────────────────────────────────────────

  /// [fresh]: from the secure store itself, not this isolate's 10 s copy (build 97).
  static Future<String?> renewalToken({bool fresh = false}) => WfAuth.secureRead(kRenewalToken, fresh: fresh);

  static Future<DateTime?> accessExpiresAt() async =>
      DateTime.tryParse(await WfAuth.secureRead(kAccessExpiresAt) ?? '');

  /// After sign-in: keep the renewal fields (or forget old ones when the reply has none).
  static Future<void> saveFromSignIn(Map? reply) async {
    final p = pairOf(reply);
    if (p == null) {
      await forget();
      return;
    }
    await _savePairRest(p.renewalToken, p.accessExpiresAt, p.renewalExpiresAt);
  }

  static Future<void> _savePairRest(String renewalToken, DateTime? accessExp, DateTime? renewalExp) async {
    await WfAuth.secureWrite(kRenewalToken, renewalToken);
    if (accessExp != null) {
      await WfAuth.secureWrite(kAccessExpiresAt, accessExp.toUtc().toIso8601String());
    } else {
      await WfAuth.secureDelete(kAccessExpiresAt);
    }
    if (renewalExp != null) await WfAuth.secureWrite(kRenewalExpiresAt, renewalExp.toUtc().toIso8601String());
  }

  static Future<void> forget() async {
    for (final k in const [kRenewalToken, kAccessExpiresAt, kRenewalExpiresAt, kLock]) {
      await WfAuth.secureDelete(k);
    }
  }

  // ── renew ───────────────────────────────────────────────────────────────

  static Future<RenewResult>? _running;
  static int _failures = 0;
  static DateTime? _notBefore;

  /// Renew once for this engine (concurrent callers share the same attempt).
  /// [usedAccessToken]: the access token the failed call carried — if the saved one is already
  /// different, another engine renewed and nothing is sent.
  static Future<RenewResult> renew({String? usedAccessToken, String reason = ''}) {
    return _running ??= _renew(usedAccessToken, reason).whenComplete(() => _running = null);
  }

  /// Early renewal before a call (cheap when not due).
  static Future<void> renewIfDue() async {
    try {
      if (_running != null) return;
      // build 97: the expiry first — one secure read on almost every call, not two
      if (!dueEarly(await accessExpiresAt(), DateTime.now().toUtc())) return;
      if (await renewalToken() == null) return;
      await renew(usedAccessToken: await WfAuth.token(), reason: 'early');
    } catch (_) {}
  }

  static Future<RenewResult> _renew(String? usedAccessToken, String reason) async {
    final now = DateTime.now();
    if (_notBefore != null && now.isBefore(_notBefore!)) return const RenewResult(RenewOutcome.failed);
    // build 97: every read here is fresh — this isolate keeps a 10 s copy, and the other isolate may
    // have renewed meanwhile (an old renewal token sent again would be taken as stolen)
    final rt = await renewalToken(fresh: true);
    if (rt == null) return const RenewResult(RenewOutcome.noToken);
    if (!await _lock()) {
      // another engine is renewing right now: give it a moment, then use what it saved
      await Future.delayed(const Duration(seconds: 3));
      final t = await WfAuth.token(fresh: true);
      if (t != null && t != usedAccessToken) {
        await WfAuth.secureRead(kAccessExpiresAt, fresh: true);   // its new expiry too (no early renewal again)
        return const RenewResult(RenewOutcome.notNeeded);
      }
      return const RenewResult(RenewOutcome.failed);
    }
    try {
      // inside the lock: another engine may have renewed between the failed call and now
      final current = await WfAuth.token(fresh: true);
      if (usedAccessToken != null && current != null && current != usedAccessToken) {
        await WfAuth.secureRead(kAccessExpiresAt, fresh: true);   // build 97: its new expiry too
        return const RenewResult(RenewOutcome.notNeeded);
      }
      final token = await renewalToken(fresh: true);   // read again: it may have rotated
      if (token == null) return const RenewResult(RenewOutcome.noToken);
      http.Response r;
      try {
        final h = await WfCompanyCheck.headers();   // no Authorization (public endpoint)
        h.remove('Authorization');
        r = await http
            .post(Uri.parse('${WfAuth.baseUrl}/auth/renew'), headers: h, body: jsonEncode({'renewalToken': token}))
            .timeout(const Duration(seconds: 20));
      } on TimeoutException {
        return _failed();
      } on SocketException {
        return _failed();
      } on HandshakeException {
        return _failed();
      } on http.ClientException {
        return _failed();
      }
      String code = '';
      Map? j;
      try {
        final d = jsonDecode(r.body);
        if (d is Map) {
          j = d;
          code = '${d['code'] ?? d['error']?['code'] ?? ''}';
        }
      } catch (_) {}
      debugPrint('🔑 [RENEW] ($reason) → ${r.statusCode} $code');   // never the tokens
      final o = outcomeOf(r.statusCode, code);
      if (o == RenewOutcome.renewed) {
        final p = pairOf(j);
        if (p == null) return _failed();   // 200 without a pair: keep the old one, try later
        // renewal token FIRST (see the header), then the access token
        await _savePairRest(p.renewalToken, p.accessExpiresAt, p.renewalExpiresAt);
        await WfAuth.saveToken(p.token);
        _failures = 0;
        _notBefore = null;
        return RenewResult(o, status: r.statusCode, code: code, body: r.body);
      }
      if (o == RenewOutcome.refused) {
        await WfAuth.secureDelete(kRenewalToken);   // any refusal kills the renewal token (§37.5)
        return RenewResult(o, status: r.statusCode, code: code, body: r.body);
      }
      return _failed(retryAfterSec: int.tryParse(r.headers['retry-after'] ?? ''), status: r.statusCode, code: code);
    } finally {
      await _unlock();
    }
  }

  static RenewResult _failed({int? retryAfterSec, int status = 0, String code = ''}) {
    _failures++;
    _notBefore = DateTime.now().add(backoff(_failures, retryAfterSec: retryAfterSec));
    return RenewResult(RenewOutcome.failed, status: status, code: code);
  }

  // ── cross-engine lock (secure store) ────────────────────────────────────

  static String? _lockId;

  /// Pure: is a saved lock value still held? ("<id>|<untilMs>")
  static bool lockHeld(String? v, DateTime now) {
    if (v == null) return false;
    final until = int.tryParse(v.split('|').last);
    return until != null && until > now.millisecondsSinceEpoch;
  }

  static Future<bool> _lock() async {
    final now = DateTime.now();
    if (lockHeld(await WfAuth.secureRead(kLock), now)) return false;
    final id = '${now.microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}';
    await WfAuth.secureWrite(kLock, '$id|${now.add(lockFor).millisecondsSinceEpoch}');
    await Future.delayed(const Duration(milliseconds: 150));
    final back = await WfAuth.secureRead(kLock);
    if (back == null || !back.startsWith('$id|')) return false;   // another engine wrote after us
    _lockId = id;
    return true;
  }

  static Future<void> _unlock() async {
    final v = await WfAuth.secureRead(kLock);
    if (_lockId != null && v != null && v.startsWith('$_lockId|')) await WfAuth.secureDelete(kLock);
    _lockId = null;
  }
}
