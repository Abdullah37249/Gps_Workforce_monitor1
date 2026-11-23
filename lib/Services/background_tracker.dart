import '../ui/keep_running_guide.dart' show maybeShowKeepRunningAtClockIn;
import 'wf_diagnostics.dart';
import 'wf_api.dart';
import 'package:get/get.dart';
import 'dart:async';
import 'dart:io';
// v7 (owner 2026-09-30): replaces Screens/mqtt_work.dart.
//
// The old MqttTracker published every position to the old MQTT broker
// positions go ONLY to our server (location_tracker_bulk_viewmodel → WfApi).
// What stays from the old clock-in/out: the flags other code reads, the
// battery-optimisation exemption, and the native foreground service
// (LocationMonitorService: geofence / fake-GPS / dead-zone events, which it
// queues for our server through WfNative).

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_live.dart';
import 'wf_breaks.dart';
import 'wf_shift_clock.dart';
import 'wf_travel.dart';

/// v9.5: every clock-out path ends tracking the same way (points only during a session or break).
/// Before, only the manual clock-out stopped the native service and cleared `flutter.isClockedIn`;
/// automatic clock-outs (break screen, shift end, admin sign-out) cleared only `isClockedIn`, so the
/// location loop and the native service kept recording after clock-out.
Future<void> markClockedOut(SharedPreferences prefs) async {
  for (final k in const ['isClockedIn', 'flutter.isClockedIn', 'clockedIn', 'flutter.clockedIn', 'prefIsClockedIn']) {
    if (prefs.containsKey(k)) await prefs.setBool(k, false);
  }
  await prefs.setBool('isClockedIn', false);
  try { await BackgroundTracker().clockOut(); } catch (_) {}
  // v10.2 (D-100): clock-out ends a running travel (the server does the same by itself)
  try { await WfTravel.endLocally(); } catch (_) {}
  // v10.5 (§7.3): a running break ends with the shift
  try { await WfBreaks.endForClockOut(); } catch (_) {}
  // v10.10 (audit H5/P1/P16): the break screens keep their own flags. Left set, the native
  // service (reads break_is_on_break) kept GPS running after clock-out, the Break screen showed
  // "on break" with an End button that sent nothing, and the break-over reminder still fired.
  await clearBreakUiState(prefs);
  // v10.5 (audit 11): no automatic clock-out deadline without a session
  try { await WfShiftClock.disarm(); } catch (_) {}
  // v10.3 (D-101): the live feed stops with the shift
  try { await WfLive.instance.stop(); } catch (_) {}
  // v10.6 (audit 4): the "Shift Active" foreground service stops with EVERY clock-out (it stayed
  // after automatic clock-outs, which never called the screen's stop)
  // Field test (F80): NOT while a clock-out is still unsent. With no foreground service left,
  // Android froze the app 11 s after the 14:45 shift end and the clock-out reached the server
  // only when someone tapped the alarm (2 min later). The service's own repeat sends it and
  // then stops itself (home_screen MyTaskHandler).
  try {
    final unsent = (prefs.getBool('hasFastClockOutData') ?? false) || (prefs.getBool('has_critical_event_pending') ?? false);
    if (!unsent && await FlutterForegroundTask.isRunningService) await FlutterForegroundTask.stopService();
  } catch (_) {}
}

/// v10.12 (Pixel shift-end): the "Shift Active" service is no longer needed — every clock flag
/// that exists is off (the LocationBulkTracker rule: clocked in only if ALL say so) and no break
/// runs. After a native automatic clock-out nothing in Dart stopped it while the app was closed.
bool shiftServiceShouldStop(SharedPreferences prefs) {
  final flags = [
    for (final k in const ['flutter.isClockedIn', 'flutter.clockedIn', 'isClockedIn', 'clockedIn', 'prefIsClockedIn'])
      if (prefs.get(k) is bool) prefs.getBool(k)!,
  ];
  final clockedIn = flags.isNotEmpty && flags.every((v) => v);
  final onBreak = prefs.get('break_is_on_break') == true || prefs.get('isOnBreak') == true;
  return !clockedIn && !onBreak;
}

/// Every break flag the screens and the native service read, cleared together.
Future<void> clearBreakUiState(SharedPreferences prefs) async {
  for (final k in const ['break_is_on_break', 'break_active_record', 'isOnBreak', 'sb_session_active',
      'sb_session_break_type', 'sb_session_start_ts', 'sb_session_max_seconds', 'sb_session_start_lat', 'sb_session_start_lng']) {
    try { await prefs.remove(k); } catch (_) {}
  }
  try { await FlutterLocalNotificationsPlugin().cancel(2001); } catch (_) {}   // BreakViewModel break-end reminder
}

class BackgroundTracker {
  static final BackgroundTracker _instance = BackgroundTracker._internal();
  factory BackgroundTracker() => _instance;
  BackgroundTracker._internal();

  // Channel name kept as it is registered in MainActivity.kt.
  static const _serviceChannel = MethodChannel('com.metaxperts.gps_workforce/service');

  /// iOS only: the location access the native tracker reported at the last clock-in.
  static String? iosLocationAccess;

  Future<void> initialize() async {}

  Future<void> dispose() async {}

  /// E2E 21 Nov: when the system battery question was last asked at clock-in.
  static const String kBatteryAskedAt = 'wf_battery_asked_at';

  /// Pure (E2E 21 Nov): ask the battery question at this clock-in? At most once a week.
  @visibleForTesting
  static bool shouldAskBattery(DateTime? last, DateTime now) =>
      last == null || now.difference(last) >= const Duration(days: 7);

  /// Clock-in: flags, battery exemption, native service with the employee's identity.
  Future<bool> clockIn({
    required String deviceId,
    required String companyCode,
    required String empName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_name', deviceId);
    await prefs.setString('company_code', companyCode);
    await prefs.setString('emp_name', empName);
    await prefs.setBool('flutter.isClockedIn', true);
    await prefs.setInt('flutter.clockInTimeMs', DateTime.now().millisecondsSinceEpoch);
    try {
      // E2E 21 Nov: the system "Stop optimising battery?" question came at EVERY clock-in after the
      // employee said Deny — now at most once a week (the battery guide follows the same rule)
      final last = DateTime.tryParse(prefs.getString(kBatteryAskedAt) ?? '');
      if (shouldAskBattery(last, DateTime.now())) {
        await prefs.setString(kBatteryAskedAt, DateTime.now().toIso8601String());
        await _serviceChannel.invokeMethod('requestBatteryOptimization');
      }
    } catch (e) {
      debugPrint('⚠️ [BackgroundTracker] battery exemption request failed: $e');
    }
    try {
      final r = await _serviceChannel.invokeMethod('startService', {'deviceId': deviceId, 'companyCode': companyCode, 'empName': empName,
        // iOS (WfShiftTracker): metres between background fixes — the tracker's own min distance
        if (defaultTargetPlatform == TargetPlatform.iOS) 'distanceFilter': prefs.getDouble('wf_tracking_min_distance_m') ?? 10.0});
      // iOS: "always" | "asking" | "whenInUse" | "denied" (Android returns nothing)
      if (defaultTargetPlatform == TargetPlatform.iOS) iosLocationAccess = r is String ? r : null;
      // Build 94: the keep-running guide once per phone at clock-in when the phone still holds the
      // app back — after the clock-in toast, never in its way
      unawaited(Future.delayed(const Duration(seconds: 4), () async {
        final allowed = WfApi.backgroundAllowedOf(await WfDiagnostics.batteryOptimised(), await WfDiagnostics.backgroundRestricted());
        await maybeShowKeepRunningAtClockIn(Get.context, allowed);
      }));
      return true;
    } catch (e) {
      debugPrint('⚠️ [BackgroundTracker] could not start the background service: $e');
      return false;
    }
  }

  /// Build 94: restart the native tracker for a session that is already clocked in (app reopened
  /// after the phone killed it). Never asks anything; does nothing off Android or when clocked out.
  Future<bool> ensureRunning() async {
    if (!Platform.isAndroid) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('flutter.isClockedIn') != true && prefs.getBool('isClockedIn') != true) return false;
      await _serviceChannel.invokeMethod('startService', {
        'deviceId': prefs.getString('user_name') ?? '',
        'companyCode': prefs.getString('company_code') ?? '',
        'empName': prefs.getString('emp_name') ?? '',
      });
      return true;
    } catch (e) {
      debugPrint('⚠️ [BackgroundTracker] restart failed: $e');
      return false;
    }
  }

  /// Clock-out (or sign-out): flags off, native service stopped.
  Future<void> clockOut() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('flutter.isClockedIn', false);
    await prefs.remove('flutter.clockInTimeMs');
    try {
      await _serviceChannel.invokeMethod('stopService');
    } catch (e) {
      debugPrint('⚠️ [BackgroundTracker] stopService failed: $e');
    }
  }
}
