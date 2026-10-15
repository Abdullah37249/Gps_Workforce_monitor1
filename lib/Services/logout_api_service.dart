import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wf_auth.dart';

/// POST /auth/sign-out (§4.4) for a normal Logout with nothing left to send.
/// v10.5 (audit 10): an offline sign-out keeps ONLY the token and the time, in secure storage
/// (§4.2: never in SharedPreferences, never logged) — kept across the wipe (`wf_outbox_` prefix)
/// and sent by the outbox sender (WfOutbox.sendStores → [flushPendingLogouts]) once online.
class LogoutApiService {
  /// Secure-storage key of the pending sign-outs: [{token, at}].
  static const String pendingLogoutsKey = 'wf_outbox_pending_sign_outs';

  /// Old preference holding the queue in clear (before 10.5) — moved and removed by [flushPendingLogouts].
  static const String _oldPrefsKey = 'pending_logouts_queue';

  static Future<void> postLogout(SharedPreferences prefs) async {
    final token = await WfAuth.token();
    try {
      final status = await WfAuth.signOut(withToken: token);
      if (status == 0) throw const SocketException('offline');
      debugPrint('🚪 [LOGOUT API] sign-out → $status');
      // Audit (15 Oct): 5xx / 429 / 408 / 423 are not final — kept and retried like flushPendingLogouts
      if (_retry(status) && token != null) await _enqueue(token);
      await WfAuth.clearToken();
    } on SocketException {
      debugPrint('⚠️ [LOGOUT API] offline — sign-out kept for later');
      if (token != null) await _enqueue(token);
      await WfAuth.clearToken();
    } catch (e) {
      debugPrint('⚠️ [LOGOUT API] error: $e');
    }
  }

  /// Not final: offline, timeout, locked, rate-limited or a server error — sent again later.
  static bool _retry(int status) =>
      status == 0 || status == 408 || status == 423 || status == 429 || status >= 500;

  static bool _flushing = false;

  /// Sends the kept sign-outs (also the ones an older build kept in preferences).
  static Future<void> flushPendingLogouts([SharedPreferences? prefs]) async {
    if (_flushing) return;
    _flushing = true;
    try {
      await _moveOldQueue(prefs ?? await SharedPreferences.getInstance());
      final queue = await _load();
      if (queue.isEmpty) return;
      final still = <Map<String, dynamic>>[];
      for (final e in queue) {
        final t = (e['token'] ?? '').toString();
        if (t.isEmpty) continue;
        int status;
        try {
          status = await WfAuth.signOut(withToken: t);
        } catch (_) {
          status = 0;
        }
        // 2xx done; 401 = the token was already ended; anything else is tried again later
        if (_retry(status)) still.add(e);
      }
      await _save(still);
      debugPrint('🚪 [LOGOUT QUEUE] sent ${queue.length - still.length}, left ${still.length}');
    } finally {
      _flushing = false;
    }
  }

  static Future<void> _enqueue(String token) async {
    final q = await _load();
    q.add({'token': token, 'at': DateTime.now().toUtc().toIso8601String()});
    await _save(q);
  }

  static Future<List<Map<String, dynamic>>> _load() async {
    final raw = await WfAuth.secureRead(pendingLogoutsKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<Map<String, dynamic>> q) async {
    if (q.isEmpty) {
      await WfAuth.secureDelete(pendingLogoutsKey);
    } else {
      await WfAuth.secureWrite(pendingLogoutsKey, jsonEncode(q));
    }
  }

  static Future<void> _moveOldQueue(SharedPreferences prefs) async {
    final raw = prefs.getString(_oldPrefsKey);
    if (raw == null) return;
    try {
      for (final e in (jsonDecode(raw) as List).whereType<Map>()) {
        final t = (e['_token'] ?? '').toString();
        if (t.isNotEmpty) await _enqueue(t);
      }
    } catch (_) {}
    await prefs.remove(_oldPrefsKey);
  }
}
