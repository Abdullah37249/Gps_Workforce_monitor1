import 'wf_api.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ⚠️  Adjust this import path to match your project structure
import '../Database/db_helper.dart';
import 'wf_server.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// SyncReportService
//
// After every sync (manual or automatic) a SYNC_REPORT event is sent to our server.
//
// Usage:
//   final snap = await SyncReportService.captureSnapshot();   // sync se PEHLE
//   // ... apna sync karo ...
//   unawaited(SyncReportService.postReport(syncType: 'Auto', beforeCounts: snap));
// ═══════════════════════════════════════════════════════════════════════════════

class SyncReportService {

  // v7: the report goes to our server as a SYNC_REPORT event (no gpssync/post).

  /// Step 1 — Sync se PEHLE call karo.
  /// Local DB ke current unsynced counts ka snapshot return karta hai.
  static Future<Map<String, int>> captureSnapshot() async {
    try {
      return await DBHelper().getUnpostedCountsFromDB();
    } catch (e) {
      debugPrint('⚠️ [SYNC REPORT] captureSnapshot error: $e');
      return {};
    }
  }

  /// Step 2 — Sync ke BAAD call karo.
  /// beforeCounts se afterCounts subtract karke kya actually sync hua wo calculate karta hai,
  /// phir Oracle API par POST karta hai.
  static Future<void> postReport({
    required String syncType,              // 'Manual' ya 'Auto'
    required Map<String, int> beforeCounts,
    bool force = false,                    // true = report even if nothing moved
  }) async {
    try {
      // ── After counts (current DB state post-sync) ─────────────────────
      final afterCounts = await DBHelper().getUnpostedCountsFromDB();

      // ── Calculate what was actually synced (before - after) ───────────
      int calc(String key) {
        final before = beforeCounts[key] ?? 0;
        final after  = afterCounts[key]  ?? 0;
        return (before - after).clamp(0, before);
      }

      final clockIn  = calc('Clock In');
      final clockOut = calc('Clock Out');
      final location = calc('Location');
      final leave    = calc('Leave');
      final gpsTrack = calc('GPS Track');
      final selfie   = calc('Selfie');
      final fakeGps  = calc('Fake GPS');
      final battery  = calc('Battery');
      final powerOff = calc('Power Off');

      final totalSynced = clockIn + clockOut + location + leave +
          gpsTrack + selfie + fakeGps + battery + powerOff;

      // ── Manual "Sync Now" is ALWAYS reported (even when nothing was left
      // to post) so the sync table carries the verified time shown in-app.
      // Auto syncs are still skipped when nothing moved.
      if (totalSynced == 0 && !force && syncType != 'Manual') {
        debugPrint('📊 [SYNC REPORT] Nothing synced — report skipped');
        return;
      }

      // ── Employee info — multiple key fallbacks ────────────────────────
      final prefs = await SharedPreferences.getInstance();

      final empId = _readPrefsString(prefs, ['emp_id', 'userId', 'user_id']);
      final empName = _readPrefsString(prefs, [
        'emp_name', 'empName', 'employee_name', 'name', 'userName',
      ]);
      final companyCode = _readPrefsString(prefs, [
        'company_code', 'companyCode', 'prefCompanyCode',
        'COMPANY_CODE', 'comp_code',
      ]);

      if (empId.isEmpty || companyCode.isEmpty) {
        debugPrint('⚠️ [SYNC REPORT] emp_id or company_code missing — skipping');
        return;
      }

      // ── sync_time = the "Verified" time shown in the app (navbar / card) ─
      // Same source (attendance_last_verify_at pref) so the server table and
      // the screen always show the identical timestamp. Falls back to now.
      DateTime syncTime = DateTime.now();
      final String? lv = prefs.getString('attendance_last_verify_at');
      if (lv != null) syncTime = DateTime.tryParse(lv) ?? syncTime;

      // ── Run 1 (Work-Force #7): ONE report per sync ──────────────────────
      // The auto sync (timer card) and the verification (attendance sync) both report, with the
      // same sync_time but counts taken at different moments — two SYNC_REPORTs for one sync.
      // The first one for a sync_time is sent; the other is skipped.
      final syncKey = syncTime.toUtc().toIso8601String();
      if (!claim(syncKey, prefs.getString(kLastReported))) {
        debugPrint('📊 [SYNC REPORT] already reported for $syncKey — skipped');
        return;
      }

      // ── Build payload ─────────────────────────────────────────────────
      final payload = {
        'emp_id':       empId,
        'emp_name':     empName,
        'company_code': companyCode,
        // v10.10 (Work-Force): UTC with Z — a local text was read in a stale zone after a zone change
        'sync_time':    syncTime.toUtc().toIso8601String(),
        'sync_type':    syncType,
        'total_synced': totalSynced,
        'clock_in':     clockIn,
        'clock_out':    clockOut,
        'location':     location,
        'leave_count':  leave,
        'gps_track':    gpsTrack,
        'selfie':       selfie,
        'fake_gps':     fakeGps,
        'battery':      battery,
        'power_off':    powerOff,
      };

      debugPrint('📊 [SYNC REPORT] Posting → $syncType | Total: $totalSynced | $payload');

      // ── POST ──────────────────────────────────────────────────────────
      // Same base URL as every other API (was a hard-coded https:// host,
      // which fails silently when TLS isn't configured on the server).
      final url  = Uri.parse('${WfServer.mobile}/events');
      final response = await WfApi.eventPost('SYNC_REPORT', url,
        headers: {
          'Content-Type': 'application/json',
          'Accept':        'application/json',
        },
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 10));

      debugPrint('📊 [SYNC REPORT] → $url  ${response.statusCode}  ${response.body}');
      if (response.statusCode >= 200 && response.statusCode < 300) {
        await prefs.setString(kLastReported, syncKey);
        // Diagnostics "Last sync": a finished sync run counts, even with 0 records
        await prefs.setString('wf_last_sync_any_at', DateTime.now().toIso8601String());
      } else {
        _inFlight.remove(syncKey);   // not sent: the next sync may report it
      }
      if (response.statusCode == 200 || response.statusCode == 201) {
        debugPrint('✅ [SYNC REPORT] Posted — '
            '$syncType | Total:$totalSynced | '
            'In:$clockIn Out:$clockOut GPS:$gpsTrack Loc:$location');
      } else {
        debugPrint('⚠️ [SYNC REPORT] Server ${response.statusCode}: ${response.body}');
      }

    } on SocketException {
      _inFlight.clear();
      debugPrint('⚠️ [SYNC REPORT] No internet — skipped');
    } on TimeoutException {
      _inFlight.clear();
      debugPrint('⚠️ [SYNC REPORT] Timeout — skipped');
    } catch (e) {
      _inFlight.clear();
      debugPrint('❌ [SYNC REPORT] Error: $e');
    }
  }

  /// The sync_time of the last report the server took.
  static const String kLastReported = 'wf_sync_report_last_time';

  /// sync_times being reported now (two reporters can run at the same moment).
  static final Set<String> _inFlight = {};

  /// Claims the report for [syncKey]: false when it was reported already ([lastReported]) or is
  /// being reported right now.
  static bool claim(String syncKey, String? lastReported) {
    if (!shouldReport(syncKey, lastReported, _inFlight)) return false;
    _inFlight.add(syncKey);
    return true;
  }

  /// Pure: a report for [syncKey] is due when it is neither the last one sent nor in flight.
  @visibleForTesting
  static bool shouldReport(String syncKey, String? lastReported, Set<String> inFlight) =>
      syncKey != lastReported && !inFlight.contains(syncKey);

  // ── Helper: try multiple SharedPreferences keys, return first non-empty ──
  static String _readPrefsString(SharedPreferences prefs, List<String> keys) {
    for (final key in keys) {
      try {
        final val = prefs.get(key)?.toString().trim() ?? '';
        if (val.isNotEmpty) return val;
      } catch (_) {}
    }
    return '';
  }
}
