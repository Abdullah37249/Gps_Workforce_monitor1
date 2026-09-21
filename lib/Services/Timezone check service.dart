import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'remote_config_service.dart';

/// Result of the device time-zone check (mirrors DevOptionsCheckResult).
class TimezoneCheckResult {
  final bool isAllowed;        // device offset is in the allowed list
  final String deviceOffset;   // e.g. "+05:00"
  final String deviceTzName;   // e.g. "PKT"
  final List<String> allowed;  // e.g. ["+05:00"]
  const TimezoneCheckResult({
    required this.isAllowed,
    required this.deviceOffset,
    required this.deviceTzName,
    required this.allowed,
  });
}

/// Time-zone validation — same pattern as DeveloperOptionsCheckService:
///   checkAndPost()  → evaluates; posts to EMP_TIMEZONE_LOG ONLY when the
///                     device zone is not allowed (changed from +05:00);
///                     queues offline, returns result.
///   syncPendingQueue() → drains the offline queue.
class TimezoneCheckService {
  static const String _kPendingQueueKey = 'timezone_log_pending_queue';

  static String _apiUrl() =>
      RemoteConfigService.getApiBaseUrl().replaceAll(RegExp(r'/+$'), '') +
          '/emptimezone/post/';

  static String currentOffset() {
    final o = DateTime.now().timeZoneOffset;
    final sign = o.isNegative ? '-' : '+';
    final h = o.inHours.abs().toString().padLeft(2, '0');
    final m = (o.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return '$sign$h:$m';
  }

  static Future<TimezoneCheckResult> checkAndPost() async {
    final String offset = currentOffset();
    final String name = DateTime.now().timeZoneName;
    final List<String> allowed = RemoteConfigService.getAllowedTimezoneOffsets();
    final bool ok = allowed.contains(offset);

    debugPrint('🌍 [TIMEZONE] device=$offset ($name) allowed=$allowed → ${ok ? "OK" : "BLOCK"}');

    // Post ONLY when the device is outside the allowed zone (a change from
    // +05:00). Normal +05:00 checks are not logged.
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
    if (failed.isEmpty) {
      await prefs.remove(_kPendingQueueKey);
    } else {
      await prefs.setString(_kPendingQueueKey, jsonEncode(failed));
    }
  }

  static Future<void> _postToApi({
    required String offset,
    required String tzName,
    required bool isAllowed,
    required List<String> allowed,
  }) async {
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
        'timestamp': DateTime.now().toIso8601String(),
        'device_timezone': offset,
        'timezone_name': tzName,
        'allowed_timezones': allowed.join(','),
        'timezone_status': isAllowed ? 'ok' : 'changed',
      };
      debugPrint('📡 [TIMEZONE] Posting: $body');

      bool online = true;
      try {
        final c = await Connectivity().checkConnectivity();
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
      final r = await http
          .post(Uri.parse(_apiUrl()),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode(body))
          .timeout(const Duration(seconds: 10));
      debugPrint('📡 [TIMEZONE] API response: ${r.statusCode} ${r.body}');
      return r.statusCode >= 200 && r.statusCode < 300;
    } catch (e) {
      debugPrint('⚠️ [TIMEZONE] _sendToApi error: $e');
      return false;
    }
  }

  static Future<void> _saveToQueue(SharedPreferences prefs, Map<String, dynamic> body) async {
    try {
      final raw = prefs.getString(_kPendingQueueKey);
      final List<dynamic> queue = raw != null ? jsonDecode(raw) as List<dynamic> : [];
      queue.add(body);
      if (queue.length > 200) queue.removeRange(0, queue.length - 200);
      await prefs.setString(_kPendingQueueKey, jsonEncode(queue));
    } catch (e) {
      debugPrint('❌ [TIMEZONE] Queue save error: $e');
    }
  }
}