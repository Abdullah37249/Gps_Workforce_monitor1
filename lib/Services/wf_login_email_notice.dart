// ═════════════════════════════════════════════════════════════════════════════
// D-147 (email sign-in): after a sign-in with an OLD ID (company code + employee code, legacy
// window) Home tells the employee once which email to use from now on — after the
// PASSWORD_CHANGE_REQUIRED screen when that runs. With emailMissing the company has not added
// the email yet.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/app_ui.dart';
import 'wf_auth.dart';

class WfLoginEmailNotice {
  WfLoginEmailNotice._();

  static const kPending = 'wf_login_email_notice';   // {email, missing}

  /// Pure: the notice text ('' = nothing to say).
  static String text({String? email, bool missing = false}) {
    if (email != null && email.trim().isNotEmpty) return 'From now on, sign in with ${email.trim()}';
    if (missing) return 'Your company has not added your email yet. Please contact your admin.';
    return '';
  }

  /// After an old-ID sign-in: kept until Home shows it once.
  static Future<void> note(SharedPreferences prefs, WfSignInReply reply) async {
    if (text(email: reply.loginEmail, missing: reply.emailMissing).isEmpty) {
      await prefs.remove(kPending);
      return;
    }
    await prefs.setString(kPending, jsonEncode({'email': reply.loginEmail, 'missing': reply.emailMissing}));
  }

  /// Home: shows the notice once (removed before it is shown, so it never repeats).
  static Future<void> showIfAny() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kPending);
      if (raw == null) return;
      await prefs.remove(kPending);
      final m = jsonDecode(raw) as Map;
      final t = text(email: m['email'] as String?, missing: m['missing'] == true);
      if (t.isEmpty) return;
      await Get.dialog<void>(AlertDialog(
        title: const Text('Sign in with your email'),
        content: Text(t),
        actions: [AppButton(label: 'OK', height: 48, onPressed: () => Get.back())],
      ));
    } catch (_) {}
  }
}
