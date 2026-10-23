import 'wf_consent.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

import 'wf_api.dart';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wf_outbox.dart';
import 'wf_refused.dart';
import 'wf_server.dart';

// ─────────────────────────────────────────────────────────────────────────────
// RESULT MODEL  (unchanged)
// ─────────────────────────────────────────────────────────────────────────────

class DevOptionsCheckResult {
  /// true  → Developer Options ON  → Clock-in BLOCK karo
  /// false → Developer Options OFF → Clock-in allow karo
  final bool isDeveloperOptionsEnabled;

  const DevOptionsCheckResult({required this.isDeveloperOptionsEnabled});
}

// ─────────────────────────────────────────────────────────────────────────────
// SERVICE
// ─────────────────────────────────────────────────────────────────────────────

class DeveloperOptionsCheckService {
  /// TEMPORARY (testing on phones that need wireless debugging): in DEBUG builds only,
  /// developer options do not block the app or clock-in. Release builds are unchanged.
  /// Remove this flag (set to false) after testing.
  static const bool allowInDebugForTesting = true;
  static bool get bypassForTesting => allowInDebugForTesting && kDebugMode;

  // ✅ FIX: Correct channel — same jo MainActivity.kt mein LOCATION_CHANNEL hai
  static const _platform =
  MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');   // v10.5: the channel MainActivity registers (was …Monitor1…, never answered)

  // ✅ Oracle ORDS endpoint
  static const String _apiUrl =
      '${WfServer.mobile}/events';

  // ── Offline queue key ─────────────────────────────────────────────────────
  static const String _kPendingQueueKey = 'dev_options_log_pending_queue';

  // ────────────────────────────────────────────────────────────────────────
  // checkAndPost()  (unchanged signature & logic)
  // ────────────────────────────────────────────────────────────────────────
  static Future<DevOptionsCheckResult> checkAndPost() async {
    bool isEnabled = false;

    // ── Step 1: Native check (unchanged) ────────────────────────────────
    if (Platform.isAndroid) {
      try {
        final dynamic result =
        await _platform.invokeMethod('isDeveloperOptionsEnabled');
        isEnabled = result == true;
        debugPrint(
            '🛠️ [DEV OPTIONS] Status = ${isEnabled ? "ON" : "OFF"}');
      } on MissingPluginException catch (e) {
        debugPrint('❌ [DEV OPTIONS] MissingPluginException: $e');
        debugPrint(
            '❌ [DEV OPTIONS] Channel mismatch ya Kotlin method register nahi — check MainActivity.kt');
        return const DevOptionsCheckResult(isDeveloperOptionsEnabled: false);
      } catch (e) {
        debugPrint('⚠️ [DEV OPTIONS] Native check error: $e — allowing clock-in');
        return const DevOptionsCheckResult(isDeveloperOptionsEnabled: false);
      }
    } else {
      // iOS ya koi aur platform — block nahi karte
      debugPrint('ℹ️ [DEV OPTIONS] Non-Android platform — check skipped');
      return const DevOptionsCheckResult(isDeveloperOptionsEnabled: false);
    }

    // ── Step 2: API POST (online → post, offline → queue) ───────────────
    await _postToApi(isEnabled: isEnabled);

    return DevOptionsCheckResult(isDeveloperOptionsEnabled: isEnabled);
  }

  // ────────────────────────────────────────────────────────────────────────
  // syncPendingQueue()
  //
  // timer_card.dart ke connectivity listener mein online hone par call karo.
  // Pending records ek ek kar ke post karta hai.
  // Fail hone wale dobara queue mein rehte hain.
  // ────────────────────────────────────────────────────────────────────────
  static Future<void> syncPendingQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPendingQueueKey);
    if (raw == null) return;

    List<dynamic> queue;
    try {
      queue = jsonDecode(raw) as List<dynamic>;
    } catch (_) {
      await prefs.remove(_kPendingQueueKey);
      return;
    }

    if (queue.isEmpty) return;

    debugPrint('🔄 [DEV OPTIONS] Pending queue sync — ${queue.length} record(s)');

    // Audit 23 Oct (SA-05): only what this run sent (or the server refused for good) leaves —
    // the queue is read again, so a record added while sending is kept
    final List<dynamic> done = [];

    for (final item in queue) {
      if (item is! Map) continue;
      final body = Map<String, dynamic>.from(item);
      if (await _sendToApi(body) != 'keep') done.add(item);
    }

    if (done.isEmpty) return;
    List<dynamic> now;
    try {
      now = jsonDecode(prefs.getString(_kPendingQueueKey) ?? '[]') as List<dynamic>;
    } catch (_) {
      now = queue;
    }
    final left = withoutSent(now, done);
    if (left.isEmpty) {
      await prefs.remove(_kPendingQueueKey);
      debugPrint('✅ [DEV OPTIONS] Queue fully synced — cleared');
    } else {
      await prefs.setString(_kPendingQueueKey, jsonEncode(left));
      debugPrint('⚠️ [DEV OPTIONS] ${left.length} record(s) still pending');
    }
  }

  /// Pure (Audit 23 Oct, SA-05): [now] without [done] — one match removed per sent record.
  static List<dynamic> withoutSent(List<dynamic> now, List<dynamic> done) {
    final gone = done.map(jsonEncode).toList();
    final left = <dynamic>[];
    for (final e in now) {
      final k = jsonEncode(e);
      if (gone.remove(k)) continue;
      left.add(e);
    }
    return left;
  }

  // ────────────────────────────────────────────────────────────────────────
  // _postToApi()  — online check → post ya queue
  // ────────────────────────────────────────────────────────────────────────
  static Future<void> _postToApi({required bool isEnabled}) async {
    if (!await WfConsent.recordingAllowed()) return;   // v10.10 (D-86): nothing recorded before consent
    try {
      final prefs = await SharedPreferences.getInstance();

      // emp_id
      final String empId =
          _safeGet(prefs, 'emp_id') ?? _safeGet(prefs, 'userId') ?? '';

      // emp_name — multiple key fallback (same order as timer_card.dart)
      final String empName = _safeGetFallback(prefs, [
        'emp_name',
        'empName',
        'employee_name',
        'name',
        'userName',
        'user_name',
      ]);

      // company_code
      final String companyCode = _safeGet(prefs, 'company_code') ??
          _safeGet(prefs, 'companyCode') ??
          '';

      final String timestamp = DateTime.now().toIso8601String();
      final String devStatus = isEnabled ? 'on' : 'off';

      // ⚠️ Key 'developer_opions' (intentional typo) — Oracle ORDS bind variable
      //    :developer_opions in INSERT. Must match exactly.
      final Map<String, dynamic> body = {
        'emp_id': empId,
        'emp_name': empName,
        'company_code': companyCode,
        'timestamp': timestamp,
        'developer_opions': devStatus,
      };

      debugPrint('📡 [DEV OPTIONS] Posting: $body');

      // ── Online check ─────────────────────────────────────────────────
      final connectivity = await WfNet.check();
      final isOnline = connectivity.any((r) => r != ConnectivityResult.none);   // v10.5: a list

      if (isOnline) {
        if (await _sendToApi(body) == 'keep') {
          // Server error — queue mein save karo
          await _saveToQueue(prefs, body);
        } else {
          // Post success — purana pending queue bhi sync karo
          await syncPendingQueue();
        }
      } else {
        // Offline — queue mein save karo
        await _saveToQueue(prefs, body);
        debugPrint('📴 [DEV OPTIONS] Offline — data queued for later sync');
      }
    } catch (e) {
      // Silent fail — API error se clock-in block nahi hona chahiye
      debugPrint('⚠️ [DEV OPTIONS] _postToApi error (silent): $e');
    }
  }

  // ── HTTP POST helper — bool return karta hai (true = success) ────────────
  // Audit 23 Oct (SA-05): 'sent' | 'keep' (try later) | 'refused' (final 4xx: listed, not retried forever)
  static Future<String> _sendToApi(Map<String, dynamic> body) async {
    try {
      final response = await WfApi.eventPost('DEV_OPTIONS', Uri.parse(_apiUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      )
          .timeout(const Duration(seconds: 10));

      debugPrint(
          '📡 [DEV OPTIONS] API response: ${response.statusCode} ${response.body}');

      final outcome = WfApi.outcomeOf(response.statusCode, response.body);
      if (outcome == 'refused' && response.statusCode >= 400 && response.statusCode < 500) {
        await WfRefused.add(stream: 'Device checks', what: 'Developer options state', status: response.statusCode,
            code: WfApi.codeOf(response.body), message: WfApi.messageOf(response.body),
            at: DateTime.tryParse('${body['at_utc'] ?? ''}'));
        return 'refused';
      }
      return outcome == 'sent' ? 'sent' : 'keep';
    } catch (e) {
      debugPrint('⚠️ [DEV OPTIONS] _sendToApi error: $e');
      return 'keep';
    }
  }

  // ── Offline queue mein record save karo ──────────────────────────────────
  static Future<void> _saveToQueue(
      SharedPreferences prefs, Map<String, dynamic> body) async {
    body['at_utc'] ??= WfApi.atUtcNow();   // v10.6 (audit 2): the exact instant, kept with the queued record
    try {
      final raw = prefs.getString(_kPendingQueueKey);
      final List<dynamic> queue =
      raw != null ? jsonDecode(raw) as List<dynamic> : [];
      // Run 1 (Work-Force #4): a state is sent only when it changes — an unchanged state is not
      // queued again at every offline app start
      if (sameAsLastQueued(queue, body)) {
        debugPrint('💾 [DEV OPTIONS] unchanged — not queued again');
        return;
      }
      queue.add(body);
      await prefs.setString(_kPendingQueueKey, jsonEncode(queue));
      debugPrint(
          '💾 [DEV OPTIONS] Offline queue mein save hua. Size: ${queue.length}');
    } catch (e) {
      debugPrint('❌ [DEV OPTIONS] Queue save error: $e');
    }
  }

  /// Pure: [body]'s state equals the last queued one (nothing new to send).
  static bool sameAsLastQueued(List<dynamic> queue, Map<String, dynamic> body) {
    if (queue.isEmpty || queue.last is! Map) return false;
    return '${(queue.last as Map)['developer_opions']}' == '${body['developer_opions']}';
  }

  // ─── Internal helpers (unchanged) ────────────────────────────────────────

  static String? _safeGet(SharedPreferences prefs, String key) {
    try {
      final dynamic raw = prefs.get(key);
      if (raw == null) return null;
      final String val = raw.toString().trim();
      return val.isEmpty ? null : val;
    } catch (_) {
      return null;
    }
  }

  static String _safeGetFallback(
      SharedPreferences prefs, List<String> keys) {
    for (final key in keys) {
      final val = _safeGet(prefs, key);
      if (val != null) return val;
    }
    return '';
  }
}