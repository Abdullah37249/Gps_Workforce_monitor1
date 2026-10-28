import 'wf_refused.dart';
import 'wf_usage.dart';
// ═══════════════════════════════════════════════════════════════════════════
// battery_sync.dart
// Complete battery mode tracking: detect → save locally → sync in background
// Works offline or online. Add this ONE file to your project.
//
// ⚠️ IMPORTANT: is file mein sirf watcher/service DEFINE hote hain.
// Inhein kaam karne ke liye kisi ek jagah (jaise Clock-In hone par)
// BatteryLifecycleWatcher(...).start() explicitly CALL karna zaroori hai —
// warna _checkAndReport() kabhi chalega hi nahi aur na local insert hoga
// na hi Oracle par POST jayega. Neeche debug prints add kiye hain taake
// exactly pata chale flow kahan atak raha hai.
// ═══════════════════════════════════════════════════════════════════════════

import 'wf_consent.dart';
import 'wf_api.dart';
import 'dart:convert';
import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'wf_server.dart';

// ─────────────────────────────────────────────────────────────────────────
// 1) NATIVE BRIDGE — MainActivity.kt ke "getBatteryMode" method ko call karta hai
// ─────────────────────────────────────────────────────────────────────────
class BatteryService {
  // ✅ FIXED: Match MainActivity.kt ka MQTT_CHANNEL
  static const MethodChannel _channel =
  MethodChannel('com.metaxperts.gps_workforce/service');

  /// Returns "UNRESTRICTED" / "RESTRICTED" / "OPTIMIZED" / "UNKNOWN"
  static Future<String> getBatteryMode() async {
    debugPrint('🔍 [BatteryService] getBatteryMode() CALLED — invoking native channel...');
    try {
      final String mode = await _channel.invokeMethod('getBatteryMode');
      debugPrint('🔋 [BatteryService] ✅ Native returned mode=$mode');
      return mode;
    } on MissingPluginException catch (e) {
      debugPrint('🚨 [BatteryService] MissingPluginException — channel name mismatch '
          'ya MainActivity mein handler register nahi. Detail: $e');
      return 'UNKNOWN';
    } on PlatformException catch (e) {
      debugPrint('🚨 [BatteryService] PlatformException from native side: '
          'code=${e.code} message=${e.message} details=${e.details}');
      return 'UNKNOWN';
    } catch (e, st) {
      debugPrint('❌ [BatteryService] Unexpected error: $e');
      debugPrint('❌ [BatteryService] StackTrace: $st');
      return 'UNKNOWN';
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────
// 2) TABLE DEFINITION — db_helper.dart mein already add ki gayi
//    batteryEventsTable / insertBatteryEvent / getPendingBatteryEvents /
//    markBatteryEventSynced methods ko yahan se use kiya ja raha hai.
// ─────────────────────────────────────────────────────────────────────────

// ─────────────────────────────────────────────────────────────────────────
// 3) API SERVICE — Oracle ORDS endpoint par POST
// ─────────────────────────────────────────────────────────────────────────
class BatteryEventsApiService {
  static const String _endpoint =
      '${WfServer.mobile}/events';

  static Future<bool> postBatteryEvent({
    required String empId,
    required String empName,
    required String companyCode,
    required String batteryMode,
    required String eventTime,
    String? atUtc,
  }) async {
    debugPrint(
        '📡 [BatteryApi] POST → url=$_endpoint empId=$empId mode=$batteryMode time=$eventTime');
    try {
      final response = await WfApi.eventPost('BATTERY_MODE', Uri.parse(_endpoint),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonEncode({
          'emp_id': empId,
          'emp_name': empName,
          'company_code': companyCode,
          'battery_mode': batteryMode,
          'event_time': eventTime,
          if (atUtc != null) 'at_utc': atUtc,   // v10.6 (audit 2)
          'synced': 1,
        }),
      )
          .timeout(const Duration(seconds: 15));

      debugPrint('📡 [BatteryApi] Response status=${response.statusCode}');
      debugPrint('📡 [BatteryApi] Response body=${response.body}');

      // v10.10 (run 1 S7): 2xx sent; hold / later kept; any other refusal listed and dropped
      // (true = done with the row, so it stops waiting).
      final out = WfApi.outcomeOf(response.statusCode, response.body);
      if (out == 'refused') {
        await WfRefused.add(stream: 'Battery', what: '$batteryMode $eventTime',
            status: response.statusCode, code: WfApi.codeOf(response.body), message: WfApi.messageOf(response.body));
        return true;
      }
      final ok = out == 'sent';
      if (ok) {
        debugPrint('✅ [BatteryApi] POST accepted by server');
      } else {
        debugPrint('❌ [BatteryApi] Server rejected — status=${response.statusCode} body=${response.body}');
      }
      return ok;
    } catch (e, st) {
      debugPrint('❌ [BatteryApi] Exception (offline / URL / SSL?): $e');
      debugPrint('❌ [BatteryApi] StackTrace: $st');
      return false;
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────
// 4) BACKGROUND SYNC — pending records ko retry karta hai
// ─────────────────────────────────────────────────────────────────────────
class BatterySyncService {
  static Future<void>? _running;

  /// Run 2 (F8): one sync at a time — right after consent ~7 calls arrived within 100 ms and each
  /// posted the same rows (8 POSTs of one battery mode). A call during a run joins that run.
  static Future<void> syncPendingBatteryEvents() {
    return _running ??= _sync().whenComplete(() => _running = null);
  }

  static Future<void> _sync() async {
    debugPrint('🔁 [BatterySync] syncPendingBatteryEvents() CALLED');
    final dbHelper = DBHelper();
    final List<Map<String, dynamic>> pending;
    try {
      pending = await dbHelper.getPendingBatteryEvents();
    } catch (e) {
      // 28 Oct (prod ERR-843N9Z): locked / closed by the other engine — the next run retries
      if (DBHelper.isLocked(e) || DBHelper.forgetIfClosed(e)) {
        WfUsage.note('db_sync_battery', outcome: 'fail');   // Phase D (28 Oct)
        debugPrint('⚠️ [BatterySync] database busy — retried next run: $e');
        return;
      }
      rethrow;
    }

    debugPrint('🔁 [BatterySync] Pending rows fetched from SQLite: ${pending.length}');

    if (pending.isEmpty) {
      debugPrint('ℹ️ [BatterySync] Koi pending record nahi — agar ye hamesha 0 dikhe '
          'to iska matlab insertBatteryEvent() kabhi call hi nahi ho raha '
          '(watcher start nahi hua, ya mode hamesha UNKNOWN/same aa raha hai).');
      return;
    }

    debugPrint('🔁 [BatterySync] ${pending.length} pending record(s) — sync shuru');
    WfUsage.note('db_sync_battery');   // Phase D (28 Oct): the pending rows were read

    for (final row in pending) {
      debugPrint('🔁 [BatterySync] Syncing row id=${row['id']} → $row');
      final success = await BatteryEventsApiService.postBatteryEvent(
        empId: row['emp_id'] ?? '',
        empName: row['emp_name'] ?? '',
        companyCode: row['company_code'] ?? '',
        batteryMode: row['battery_mode'] ?? '',
        eventTime: row['event_time'] ?? '',
        atUtc: row['at_utc'] as String?,
      );

      if (success) {
        await dbHelper.markBatteryEventSynced(row['id'] as int);
        debugPrint('✅ [BatterySync] id=${row['id']} synced + marked in SQLite');
      } else {
        debugPrint('❌ [BatterySync] id=${row['id']} fail — agli baar retry');
      }
    }

    debugPrint('🔁 [BatterySync] syncPendingBatteryEvents() DONE');
  }
}

// ─────────────────────────────────────────────────────────────────────────
// 5) WATCHER — mode-change detect karta hai + local save + turant sync try
// ─────────────────────────────────────────────────────────────────────────
class BatteryLifecycleWatcher with WidgetsBindingObserver {
  /// v10.5 (audit MEDIUM): one watcher per signed-in employee — started at app start AND after
  /// every sign-in (before: only at app start), stopped by the sign-out wipe.
  static BatteryLifecycleWatcher? current;
  static void startFor({required String empId, required String empName, required String companyCode}) {
    current?.stop();
    if (empId.isEmpty || companyCode.isEmpty) return;
    current = BatteryLifecycleWatcher(empId: empId, empName: empName, companyCode: companyCode)..start();
  }
  static void stopCurrent() {
    current?.stop();
    current = null;
  }

  final String empId;
  final String empName;
  final String companyCode;

  String? _lastKnownMode;
  Timer? _periodicTimer;
  StreamSubscription? _connectivitySub;

  BatteryLifecycleWatcher({
    required this.empId,
    required this.empName,
    required this.companyCode,
  });

  void start() {
    debugPrint('🟢 [BatteryWatcher] start() empId=$empId empName=$empName companyCode=$companyCode');
    WidgetsBinding.instance.addObserver(this);

    _connectivitySub = Connectivity().onConnectivityChanged.listen((result) {
      debugPrint('🌐 [BatteryWatcher] Connectivity changed → $result');
      if (result.any((r) => r != ConnectivityResult.none)) {   // v10.5: a list
        debugPrint('🌐 [BatteryWatcher] Internet wapas aaya — sync trigger');
        BatterySyncService.syncPendingBatteryEvents();
      }
    });

    _periodicTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      debugPrint('⏰ [BatteryWatcher] Periodic 60s tick');
      _checkAndReport();
    });

    _checkAndReport();
  }

  void stop() {
    debugPrint('🔴 [BatteryWatcher] stop()');
    WidgetsBinding.instance.removeObserver(this);
    _periodicTimer?.cancel();
    _connectivitySub?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    debugPrint('🔄 [BatteryWatcher] Lifecycle: $state');
    if (state == AppLifecycleState.resumed) {
      _checkAndReport();
      BatterySyncService.syncPendingBatteryEvents();
    }
  }

  Future<void> _checkAndReport() async {
    debugPrint('🔍 [BatteryWatcher] _checkAndReport() CALLED | empId="$empId"');

    if (empId.isEmpty) {
      debugPrint('⚠️ [BatteryWatcher] empId khali hai — skip.');
      return;
    }
    if (!await WfConsent.recordingAllowed()) return;   // v10.10 (D-86): nothing recorded before consent
    // owner (19 Oct, MASVS privacy): the battery mode is recorded only while clocked in. The last
    // mode is not updated off shift, so the mode at the next clock-in is recorded then.
    try {
      if (!((await SharedPreferences.getInstance()).getBool('isClockedIn') ?? false)) return;
    } catch (_) {
      return;
    }

    final mode = await BatteryService.getBatteryMode();
    debugPrint('🔋 [BatteryWatcher] mode=$mode | lastKnownMode=$_lastKnownMode');

    if (mode == 'UNKNOWN') {
      debugPrint('🚨 [BatteryWatcher] mode=UNKNOWN — native channel se response nahi mila.');
      return;
    }

    if (mode != _lastKnownMode) {
      debugPrint('🔁 [BatteryWatcher] Mode CHANGED ($_lastKnownMode → $mode)');

      final dbHelper = DBHelper();
      await dbHelper.insertBatteryEvent(
        empId: empId,
        empName: empName,
        companyCode: companyCode,
        batteryMode: mode,
      );
      debugPrint('💾 [BatteryWatcher] insertBatteryEvent() DONE for mode=$mode');

      _lastKnownMode = mode;

      await BatterySyncService.syncPendingBatteryEvents();
    } else {
      debugPrint('ℹ️ [BatteryWatcher] Mode same hai ($mode) — skip');
    }
  }
}