// Services/update_check_service.dart

import 'wf_auth_state.dart';
import 'wf_api.dart';
import 'dart:convert';
import 'dart:io';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'wf_server.dart';

class UpdateCheckService {

  static const String _packageName = 'com.metaxperts.GPS_Workforce_Monitor';

  // ✅ Home screen yeh use karta hai
  /// v7: the store address from /config (app.storeUrl); the market:// link opens the
  /// Play Store app without the app contacting any other server.
  static String playStoreUrlOr([String? fromConfig]) => fromConfig ?? 'market://details?id=$_packageName';
  static String get playStoreUrl => playStoreUrlOr();

  // ✅ Home screen yeh call karta hai
  /// v10.5: a newer build exists (reminder only, can be closed — never blocks clock-out).
  static Future<bool> isUpdateAvailable() async {
    if (!Platform.isAndroid) return false;
    try {
      final info = await PackageInfo.fromPlatform();
      return await WfAppVersion.updateAvailable(int.tryParse(info.buildNumber) ?? 0);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isUpdateRequired() async {
    if (!Platform.isAndroid) return false;
    if (await WfAuthState.updateRequiredByServer()) return true;   // v10.5: the server said 426

    try {
      // v7: /config app.latestBuild vs this build (no Play Store look-up)
      final info = await PackageInfo.fromPlatform();
      return await WfAppVersion.updateRequired(int.tryParse(info.buildNumber) ?? 0);
    } catch (e) {
      debugPrint("Version check failed: $e");
      return false;
    }
  }

  // ✅ "Update Now" button press hone par Oracle APEX ko log karta hai
  static Future<void> postUpdateAction({
    required String empId,
    required String empName,
    required String companyCode,
  }) async {
    try {
      final body = jsonEncode({
        'emp_id'        : empId,
        'emp_name'      : empName,
        'company_code'  : companyCode,
        'action_date'   : DateTime.now().toIso8601String(),
        'update_action' : 'YES',
      });

      final response = await WfApi.eventPost('APP_UPDATE', Uri.parse('${WfServer.mobile}/events'),
        headers: {'Content-Type': 'application/json'},
        body: body,
      ).timeout(const Duration(seconds: 10));

      debugPrint('📦 [UPDATE] postUpdateAction status: ${response.statusCode}');
    } catch (e) {
      debugPrint('❌ [UPDATE] postUpdateAction failed: $e');
    }
  }
}