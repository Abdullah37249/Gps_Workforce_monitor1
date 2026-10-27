import 'dart:io';
import 'dart:async';
import 'package:get/get.dart';
import '../Database/db_helper.dart';
import 'wf_api.dart';
import 'wf_error_reporter.dart';
import 'wf_errors.dart';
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
    String details = '',   // v10.10: FlutterErrorDetails.toString() — names the error-causing widget
    String kind = '',      // the exception's type (e.g. FlutterError, RangeError) — for the log line
  }) async {
    // 27 Oct (prod ERR-WUAZL7): this isolate's handle was closed elsewhere — the next use reopens
    DBHelper.forgetIfClosed(error);
    // 27 Oct (prod ERR-DQ5SQ2): a lost connection that escaped a fire-and-forget call is not a crash
    // (expected conditions are never reported — WfErrorReporter)
    if (errorType != 'flutter_error' && isNetworkNoise(error)) return;
    try {
      final prefs       = await SharedPreferences.getInstance();
      final packageInfo = await PackageInfo.fromPlatform();
      final deviceInfo  = DeviceInfoPlugin();

      final String empId       = prefs.getString('wf_employee_code') ?? prefs.getInt('emp_id')?.toString() ?? prefs.getString('emp_id') ?? '';
      // owner (19 Oct, errors): no names / tokens / CNIC / phones / positions / paths in reports
      final String name        = prefs.getString('emp_name')          ?? prefs.getString('userName') ?? '';
      error   = WfErrors.sanitize(error, name: name);
      stack   = WfErrors.sanitizeStack(stack, name: name);
      details = WfErrors.sanitize(details, name: name);
      if (screenName.isNotEmpty) screenName = WfErrors.sanitize(screenName, name: name);
      final String companyCode = prefs.getString('companyCode') ?? prefs.getString('company_code') ?? '';
      final String appVersion  = packageInfo.version;
      // Audit 23 Oct (SA-06): iosInfo on iOS (androidInfo throws there); Android unchanged
      String deviceModel;
      String osVersion;
      if (Platform.isIOS) {
        final ios = await deviceInfo.iosInfo;
        deviceModel = 'Apple ${ios.utsname.machine}';
        osVersion   = '${ios.systemName} ${ios.systemVersion}';
      } else {
        final androidInfo = await deviceInfo.androidInfo;
        deviceModel = '${androidInfo.manufacturer} ${androidInfo.model}';
        osVersion   = 'Android ${androidInfo.version.release}';
      }
      final String crashTime   = DateTime.now().toIso8601String();
      // v10.10: the same error repeating (a layout error fires every frame) is sent once a minute
      final sig = '$errorType|${error.length > 200 ? error.substring(0, 200) : error}';
      final now = DateTime.now();
      final last = _lastSent[sig];
      if (last != null && now.difference(last) < const Duration(minutes: 1)) return;
      _lastSent[sig] = now;
      if (_lastSent.length > 50) _lastSent.remove(_lastSent.keys.first);

      // v10.10 (Work-Force): framework frames collapsed, every app frame kept; whole event ≤ ~12 KB
      final String shortStack = clip(collapseStack(stack), maxStack);

      final body = {
        'emp_id'       : empId,
        'emp_name'     : '',   // owner (19 Oct, errors): never the employee's name
        'company_code' : companyCode,
        'app_version'  : appVersion,
        'app_build'    : packageInfo.buildNumber,
        'device_model' : deviceModel,
        'os_version'   : osVersion,
        'error_type'   : errorType,
        'error_message': clip(error, maxMessage),
        'stack_trace'  : shortStack,
        if (details.isNotEmpty) 'details': clip(details, maxDetails),
        // v10.10: the screen the employee was on (Work-Force could not tell where an overflow was)
        'screen_name'  : screenName.isNotEmpty ? screenName : _currentScreen(),
        'crash_time'   : crashTime,
        // 17 Oct (Work-Force): the server stores `message`, `stack` and `screen` — the fields above
        // were dropped, so 80 overflow reports said only "A RenderFlex overflowed by 3.0 pixels"
        // with no widget, no stack and no screen. The full text names the error-causing widget.
        'message'      : clip(details.isNotEmpty ? '$error\n$details' : error, maxMessage + maxDetails),
        'stack'        : shortStack,
        'screen'       : screenName.isNotEmpty ? screenName : _currentScreen(),
      };

      // the type and the (already sanitized) first line, so a phone log says what failed — no PII
      final firstLine = error.split('\n').first;
      debugPrint('📡 [CrashLog] Posting crash report: $errorType'
          '${kind.isNotEmpty ? ' [$kind]' : ''} ${firstLine.length > 120 ? firstLine.substring(0, 120) : firstLine}');

      // owner (19 Oct, errors): also to POST /errors (send to both for now)
      unawaited(WfErrorReporter.report(error, type: errorType,
          stack: stack.isEmpty ? null : StackTrace.fromString(stack),
          category: errorType == 'non_fatal' ? 'background' : 'crash',
          severity: errorType == 'non_fatal' || error.contains('overflowed') ? 'warning' : errorType == 'flutter_error' ? 'error' : 'fatal',
          screen: body['screen']));

      // v10.10: queued with its exact time — a crash while offline is sent later, not lost
      body['at_utc'] = now.toUtc().toIso8601String();
      await WfApi.eventPostQueued('CRASH', body);
    } catch (e) {
      // Silent fail — crash reporting should never cause another crash
      debugPrint('⚠️ [CrashLog] Crash report not sent (silent): $e');
    }
  }

  // Sizes keep one CRASH event's data under ~12 KB (the server's body limit is ~100 KB per POST).
  static const int maxMessage = 1000;
  static const int maxDetails = 6500;
  static const int maxStack = 3500;
  static const int keepFirstFrames = 20;   // 27 Oct: a gesture crash's location sits in the first ~14
  static const String appPackage = 'package:GPS_Workforce_Monitor/';

  /// Pure: keeps the first [keepFirstFrames] frames and every frame of our own code; runs of other
  /// (framework) frames after that become one "(N framework frames hidden)" line.
  /// Pure: a network failure (timeout, dropped / refused connection, failed handshake).
  static bool isNetworkNoise(String error) =>
      RegExp(r'^(SocketException|TimeoutException|ClientException|HandshakeException|HttpException|TlsException)\b')
          .hasMatch(error.trim());

  static String collapseStack(String stack) {
    final lines = stack.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final out = <String>[];
    var hidden = 0;
    void flush() {
      if (hidden > 0) out.add('($hidden framework frame${hidden == 1 ? '' : 's'} hidden)');
      hidden = 0;
    }
    for (var i = 0; i < lines.length; i++) {
      if (i < keepFirstFrames || lines[i].contains(appPackage)) {
        flush();
        out.add(lines[i]);
      } else {
        hidden++;
      }
    }
    flush();
    return out.join('\n');
  }

  /// Pure: [s] cut to [max] characters, keeping the start and the end (the "relevant
  /// error-causing widget" line sits near the end of FlutterErrorDetails text).
  static String clip(String s, int max) {
    if (s.length <= max) return s;
    const mark = '\n…[cut]…\n';
    final head = (max * 0.6).floor();
    final tail = max - head - mark.length;
    return s.substring(0, head) + mark + s.substring(s.length - tail);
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
