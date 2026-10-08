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
import 'wf_server.dart';

import '../ui/app_ui.dart';
import '../AppColors.dart';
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

    final List<dynamic> failed = [];

    for (final item in queue) {
      final body = Map<String, dynamic>.from(item as Map);
      final ok = await _sendToApi(body);
      if (!ok) failed.add(item);
    }

    if (failed.isEmpty) {
      await prefs.remove(_kPendingQueueKey);
      debugPrint('✅ [DEV OPTIONS] Queue fully synced — cleared');
    } else {
      await prefs.setString(_kPendingQueueKey, jsonEncode(failed));
      debugPrint('⚠️ [DEV OPTIONS] ${failed.length} record(s) still pending');
    }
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
        final ok = await _sendToApi(body);
        if (!ok) {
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
  static Future<bool> _sendToApi(Map<String, dynamic> body) async {
    try {
      final response = await WfApi.eventPost('DEV_OPTIONS', Uri.parse(_apiUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      )
          .timeout(const Duration(seconds: 10));

      debugPrint(
          '📡 [DEV OPTIONS] API response: ${response.statusCode} ${response.body}');

      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (e) {
      debugPrint('⚠️ [DEV OPTIONS] _sendToApi error: $e');
      return false;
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
      queue.add(body);
      await prefs.setString(_kPendingQueueKey, jsonEncode(queue));
      debugPrint(
          '💾 [DEV OPTIONS] Offline queue mein save hua. Size: ${queue.length}');
    } catch (e) {
      debugPrint('❌ [DEV OPTIONS] Queue save error: $e');
    }
  }

  // ────────────────────────────────────────────────────────────────────────
  // showBlockingDialog()  (unchanged)
  // ────────────────────────────────────────────────────────────────────────
  static Future<void> showBlockingDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: AppColors.cardBg,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 22),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(28),
          side: BorderSide(color: AppColors.divider),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconTile(icon: Icons.developer_mode_rounded, color: AppColors.error, background: AppColors.errorBg, size: 56),
              const SizedBox(height: 12),
              Text(
                'Developer Options Enabled',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary),
              ),
              const SizedBox(height: 8),
              Text(
                'Developer Options are currently ON.\nPlease turn them OFF to mark attendance.',
                style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.errorBg.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  'Settings → System → Developer Options → Turn Off',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, height: 1.4, color: AppColors.error),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: AppButton(
                      label: 'Close',
                      kind: AppButtonKind.secondary,
                      height: 48,
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppButton(
                      label: 'Open Settings',
                      kind: AppButtonKind.danger,
                      height: 48,
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        const MethodChannel(
                          'com.metaxperts.GPS_Workforce_Monitor/location_monitor',   // v10.5 (audit 15)
                        )
                            .invokeMethod('openDeveloperSettings')
                            .catchError((_) {});
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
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