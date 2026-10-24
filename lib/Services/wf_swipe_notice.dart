// ═══════════════════════════════════════════════════════════════════════════
// wf_swipe_notice.dart — iOS (24 Oct, owner): after the app was swiped away during a shift, iOS
// only wakes it now and then, so the route has gaps. On the next open the employee is asked not
// to swipe it away. The flag is set natively (AppDelegate.applicationWillTerminate).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/app_ui.dart';

class WfSwipeNotice {
  WfSwipeNotice._();

  static const String kFlag = 'wf_ios_swiped_notice';
  static const String title = 'Please keep the app open during your shift';
  static const String text =
      'The app was swiped away while you were clocked in, so your route has gaps. '
      'iPhone stops location when the app is swiped away. Leave it in the background '
      '(just go to the home screen) until you clock out.';

  /// Pure: show only on iPhone, while clocked in, after a swipe-away.
  static bool shouldShow({required bool isIos, required bool flag, required bool clockedIn}) =>
      isIos && flag && clockedIn;

  static Future<void> showIfAny() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final flag = prefs.getBool(kFlag) ?? false;
      if (!flag) return;
      await prefs.remove(kFlag);
      if (!shouldShow(isIos: Platform.isIOS, flag: flag, clockedIn: prefs.getBool('isClockedIn') == true)) return;
      await Get.dialog<void>(AlertDialog(
        title: const Text(title),
        content: const Text(text),
        actions: [AppButton(label: 'OK', height: 48, onPressed: () => Get.back())],
      ));
    } catch (_) {}
  }
}
