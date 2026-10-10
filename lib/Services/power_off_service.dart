import 'wf_refused.dart';


import 'wf_api.dart';
import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../Database/db_helper.dart';
import 'wf_server.dart';

class PowerOffService {
  // v7: power-off events go to our server only (POST /events, see below).

  // Bridge keys — written once by PowerOffReceiver.kt (native side) or by
  // _capturePendingShutdownTime() in main.dart. These are only read ONCE,
  // moved into the local DB, then cleared. The DB — not SharedPreferences —
  // is now the source of truth for retry/offline safety.
  static const String _keyPowerOff = 'pending_power_off';
  static const String _keyPowerOffTime = 'pending_power_off_time';
  static const String _keyLastActive = 'last_active_time';

  static StreamSubscription<List<ConnectivityResult>>? _connSub;

  /// Call once (e.g. from main()) to auto-sync pending power-off events the
  /// moment connectivity is restored — not just on app start.
  static void startConnectivityListener() {
    _connSub?.cancel();
    _connSub = Connectivity().onConnectivityChanged.listen((results) async {
      final hasNet = results.any((r) => r != ConnectivityResult.none);
      if (hasNet) {
        debugPrint('[PowerOff] Connectivity restored — attempting sync...');
        await syncPendingPowerOffEvents();
      }
    });
  }

  /// Har 60 second mein call karo — timer_card se
  static Future<void> saveLastActiveTime() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final time = _fmt(now);
      await prefs.setString(_keyLastActive, time);
      debugPrint('[PowerOff] last_active_time saved: $time');
    } catch (e) {
      debugPrint('[PowerOff] saveLastActiveTime error: $e');
    }
  }

  /// Step 1: Move whatever the native PowerOffReceiver left in
  /// SharedPreferences into the local DB (durable, queryable, retry-safe).
  /// Safe to call anytime — no-op if there's nothing pending.
  static Future<void> migratePendingEventToDb() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();

      final pendingJson = prefs.getString(_keyPowerOff);
      if (pendingJson == null || pendingJson.isEmpty) {
        return;
      }

      debugPrint('[PowerOff] Found pending bridge event: $pendingJson');

      final Map<String, dynamic> data = jsonDecode(pendingJson);

      // event_time = exact power-off (shutdown) moment. Prefer the dedicated
      // stored time key, fall back to whatever was embedded in the JSON.
      final storedTime = prefs.getString(_keyPowerOffTime);
      final eventTime = (storedTime != null && storedTime.isNotEmpty)
          ? storedTime
          : (data['event_time']?.toString() ?? _fmt(DateTime.now()));

      final empId = data['emp_id']?.toString() ?? '';
      final empName = data['emp_name']?.toString() ?? '';
      final companyCode = data['company_code']?.toString() ?? '';

      if (empId.isEmpty) {
        debugPrint('[PowerOff] emp_id empty — discarding bridge event');
      } else {
        await DBHelper().insertPowerOffEvent(
          empId: empId,
          empName: empName,
          companyCode: companyCode,
          eventTime: eventTime,
        );
        debugPrint('[PowerOff] Migrated to DB → empId=$empId eventTime=$eventTime');
      }

      // Clear the bridge keys now that it's safely in the DB.
      await prefs.remove(_keyPowerOff);
      await prefs.remove(_keyPowerOffTime);
      await prefs.remove(_keyLastActive);
    } catch (e) {
      debugPrint('[PowerOff] migratePendingEventToDb error: $e');
    }
  }

  /// Step 2: Post every unsynced DB row to the server. Rows that fail
  /// (offline, timeout, server error) simply stay unsynced and are retried
  /// next time this is called — from app start, connectivity-restore, or
  /// a periodic timer. event_time is NEVER overwritten; only synced_time
  /// and the synced flag change once a row is posted successfully.
  static Future<void> syncPendingPowerOffEvents() async {
    try {
      final db = DBHelper();
      final pending = await db.getPendingPowerOffEvents();

      if (pending.isEmpty) {
        debugPrint('[PowerOff] No pending power-off events to sync.');
        return;
      }

      debugPrint('[PowerOff] ${pending.length} pending power-off event(s) to sync.');

      for (final row in pending) {
        final id = row['id'] as int;
        final syncedTime = _fmt(DateTime.now());

        final payload = {
          'emp_id': row['emp_id'],
          'emp_name': row['emp_name'],
          'company_code': row['company_code'],
          'power_off': 'yes',
          'event_time': row['event_time'],
          if (row['at_utc'] != null) 'at_utc': row['at_utc'],   // v10.6 (audit 2)
          'synced_time': syncedTime,
        };

        try {
          final response = await WfApi.eventPost('POWER_OFF', Uri.parse('${WfServer.mobile}/events'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
              .timeout(const Duration(seconds: 15));

          // v10.10 (run 1 S7): 2xx sent; hold / later kept; any other refusal listed and dropped.
          final out = WfApi.outcomeOf(response.statusCode, response.body);
          if (out == 'sent') {
            await db.markPowerOffEventSynced(id, syncedTime);
            debugPrint('[PowerOff] id=$id synced OK → HTTP ${response.statusCode}');
          } else if (out == 'refused') {
            await WfRefused.add(stream: 'Power off', what: 'event ${row['event_time']}',
                status: response.statusCode, code: WfApi.codeOf(response.body), message: WfApi.messageOf(response.body));
            await db.markPowerOffEventSynced(id, syncedTime);
            debugPrint('[PowerOff] id=$id refused → HTTP ${response.statusCode}. Dropped.');
          } else {
            debugPrint('[PowerOff] id=$id server error → HTTP ${response.statusCode}. Will retry.');
          }
        } catch (e) {
          debugPrint('[PowerOff] id=$id post failed (offline?): $e. Will retry.');
          // Stop trying the rest this round if we're clearly offline —
          // avoids burning through timeouts for every pending row.
          break;
        }
      }
    } catch (e) {
      debugPrint('[PowerOff] syncPendingPowerOffEvents error: $e');
    }
  }

  /// Convenience wrapper: migrate bridge event (if any) then attempt sync.
  /// Call this from app start, connectivity-restored callback, and any
  /// periodic background check.
  static Future<void> checkAndPostPowerOffEvent() async {
    await migratePendingEventToDb();
    await syncPendingPowerOffEvents();
  }

  static String _fmt(DateTime t) {
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}'
        'T${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
  }
}