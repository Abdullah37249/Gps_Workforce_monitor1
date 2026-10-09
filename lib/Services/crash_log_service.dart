import 'package:get/get.dart';
import 'wf_api.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CrashLogService {
  static final Map<String, DateTime> _lastSent = {};

  // ── Post crash/error to Oracle server ────────────────────────────────────
  static Future<void> postCrashToServer({
    required String error,
    required String stack,
    required String errorType,  // 'flutter_error' | 'async_error' | 'non_fatal'
    String screenName = '',
  }) async {
    try {
      final prefs       = await SharedPreferences.getInstance();
      final packageInfo = await PackageInfo.fromPlatform();
      final deviceInfo  = DeviceInfoPlugin();
      final androidInfo = await deviceInfo.androidInfo;

      final String empId       = prefs.getInt('emp_id')?.toString()  ?? prefs.getString('emp_id')  ?? '';
      final String empName     = prefs.getString('emp_name')          ?? prefs.getString('userName') ?? '';
      final String companyCode = prefs.getString('company_code')      ?? '';
      final String appVersion  = packageInfo.version;
      final String deviceModel = '${androidInfo.manufacturer} ${androidInfo.model}';
      final String osVersion   = 'Android ${androidInfo.version.release}';
      final String crashTime   = DateTime.now().toIso8601String();
      // v10.10: the same error repeating (a layout error fires every frame) is sent once a minute
      final sig = '$errorType|${error.length > 200 ? error.substring(0, 200) : error}';
      final now = DateTime.now();
      final last = _lastSent[sig];
      if (last != null && now.difference(last) < const Duration(minutes: 1)) return;
      _lastSent[sig] = now;
      if (_lastSent.length > 50) _lastSent.remove(_lastSent.keys.first);

      // Stack trace ko 4000 char tak limit karo (Oracle VARCHAR2 limit)
      final String shortStack  = stack.length > 3900
          ? stack.substring(0, 3900)
          : stack;

      final body = {
        'emp_id'       : empId,
        'emp_name'     : empName,
        'company_code' : companyCode,
        'app_version'  : appVersion,
        'app_build'    : packageInfo.buildNumber,
        'device_model' : deviceModel,
        'os_version'   : osVersion,
        'error_type'   : errorType,
        'error_message': error.length > 3900 ? error.substring(0, 3900) : error,
        'stack_trace'  : shortStack,
        // v10.10: the screen the employee was on (Work-Force could not tell where an overflow was)
        'screen_name'  : screenName.isNotEmpty ? screenName : _currentScreen(),
        'crash_time'   : crashTime,
      };

      debugPrint('📡 [CrashLog] Posting crash report: $errorType');
      debugPrint('   emp_id=$empId | device=$deviceModel | os=$osVersion');
      debugPrint('   error=${error.substring(0, error.length.clamp(0, 100))}...');

      // v10.10: queued with its exact time — a crash while offline is sent later, not lost
      body['at_utc'] = now.toUtc().toIso8601String();
      await WfApi.eventPostQueued('CRASH', body);
    } catch (e) {
      // Silent fail — crash reporting should never cause another crash
      debugPrint('⚠️ [CrashLog] Crash report not sent (silent): $e');
    }
  }

  /// The route on top (GetX), plus the widget that reported the error when Flutter names one.
  static String _currentScreen() {
    try {
      final r = Get.currentRoute;
      return r.isEmpty ? '' : r;
    } catch (_) {
      return '';
    }
  }
}
