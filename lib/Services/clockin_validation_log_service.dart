import 'wf_api.dart';
import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'session_beacon_service.dart';
import 'wf_outbox.dart';
import 'wf_refused.dart';
import 'wf_server.dart';

/// Posts every FAILED (and optionally warned) pre-clock-in check to the
/// server table CLOCKIN_VALIDATION_LOG so admins can see who was blocked,
/// by which check, and why. Queued in prefs when offline; drained later.
class ClockInValidationLogService {
  ClockInValidationLogService._();
  static final instance = ClockInValidationLogService._();

  static const _kQueue = 'clockin_validation_queue_v1';

  static String _url() =>
      '${WfServer.mobile}/events';

  static String _tzOffset() {
    final o = DateTime.now().timeZoneOffset;
    final sign = o.isNegative ? '-' : '+';
    final h = o.inHours.abs().toString().padLeft(2, '0');
    final m = (o.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return '$sign$h:$m';
  }

  /// Fire-and-forget. [status] = 'FAILED' | 'WARNING'.
  Future<void> log({
    required String checkId,
    required String checkTitle,
    required String status,
    required String detail,
    String? fix,
    double? lat,
    double? lng,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final empId = (prefs.get('emp_id') ?? prefs.getString('userId') ?? '').toString();
      final company = DBHelper.getCompanyCode() ?? prefs.getString('companyCode') ?? '';
      if (empId.isEmpty || company.isEmpty) return;

      final body = <String, String>{
        'emp_id': empId,
        'company_code': company,
        'emp_name': (prefs.getString('userName') ?? '').toString(),
        'check_id': checkId,
        'check_title': checkTitle,
        'status': status,
        'detail': detail,
        'fix_hint': fix ?? '',
        'device_time': DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now()),
        'device_tz': _tzOffset(),
        'device_tz_name': DateTime.now().timeZoneName,
        'install_id': await SessionBeaconService.installId(),
        'lat': lat?.toString() ?? '',
        'lng': lng?.toString() ?? '',
      };
      if (!await _post(body)) await _enqueue(prefs, body);
    } catch (e) {
      debugPrint('⚠️ [ValidationLog] $e');
    }
  }

  Future<bool> _post(Map<String, String> body) async {
    try {
      final r = await WfNet.check();
      if (r.isEmpty || r.every((e) => e == ConnectivityResult.none)) return false;
    } catch (_) {}
    try {
      final resp = await WfApi.eventPost('CLOCKIN_CHECK', Uri.parse(_url()),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode(body))
          .timeout(const Duration(seconds: 12));
      // v10.10 (run 1 S7): any 2xx is sent; a final refusal is listed and dropped (it would
      // otherwise wait forever); only a hold / try-later answer keeps it.
      final out = WfApi.outcomeOf(resp.statusCode, resp.body);
      if (out == 'refused') {
        debugPrint('⚠️ [ValidationLog] refused ${resp.statusCode} ${resp.body}');
        await WfRefused.add(stream: 'Clock-in checks', what: body['check_id'] ?? 'check',
            status: resp.statusCode, code: WfApi.codeOf(resp.body), message: WfApi.messageOf(resp.body));
        return true;
      }
      if (out == 'keep') debugPrint('⚠️ [ValidationLog] kept ${resp.statusCode}');
      return out == 'sent';
    } catch (e) {
      debugPrint('⚠️ [ValidationLog] $e');
      return false;
    }
  }

  Future<void> _enqueue(SharedPreferences prefs, Map<String, String> body) async {
    body['at_utc'] ??= WfApi.atUtcNow();   // v10.6 (audit 2)
    final list = _read(prefs)..add(body);
    if (list.length > 200) list.removeRange(0, list.length - 200);
    await prefs.setString(_kQueue, jsonEncode(list));
  }

  List<Map<String, String>> _read(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_kQueue);
      if (raw == null || raw.isEmpty) return [];
      return (jsonDecode(raw) as List).map((e) => Map<String, String>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Sends queued entries oldest-first; stops at first failure.
  Future<void> flushQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _read(prefs);
    while (list.isNotEmpty) {
      if (!await _post(list.first)) break;
      list.removeAt(0);
      await prefs.setString(_kQueue, jsonEncode(list));
    }
  }
}