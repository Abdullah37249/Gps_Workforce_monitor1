import 'package:flutter/foundation.dart';
import 'wf_api.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'wf_server.dart';
import 'wf_time_check.dart';

class TimeSyncService {
  // ✅ POST endpoint — jab time mismatch ho tab yahan log karo
  static const String _timeMismatchLogApi =
      '${WfServer.mobile}/events';

  // 2 minutes tolerance in milliseconds
  static const int timeToleranceMs = WfTimeCheck.toleranceMs;

  /// v10.12 (P1 time check): the phone clock against the Work-Force server, with network delay
  /// compensated (rtt/2) and a verdict that does not blame automatic time when it is on.
  ///   isValid = false only for auto_time_off / clock_mismatch (clock-in blocked);
  ///   unverified (no server time) follows the offline policy: allowed, [verified] = false.
  static Future<TimeSyncResult> validateDeviceTime({TimeCheck? check}) async {
    final c = check ?? await WfTimeCheck.run();
    final now = DateTime.now();
    final off = c.offsetMs;
    final server = off == null ? null : now.subtract(Duration(milliseconds: off));
    if (c.verdict == TimeVerdict.clockMismatch && server != null) {
      await _postMismatchLog(serverTime: _fmt(server), deviceTime: _fmt(now));
    }
    final msg = WfTimeCheck.message(c);
    return TimeSyncResult(
      isValid: !c.blocks,
      serverTime: server == null ? '—' : _fmt(server),
      deviceTime: _fmt(now),
      differenceMs: (off ?? 0).abs(),
      message: msg.fix ?? msg.title,
      verdict: c.verdict,
      check: c,
    );
  }

  // ────────────────────────────────────────────────────────────────────────
  // _postMismatchLog()
  //
  // Table : TIME_DIFFERENCE_WITH_SERVER
  // Fields: emp_id, emp_name, company_code, mobile_timestamp, server_timestamp
  // Sirf tab call hota hai jab time mismatch ho.
  // Silent fail — agar post nahi hua to clock-in block nahi hoga.
  // ────────────────────────────────────────────────────────────────────────
  static Future<void> _postMismatchLog({
    required String serverTime,
    required String deviceTime,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // emp_id
      final dynamic empIdRaw = prefs.get('emp_id') ?? prefs.get('userId');
      final dynamic empId = (empIdRaw is int)
          ? empIdRaw
          : int.tryParse(empIdRaw?.toString() ?? '') ?? (empIdRaw?.toString() ?? '');

      // emp_name — multiple key fallback
      final String empName =
          prefs.getString('emp_name')      ??
              prefs.getString('empName')       ??
              prefs.getString('userName')      ??
              prefs.getString('employee_name') ??
              prefs.getString('name')          ?? '';

      // company_code
      final String companyCode =
          prefs.getString('company_code') ??
              prefs.getString('companyCode')  ?? '';

      final Map<String, dynamic> body = {
        'emp_id':           empId,
        'emp_name':         empName,
        'company_code':     companyCode,
        'mobile_timestamp': deviceTime,        // phone ka time
        'server_timestamp': serverTime,        // server ka time
      };

      debugPrint('📤 [TimeSync] Mismatch POST → $_timeMismatchLogApi');
      debugPrint('📤 [TimeSync] Body → ${jsonEncode(body)}');

      // v10.10 (audit week 1): kept on the phone when offline (was lost), with its exact instant
      await WfApi.eventPostQueued('TIME_DIFF', {...body, 'at_utc': WfApi.atUtcNow()});
    } catch (e) {
      // Silent fail — log karo bas
      debugPrint('⚠️ [TimeSync] Mismatch log POST error (silent): $e');
    }
  }

  // ─── Helpers (unchanged) ──────────────────────────────────────────────────

  static String _fmt(DateTime dt) =>
      '${dt.year}-${_p(dt.month)}-${_p(dt.day)} '
          '${_p(dt.hour)}:${_p(dt.minute)}:${_p(dt.second)}';

  static String _p(int n) => n.toString().padLeft(2, '0');

}

// ─── Result model (unchanged) ─────────────────────────────────────────────────

class TimeSyncResult {
  final bool isValid;
  final String serverTime;  // e.g. "2026-05-19 10:11:35"
  final String deviceTime;  // e.g. "2026-05-19 10:11:38"
  final int differenceMs;   // absolute difference in milliseconds
  final String message;
  /// v10.12 (P1 time check): ok | auto_time_off | clock_mismatch | unverified
  final String verdict;
  final TimeCheck? check;
  bool get verified => verdict != TimeVerdict.unverified;

  TimeSyncResult({
    this.verdict = TimeVerdict.ok,
    this.check,
    required this.isValid,
    required this.serverTime,
    required this.deviceTime,
    required this.differenceMs,
    required this.message,
  });
}