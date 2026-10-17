// Services/update_check_service.dart

import 'wf_auth_state.dart';
import 'wf_api.dart';
import 'dart:io';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';

class UpdateCheckService {

  static const String _packageName = 'com.metaxperts.GPS_Workforce_Monitor';

  // ✅ Home screen yeh use karta hai
  /// v7: the store address from /config (app.storeUrl); the market:// link opens the
  /// Play Store app without the app contacting any other server.
  static String playStoreUrlOr([String? fromConfig]) => fromConfig ?? 'market://details?id=$_packageName';

  // ✅ Home screen yeh call karta hai
  /// v10.5: a newer build exists (reminder only, can be closed — never blocks clock-out).
  static Future<bool> isUpdateAvailable() async {
    if (!Platform.isAndroid) return false;
    // Phase 0 (17 Oct audit B3): the heartbeat's UPDATE_APP (build < the server's latest) set a
    // flag that nothing read — it now shows the same closable reminder
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('wf_update_prompt') ?? false) {
        final told = prefs.getString('wf_update_prompt_build');
        if (told == null || told == (await PackageInfo.fromPlatform()).buildNumber) return true;
        await prefs.remove('wf_update_prompt');   // updated since: the reminder is done
      }
    } catch (_) {}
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
      // v10.10 (audit week 1): kept on the phone when offline (was lost), with its exact instant
      await WfApi.eventPostQueued('APP_UPDATE', {
        'emp_id'        : empId,
        'emp_name'      : empName,
        'company_code'  : companyCode,
        'action_date'   : DateTime.now().toIso8601String(),
        'update_action' : 'YES',
        'at_utc'        : WfApi.atUtcNow(),
      });
      debugPrint('📦 [UPDATE] postUpdateAction sent or kept');
    } catch (e) {
      debugPrint('❌ [UPDATE] postUpdateAction failed: $e');
    }
  }
}