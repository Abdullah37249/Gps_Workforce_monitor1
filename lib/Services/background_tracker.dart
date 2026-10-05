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
  // v10.5 (audit 11): no automatic clock-out deadline without a session
  try { await WfShiftClock.disarm(); } catch (_) {}
  // v10.3 (D-101): the live feed stops with the shift
  try { await WfLive.instance.stop(); } catch (_) {}
  // v10.6 (audit 4): the "Shift Active" foreground service stops with EVERY clock-out (it stayed
  // after automatic clock-outs, which never called the screen's stop)
  try {
    if (await FlutterForegroundTask.isRunningService) await FlutterForegroundTask.stopService();
  } catch (_) {}
}

class BackgroundTracker {
  static final BackgroundTracker _instance = BackgroundTracker._internal();
  factory BackgroundTracker() => _instance;
  BackgroundTracker._internal();

  // Channel name kept as it is registered in MainActivity.kt.
  static const _serviceChannel = MethodChannel('com.example.untitled2/mqtt_service');

  Future<void> initialize() async {}

  Future<void> dispose() async {}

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
      await _serviceChannel.invokeMethod('requestBatteryOptimization');
    } catch (e) {
      debugPrint('⚠️ [BackgroundTracker] battery exemption request failed: $e');
    }
    try {
      await _serviceChannel.invokeMethod('startService', {'deviceId': deviceId, 'companyCode': companyCode, 'empName': empName});
      return true;
    } catch (e) {
      debugPrint('⚠️ [BackgroundTracker] could not start the background service: $e');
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
