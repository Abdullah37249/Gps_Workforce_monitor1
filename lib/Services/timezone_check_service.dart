import 'wf_consent.dart';
import 'wf_api.dart';
import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wf_dropped.dart';

import '../Database/db_helper.dart';
import 'wf_outbox.dart';
import 'wf_server.dart';

/// Result of the device time-zone check (mirrors DevOptionsCheckResult).
class TimezoneCheckResult {
  final bool isAllowed;        // device offset is in the allowed list
  final String deviceOffset;   // e.g. "+05:00"
  final String deviceTzName;   // IANA, e.g. "Asia/Dubai"
  final List<String> allowed;  // IANA, from /config company.allowedTimezones
  const TimezoneCheckResult({
    required this.isAllowed,
    required this.deviceOffset,
    required this.deviceTzName,
    required this.allowed,
  });
}

/// Time-zone validation — same pattern as DeveloperOptionsCheckService:
///   checkAndPost()  → evaluates; posts a TIMEZONE event ONLY when the
///                     phone's zone is not one of the company's allowed zones;
///                     queues offline, returns result.
///   syncPendingQueue() → drains the offline queue.
class TimezoneCheckService {
  static const String _kPendingQueueKey = 'timezone_log_pending_queue';

  static String _apiUrl() =>
      '${WfServer.mobile}/events';

  static String currentOffset() {
    final o = DateTime.now().timeZoneOffset;
    final sign = o.isNegative ? '-' : '+';
    final h = o.inHours.abs().toString().padLeft(2, '0');
    final m = (o.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return '$sign$h:$m';
  }

  /// v10.5 (audit 6): the phone's IANA zone (read fresh — the employee may have just changed it)
  /// against the company's allowed zones from /config (`company.allowedTimezones`, the same list
  /// the server checks at clock-in). Before /config was ever loaded nothing is blocked here; the
  /// server still decides.
  static Future<TimezoneCheckResult> checkAndPost() async {
    final String offset = currentOffset();
    WfApi.resetTz();
    final String name = await WfApi.tz();
    final prefs = await SharedPreferences.getInstance();
    final List<String> allowed = prefs.getStringList('wf_allowed_timezones') ?? const <String>[];
    final bool ok = allowed.isEmpty || allowed.contains(name);

    debugPrint('🌍 [TIMEZONE] device=$name ($offset) allowed=$allowed → ${ok ? "OK" : "BLOCK"}');

    // Posted ONLY when the phone's zone is not allowed.
    if (!ok) {
      await _postToApi(offset: offset, tzName: name, isAllowed: ok, allowed: allowed);
    }

    return TimezoneCheckResult(
        isAllowed: ok, deviceOffset: offset, deviceTzName: name, allowed: allowed);
  }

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

    debugPrint('🔄 [TIMEZONE] Pending queue sync — ${queue.length} record(s)');
    final List<dynamic> failed = [];
    for (final item in queue) {
      final body = Map<String, dynamic>.from(item as Map);
      if (!await _sendToApi(body)) failed.add(item);
    }
    // v10.5 (audit MEDIUM): records added WHILE sending are kept (the queue was overwritten)
    await prefs.reload();
    List<dynamic> now = [];
    try { now = jsonDecode(prefs.getString(_kPendingQueueKey) ?? '[]') as List<dynamic>; } catch (_) {}
    final rest = [...failed, ...now.skip(queue.length)];
    if (rest.isEmpty) {
      await prefs.remove(_kPendingQueueKey);
    } else {
      await prefs.setString(_kPendingQueueKey, jsonEncode(rest));
    }
  }

  static Future<void> _postToApi({
    required String offset,
    required String tzName,
    required bool isAllowed,
    required List<String> allowed,
  }) async {
    if (!await WfConsent.recordingAllowed()) return;   // v10.10 (D-86): nothing recorded before consent
    try {
      final prefs = await SharedPreferences.getInstance();
      final String empId = (prefs.get('emp_id') ?? prefs.getString('userId') ?? '').toString();
      final String empName = prefs.getString('userName') ?? prefs.getString('emp_name') ?? '';
      final String companyCode = DBHelper.getCompanyCode() ?? prefs.getString('companyCode') ?? '';
      if (empId.isEmpty || companyCode.isEmpty) return;

      final Map<String, dynamic> body = {
        'emp_id': empId,
        'emp_name': empName,
        'company_code': companyCode,
        'timestamp': DateTime.now().toUtc().toIso8601String(),   // v10.10: UTC (was local, no offset)
        'device_timezone': offset,
        'timezone_name': tzName,
        'allowed_timezones': allowed.join(','),
        'timezone_status': isAllowed ? 'ok' : 'changed',
      };
      debugPrint('📡 [TIMEZONE] Posting: $body');

      bool online = true;
      try {
        final c = await WfNet.check();
        online = c.isNotEmpty && c.any((e) => e != ConnectivityResult.none);
      } catch (_) {}

      if (online) {
        if (!await _sendToApi(body)) {
          await _saveToQueue(prefs, body);
        } else {
          await syncPendingQueue();
        }
      } else {
        await _saveToQueue(prefs, body);
      }
    } catch (e) {
      debugPrint('⚠️ [TIMEZONE] _postToApi error (silent): $e');
    }
  }

  static Future<bool> _sendToApi(Map<String, dynamic> body) async {
    try {
      final r = await WfApi.eventPost('TIMEZONE', Uri.parse(_apiUrl()),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode(body))
          .timeout(const Duration(seconds: 10));
      debugPrint('📡 [TIMEZONE] API response: ${r.statusCode} ${r.body}');
      // v10.5: a refusal for good (4xx other than 401/423/426/429) leaves the queue too
      final c = r.statusCode;
      return (c >= 200 && c < 300) || (c >= 400 && c < 500 && !const {401, 423, 426, 429}.contains(c));
    } catch (e) {
      debugPrint('⚠️ [TIMEZONE] _sendToApi error: $e');
      return false;
    }
  }

  static Future<void> _saveToQueue(SharedPreferences prefs, Map<String, dynamic> body) async {
    body['at_utc'] ??= WfApi.atUtcNow();   // v10.6 (audit 2): the exact instant, kept with the queued record
    try {
      final raw = prefs.getString(_kPendingQueueKey);
      final List<dynamic> queue = raw != null ? jsonDecode(raw) as List<dynamic> : [];
      queue.add(body);
      await WfDropped.note('timezone_checks', WfDropped.over(queue.length, 200));   // Phase 1 (E6)
      if (queue.length > 200) queue.removeRange(0, queue.length - 200);
      await prefs.setString(_kPendingQueueKey, jsonEncode(queue));
    } catch (e) {
      debugPrint('❌ [TIMEZONE] Queue save error: $e');
    }
  }
}