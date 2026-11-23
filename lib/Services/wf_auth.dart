import 'dart:async';
import 'wf_usage.dart';
import 'wf_company_demo.dart';
import 'wf_server_switch.dart';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import 'device_info_service.dart';
import 'session_beacon_service.dart';
import 'wf_company_check.dart';
import 'wf_errors.dart';
import 'wf_api.dart' show WfIds;
import 'wf_setup.dart';
import 'wf_server.dart';
import 'wf_renewal.dart';

/// Result of POST /auth/sign-in (Mobile API v1 §4.2).
class WfSignInResult {
  final int status;                        // 0 = real network failure
  final String code;                       // server error code
  final String message;                    // text to show the user
  final Map<String, dynamic>? employee;    // present on 200
  final bool mustChangePassword;
  final bool consentRequired;
  final WfSignInReply reply;               // D-147: company / employee code / loginEmail

  const WfSignInResult(this.status, this.code, this.message,
      {this.employee, this.mustChangePassword = false, this.consentRequired = false,
      this.reply = const WfSignInReply()});

  bool get ok => status == 200 && employee != null;
}

/// D-147 (email sign-in): the new fields of the sign-in reply, read in ONE place — the server
/// contract is still a draft, so a renamed field is changed only here.
class WfSignInReply {
  final String? companyCode;    // company.code
  final String? companyId;      // company.id
  final String? companyName;    // company.name
  final String? employeeCode;   // employee.code
  final String? loginEmail;     // the email to sign in with from now on
  final bool emailMissing;      // old-ID sign-in: the company has not added the email yet
  final bool? demo;             // §33 company.demo (null = not said)

  const WfSignInReply({this.companyCode, this.companyId, this.companyName, this.employeeCode,
      this.loginEmail, this.emailMissing = false, this.demo});

  static String? _s(dynamic v) => (v == null || '$v'.trim().isEmpty) ? null : '$v'.trim();

  static WfSignInReply fromJson(Map? d) {
    final c = d?['company'];
    final e = d?['employee'];
    return WfSignInReply(
      companyCode: c is Map ? _s(c['code'])?.toUpperCase() : null,
      companyId: c is Map ? _s(c['id']) : null,
      companyName: c is Map ? _s(c['name']) : null,
      employeeCode: e is Map ? _s(e['code']) : null,
      loginEmail: _s(d?['loginEmail'] ?? (e is Map ? e['loginEmail'] : null))?.toLowerCase(),
      emailMissing: d?['emailMissing'] == true,
      demo: WfCompanyDemo.demoOf(c),
    );
  }

  /// /config: employee.loginEmail.
  static String? loginEmailOfConfig(Map? cfg) {
    final e = cfg?['employee'];
    return e is Map ? _s(e['loginEmail'])?.toLowerCase() : null;
  }

  /// The body of POST /auth/sign-in: {email, password} (D-147), or the old
  /// {companyCode, employeeCode, password} during the legacy window. [device] is added by the caller.
  static Map<String, dynamic> body({String? email, String? companyCode, String? employeeCode, required String password}) =>
      email != null
          ? {'email': email.trim().toLowerCase(), 'password': password}
          : {'companyCode': (companyCode ?? '').trim().toUpperCase(), 'employeeCode': (employeeCode ?? '').trim(), 'password': password};

  /// The text shown for a refused sign-in (never the raw server text for these codes).
  /// Only the D-147 codes: every other code keeps its own handling in [WfAuth.signIn]
  /// (timekeeper text, update required, device / rate-limit messages).
  static const ownCodes = {'EMAIL_INCORRECT', 'PASSWORD_INCORRECT', 'LEGACY_ID_USED', 'LEGACY_ID_EXPIRED'};   // v1.14.0: no EMAIL_MISSING error (emailMissing flag)

  static String? messageFor(String code, Map? d) {
    if (!ownCodes.contains(code)) return null;
    final base = WfErrors.serverTexts[code];
    switch (code) {
      case 'PASSWORD_INCORRECT':
        final left = int.tryParse('${d?['attemptsLeft'] ?? ''}');
        if (left == null) return base;
        return '$base ${left == 1 ? '1 try' : '$left tries'} left.';
      case 'LEGACY_ID_USED':
        // v1.14.0 (Work-Force 44f7373): the masked login e-mail (emailHint), no new employee code
        final h = _s(d?['emailHint']);
        return h == null ? base : 'Your old employee ID is no longer accepted. Please sign in with your email $h.';
    }
    return base;
  }
}

/// Token + auth for the new server.
/// Token lives only in flutter_secure_storage (Mobile API v1 §4.2, §14).
class WfAuth {
  /// v10.10 (§27): what a person whose attendance a timekeeper records sees (401 APP_ACCESS_OFF).
  static const String timekeeperMessage = 'Your attendance is recorded by your timekeeper. This app is not used for your account.';

  static const String baseUrl = WfServer.mobile;
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: iosKeychain,
  );
  static const _kToken = 'wf_token';

  /// iPhone (22 Oct): keys readable after the first unlock since power-on. The old default
  /// (while unlocked) made a locked phone that woke the app for tracking read "no token" and
  /// "no DB key" — the app signed out and set the database aside.
  static const IOSOptions iosKeychain = IOSOptions(accessibility: KeychainAccessibility.first_unlock);

  /// iPhone (22 Oct): keys saved by earlier builds (readable only while unlocked) are re-saved
  /// with [iosKeychain]. Runs at every start; a locked phone simply finds none to move.
  static Future<void> upgradeIosKeychain() async {
    if (!Platform.isIOS) return;
    try {
      const old = FlutterSecureStorage(iOptions: IOSOptions(accessibility: KeychainAccessibility.unlocked));
      final items = await old.readAll();
      for (final e in items.entries) {
        await _storage.write(key: e.key, value: e.value);
      }
      if (items.isNotEmpty) debugPrint('🔐 [WF AUTH] ${items.length} iPhone keys moved to after-first-unlock');
    } catch (e) {
      debugPrint('⚠️ [WF AUTH] iPhone key upgrade: $e');
    }
  }

  /// iPhone (22 Oct): a key that is there but cannot be read yet (phone locked) — never "gone".
  static Future<bool> iosKeyLocked(String k) async {
    if (!Platform.isIOS) return false;
    try {
      return await _storage.containsKey(key: k);
    } catch (_) {
      return true;
    }
  }

  /// Start-up token: throws [TimeoutException] when the iPhone keychain holds a token it cannot
  /// read yet, so the saved sign-in flag is trusted instead of signing out.
  static Future<String?> bootToken() async {
    await upgradeIosKeychain();
    final t = await token();
    if (t == null && !await WfServerSwitch.blocked() && await iosKeyLocked(_kToken)) {
      throw TimeoutException('iPhone keychain locked');
    }
    return t;
  }

  // ── Build 97 (23 Nov phone test, DCODE): the sign-in values every call needs ──────────────
  // Every call read the access token, the renewal token and its expiry from the secure store, one
  // read at a time on the plugin's single thread. With the tracker's calls at the same moment, a
  // call waited 2–6 s before it was even sent (the Add shop answer missed its 8 s wait). They are
  // now read at most once per [_hotTtl] (60 s; each read took ~0.8 s on the DCODE) in each isolate
  // (one read shared by everyone waiting); a call carrying a token another isolate has just
  // replaced gets ACCESS_EXPIRED, the renewal then finds the new one ("not needed") and sends again;
  // every write or delete through this class drops the copy. The renewal reads them fresh under its
  // lock — the other isolate may have just renewed.
  static const Duration _hotTtl = Duration(seconds: 60);
  static const Set<String> _hotKeys = {_kToken, WfRenewal.kRenewalToken, WfRenewal.kAccessExpiresAt};
  static final Map<String, ({String? value, DateTime at})> _hot = {};
  static final Map<String, Future<String?>> _hotReading = {};

  static Future<String?> _read(String k, {bool fresh = false}) {
    if (!_hotKeys.contains(k)) return _storage.read(key: k);
    final now = DateTime.now();
    final c = _hot[k];
    if (!fresh && c != null && !now.isBefore(c.at) && now.difference(c.at) < _hotTtl) return Future.value(c.value);
    if (!fresh) {
      final running = _hotReading[k];
      if (running != null) return running;
    }
    final gen = _hotGen;
    final f = _storage.read(key: k).then((v) {
      if (gen == _hotGen) _hot[k] = (value: v, at: DateTime.now());   // not when written meanwhile
      return v;
    });
    if (!fresh) {
      _hotReading[k] = f;
      f.whenComplete(() { if (identical(_hotReading[k], f)) _hotReading.remove(k); }).ignore();
    }
    return f;
  }

  static int _hotGen = 0;

  /// A secure value was written or deleted here: the kept copies go (all of them when [k] is null).
  static void _dropHot([String? k]) {
    _hotGen++;
    if (k == null) {
      _hot.clear();
      _hotReading.clear();
    } else {
      _hot.remove(k);
      _hotReading.remove(k);
    }
  }

  @visibleForTesting
  static void dropHotForTest() => _dropHot();

  static Future<String?> token({bool fresh = false}) async {
    // owner (17 Oct, dev / prod split): data of another server → no token, nothing is sent
    if (await WfServerSwitch.blocked()) return null;
    try {
      final t = await _read(_kToken, fresh: fresh);
      return (t == null || t.isEmpty) ? null : t;
    } catch (e) {
      debugPrint('⚠️ [WF AUTH] token read failed: $e');
      return null;
    }
  }

  static Future<void> saveToken(String t) async {
    _dropHot(_kToken);
    try {
      await _storage.write(key: _kToken, value: t);
      _dropHot(_kToken);
    } catch (e) {
      _dropHot();
      // Keystore data from an older install can be unreadable (BAD_DECRYPT):
      // wipe the secure store once and write again.
      debugPrint('⚠️ [WF AUTH] token write failed, resetting secure storage: $e');
      // Security (15 Oct): the database and vault keys survive the reset when they can still be
      // read — losing them would make the encrypted database (unsent records) unreadable
      final keep = <String, String>{};
      for (final k in const ['wf_db_key', 'wf_vault_key']) {
        try {
          final v = await _storage.read(key: k);
          if (v != null) keep[k] = v;
        } catch (_) {}
      }
      await _storage.deleteAll();
      for (final e in keep.entries) {
        try {
          await _storage.write(key: e.key, value: e.value);
        } catch (_) {}
      }
      await _storage.write(key: _kToken, value: t);
    }
  }

  /// v9.3/9.4: everything in secure storage (token and any saved sign-in secrets) EXCEPT the
  /// unsent-records stores of earlier sign-outs (keys starting with `wf_outbox_`).
  /// Owner (17 Oct, dev / prod split): everything in the secure store — token, saved sign-in,
  /// unsent-records keys, DB and media keys — when the phone moves to another server.
  /// Owner (20 Oct): everything except [keys] (the DB / photo keys of records kept for sending).
  static Future<void> wipeExcept(Set<String> keys) async {
    _dropHot();
    try {
      final all = await _storage.readAll();
      for (final k in all.keys) {
        if (!keys.contains(k)) await _storage.delete(key: k);
      }
    } catch (_) {}
  }

  static Future<void> wipeEverything() async {
    _dropHot();
    try { await _storage.deleteAll(); } catch (_) {}
    _dropHot();
  }

  static Future<void> clearAll() async {
    _dropHot();
    try {
      final all = await _storage.readAll();
      for (final k in all.keys) {
        // kept: unsent-records stores (9.4) and the remembered sign-in (9.6, D-96)
        if (!k.startsWith('wf_outbox_') && !k.startsWith('wf_saved_')) await _storage.delete(key: k);
      }
    } catch (_) {}
  }

  // v9.4: small helpers for the unsent-records store (WfOutbox)
  static Future<String?> secureRead(String k, {bool fresh = false}) async { try { return await _read(k, fresh: fresh); } catch (_) { return null; } }
  static Future<void> secureWrite(String k, String v) async {
    _dropHot(k);
    try { await _storage.write(key: k, value: v); } catch (_) {}
    _dropHot(k);
  }
  static Future<void> secureDelete(String k) async {
    _dropHot(k);
    try { await _storage.delete(key: k); } catch (_) {}
    _dropHot(k);
  }

  static Future<void> clearToken() async {
    _dropHot();
    try {
      await _storage.delete(key: _kToken);
      _dropHot(_kToken);
      await WfRenewal.forget();   // engine step 2: the renewal token goes with the sign-in
    } catch (e) {
      debugPrint('⚠️ [WF AUTH] token delete failed: $e');
    }
  }

  /// Phase 0 (17 Oct audit M2, Work-Force A10): the sign-in token goes only to this app's own
  /// server — the sign-in address or the API address in use ([ownBases]). A full URL taken from
  /// server data (a Help Desk photo, a broker address) on any other host, or not https, never
  /// gets it.
  static bool tokenAllowedFor(String url, {required List<String> ownBases}) {
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return false;
    for (final b in ownBases) {
      final o = Uri.tryParse(b);
      if (o != null && o.host.isNotEmpty && o.host.toLowerCase() == u.host.toLowerCase() && o.port == u.port) return true;
    }
    return false;
  }

  /// [headers] for [url] — without Authorization unless [tokenAllowedFor] (the app's own server).
  static Map<String, String> headersForUrl(Map<String, String> headers, String url, {required List<String> ownBases}) {
    if (tokenAllowedFor(url, ownBases: ownBases)) return headers;
    return Map<String, String>.from(headers)..remove('Authorization');
  }

  /// Headers for every request: X-App-Build (real versionCode), X-App-Version,
  /// X-Install-Id, Accept, Content-Type, and Authorization: Bearer when signed in.
  static Future<Map<String, String>> headers() async {
    final h = await WfCompanyCheck.headers();
    final t = await token();
    if (t != null) h['Authorization'] = 'Bearer $t';
    return h;
  }

  // ── POST /auth/sign-in ────────────────────────────────────────────────────
  /// D-147: [email] signs in with email + password; without it the old company code + employee
  /// code body is sent (legacy window).
  static Future<WfSignInResult> signIn({
    String? email,
    String companyCode = '',
    String employeeCode = '',
    required String password,
  }) async {
    const unreachable = 'Could not connect to the server. Please check your internet connection and try again.';
    http.Response r;
    try {
      final body = {
        ...WfSignInReply.body(email: email, companyCode: companyCode, employeeCode: employeeCode, password: password),
        'device': await _deviceBlock(),
        'renewal': true,   // engine step 2 (MOBILE_API §37): 12 h access token + 60-day renewal token
      };
      // Sign-in carries no token (§3.1).
      final h = await WfCompanyCheck.headers();
      r = await http
          .post(Uri.parse('$baseUrl/auth/sign-in'), headers: h, body: jsonEncode(body))
          .timeout(const Duration(seconds: 30));
    } on HandshakeException catch (e) {
      debugPrint('❌ [SIGN-IN] SSL: $e');
      return const WfSignInResult(0, 'NETWORK', '$unreachable (secure connection failed)');
    } on TimeoutException catch (e) {
      debugPrint('❌ [SIGN-IN] Timeout: $e');
      return const WfSignInResult(0, 'NETWORK', '$unreachable (no answer in 30 seconds)');
    } on SocketException catch (e) {
      debugPrint('❌ [SIGN-IN] Socket: $e');
      return WfSignInResult(0, 'NETWORK', unreachable);
    } on http.ClientException catch (e) {
      debugPrint('❌ [SIGN-IN] Client: $e');
      return WfSignInResult(0, 'NETWORK', unreachable);
    } catch (e) {
      debugPrint('❌ [SIGN-IN] Unexpected error before request: $e');
      return WfSignInResult(-1, 'APP_ERROR', 'Sign-in could not start on this phone. Please try again.');
    }

    // v10.5 (audit 10): the answer holds the token — only the status is logged
    debugPrint('📡 [SIGN-IN] → ${r.statusCode}');

    dynamic data;
    try {
      data = r.body.isEmpty ? null : jsonDecode(r.body);
    } catch (_) {
      data = null;
    }

    if (r.statusCode == 200 && data is Map && data['token'] is String) {
      try {
        await saveToken(data['token'] as String);
        await WfRenewal.saveFromSignIn(data);   // engine step 2: renewal token + expiries
      } catch (e) {
        debugPrint('❌ [SIGN-IN] Could not store token: $e');
        return WfSignInResult(-1, 'APP_ERROR',
            'Signed in, but this phone could not store the session securely. Please try again.');   // owner (19 Oct, errors): no raw text
      }
      // v9.5: the employee identity for local ids and client refs
      try {
        final emp = data['employee'];
        if (emp is Map && emp['id'] != null) await WfIds.set('${emp['id']}', emp['code']?.toString());
      } catch (_) {}
      // v9.4 (D-94): the old phone still has records not sent → told once on Home
      try {
        final prev = data['previousPhone'];
        final prefs = await SharedPreferences.getInstance();
        if (prev is Map && (int.tryParse('${prev['pending'] ?? 0}') ?? 0) > 0) {
          await prefs.setString('wf_previous_phone', jsonEncode(prev));
        } else {
          await prefs.remove('wf_previous_phone');
        }
      } catch (_) {}
      await WfSetup.markRequired();   // §30.4: set-up screen before the first clock-in
      WfUsage.note('sign_in');   // Phase D (28 Oct): success signal
      return WfSignInResult(200, 'OK', '',
          employee: data['employee'] is Map
              ? Map<String, dynamic>.from(data['employee'] as Map)
              : <String, dynamic>{},
          mustChangePassword: data['mustChangePassword'] == true,
          consentRequired: data['consentRequired'] == true,
          reply: WfSignInReply.fromJson(data));
    }

    final code = (data is Map && data['code'] is String) ? data['code'] as String : 'ERROR';
    final serverMsg = (data is Map && data['message'] is String) ? data['message'] as String : null;

    // Messages per guide B.3 step 2 and Mobile API §4.2
    // D-147: email sign-in and old-ID codes — the app's own words (wf_errors)
    final own = WfSignInReply.messageFor(code, data is Map ? data : null);
    if (own != null) return WfSignInResult(r.statusCode, code, own);
    switch (code) {
      case 'INVALID_CREDENTIALS':
        return WfSignInResult(r.statusCode, code, 'Wrong employee code or password.');
      // v7: device authorization (owner 2026-09-30)
      case 'DEVICE_NOT_AUTHORIZED':
        return WfSignInResult(r.statusCode, code, serverMsg ??
            'This phone is not authorized for your account. Ask your administrator to authorize this phone, then try again.');
      case 'DEVICE_REJECTED':
        return WfSignInResult(r.statusCode, code, serverMsg ??
            'This phone was rejected for your account. Please use your authorized phone or contact your administrator.');
      case 'RATE_LIMITED':
        // v10.5: the server's own message and lock end (§4.2), not a fixed 15 minutes
        final until = DateTime.tryParse('${data is Map ? data['lockedUntil'] ?? '' : ''}');
        final at = until == null ? '' : ' (until ${DateFormat('hh:mm a').format(until.toLocal())})';
        return WfSignInResult(r.statusCode, code, '${serverMsg ?? 'Too many wrong passwords. Try again later.'}$at');
      // v10.10 (§27, D-117): attendance recorded by a timekeeper — no app access
      case 'APP_ACCESS_OFF':
        return WfSignInResult(r.statusCode, code, timekeeperMessage);
      case 'APP_UPDATE_REQUIRED':
        return WfSignInResult(r.statusCode, code, serverMsg ?? 'Please update the app to continue.');
    }
    if (r.statusCode == 200) {
      return const WfSignInResult(-1, 'BAD_RESPONSE',
          'The server answered without a sign-in token. Please contact your administrator.');
    }
    if (r.statusCode >= 500) {
      return WfSignInResult(r.statusCode, code, 'The server had a problem. Please try again later.');
    }
    // APP_ACCESS_OFF, ACCOUNT_FROZEN, TENANT_DEACTIVATED, others: show the server's message.
    return WfSignInResult(r.statusCode, code,
        serverMsg ?? 'Sign-in failed. Please try again.');
  }

  // ── POST /auth/sign-out (no body) ─────────────────────────────────────────
  /// Returns the HTTP status (0 = network failure).
  /// v9.4 (D-94): `pending` = records this phone still has to send for this employee
  /// (the server keeps a send-only pass for 7 days); `{}` = everything was sent.
  static Future<int> signOut({String? withToken, Map<String, int>? pending, bool afterRenew = false}) async {
    final t = withToken ?? await token();
    if (t == null) return 401; // nothing to revoke
    if (!afterRenew) {
      WfUsage.note('sign_out');   // Phase D (28 Oct): counted before the wipe
      await WfUsage.save();
    }
    try {
      final h = await WfCompanyCheck.headers();
      h['Authorization'] = 'Bearer $t';
      h['Content-Type'] = 'application/json';
      final r = await http
          .post(Uri.parse('$baseUrl/auth/sign-out'), headers: h, body: jsonEncode({'pending': pending ?? const <String, int>{}}))
          .timeout(const Duration(seconds: 10));
      debugPrint('🚪 [SIGN-OUT] → ${r.statusCode}');
      // engine step 2 (§37.3): the 12 h access token ran out — renew once and sign out with the new
      // one, so the server really ends the session (and its 60-day renewal token)
      // only for the phone's live sign-in — a kept / queued token (send-only pass, after a wipe)
      // never renews, or the new pair would be written back into a wiped phone
      if (r.statusCode == 401 && !afterRenew && r.body.contains('ACCESS_EXPIRED') && t == await token()) {
        final rr = await WfRenewal.renew(usedAccessToken: t, reason: 'sign-out');
        if (rr.outcome == RenewOutcome.renewed || rr.outcome == RenewOutcome.notNeeded) {
          final nt = await token();
          if (nt != null && nt != t) return signOut(withToken: nt, pending: pending, afterRenew: true);
        }
      }
      return r.statusCode;
    } on SocketException {
      return 0;
    } on TimeoutException {
      return 0;
    } on HandshakeException {
      return 0;
    } on http.ClientException {
      return 0;
    }
  }

  // ── device block for sign-in (§4.2) ──────────────────────────────────────
  static Future<Map<String, dynamic>> _deviceBlock() async {
    // v7: Android ID (deviceId), maker, SDK level and the details the app
    // collects (storage, RAM, screen …) — the server authorizes phones by the
    // Android ID, so the same phone signs in again after a sign-out or reinstall.
    final device = <String, dynamic>{
      ...await DeviceInfoService.identity(),
      'installId': await SessionBeaconService.installId(),
    };
    // Audit (15 Oct): SIM block removed — READ_PHONE_STATE is not declared, so it never ran
    try {
      final push = await FirebaseMessaging.instance.getToken().timeout(const Duration(seconds: 5));
      if (push != null && push.isNotEmpty) device['pushToken'] = push;
    } catch (_) {}
    return device;
  }
}
