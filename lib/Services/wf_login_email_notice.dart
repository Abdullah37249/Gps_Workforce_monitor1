// ═════════════════════════════════════════════════════════════════════════════
// D-147 (email sign-in): after a sign-in with an OLD ID (company code + employee code, legacy
// window) Home tells the employee once which email to use from now on — after the
// PASSWORD_CHANGE_REQUIRED screen when that runs. With emailMissing the company has not added
// the email yet; Home then checks /config each start and shows the email once the admin adds it.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/app_ui.dart';
import 'wf_api.dart';
import 'wf_auth.dart';

class WfLoginEmailNotice {
  WfLoginEmailNotice._();

  static const kPending = 'wf_login_email_notice';   // {email, missing}
  static const kAwaiting = 'wf_login_email_awaiting'; // '1' = signed in before the admin added the email

  /// Pure: the notice text ('' = nothing to say).
  static String text({String? email, bool missing = false}) {
    if (email != null && email.trim().isNotEmpty) return 'From now on, sign in with ${email.trim()}';
    if (missing) return 'Your company has not added your email yet. Please contact your admin.';
    return '';
  }

  /// After an old-ID sign-in: kept until Home shows it once.
  static Future<void> note(SharedPreferences prefs, WfSignInReply reply) async {
    if (reply.emailMissing && (reply.loginEmail ?? '').trim().isEmpty) {
      await prefs.setString(kAwaiting, '1');
    } else {
      await prefs.remove(kAwaiting);
    }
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
      String t = '';
      if (raw != null) {
        await prefs.remove(kPending);
        final m = jsonDecode(raw) as Map;
        t = text(email: m['email'] as String?, missing: m['missing'] == true);
      } else if (prefs.getString(kAwaiting) == '1') {
        // the admin may have added the email since: tell the employee once it appears
        final email = WfSignInReply.loginEmailOfConfig(await WfConfig.load());
        if (email == null || email.isEmpty) return;
        await prefs.remove(kAwaiting);
        t = text(email: email);
      }
      if (t.isEmpty) return;
      await Get.dialog<void>(AlertDialog(
        title: const Text('Sign in with your email'),
        content: Text(t),
        actions: [AppButton(label: 'OK', height: 48, onPressed: () => Get.back())],
      ));
    } catch (_) {}
  }

  static const kWindowShownDay = 'wf_legacy_window_shown_day';

  /// Pure (23 Oct, v1.14.0 legacyWindowEndsAt): the daily reminder while the old-ID window is open
  /// ('' = nothing: no end date, already ended, or no email — those keep the old sign-in).
  static String windowText({DateTime? endsAt, String? email, required DateTime now}) {
    if (endsAt == null || !endsAt.isAfter(now) || email == null || email.trim().isEmpty) return '';
    final d = endsAt.toLocal();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final when = '${d.day} ${months[d.month - 1]}, $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
    return 'Your old ID works until $when. After that, sign in with ${email.trim()} and your new password.';
  }

  /// Home: once a day while the old-ID window is open.
  static Future<void> showWindowReminder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final today = DateTime.now().toIso8601String().substring(0, 10);
      if (prefs.getString(kWindowShownDay) == today) return;
      final cfg = await WfConfig.load();
      final ends = DateTime.tryParse('${cfg?['legacyWindowEndsAt'] ?? ''}');
      final t = windowText(endsAt: ends, email: WfSignInReply.loginEmailOfConfig(cfg), now: DateTime.now());
      if (t.isEmpty) return;
      await prefs.setString(kWindowShownDay, today);
      await Get.dialog<void>(AlertDialog(
        title: const Text('Old ID sign-in ends soon'),
        content: Text(t),
        actions: [AppButton(label: 'OK', height: 48, onPressed: () => Get.back())],
      ));
    } catch (_) {}
  }

  /// Pure (v1.14.0, §4.2b): the old-ID window has ended for an employee WITH an e-mail — a new
  /// clock-in is refused, the e-mail sign-in is needed. No e-mail → the old ID keeps working.
  static bool windowEnded({DateTime? endsAt, String? email, required DateTime now}) =>
      endsAt != null && !endsAt.isAfter(now) && email != null && email.trim().isNotEmpty;

  /// Clock-in button: checked before anything starts (the server would answer 409 anyway).
  static Future<bool> oldIdEnded() async {
    try {
      final cfg = await WfConfig.load();
      return windowEnded(endsAt: DateTime.tryParse('${cfg?['legacyWindowEndsAt'] ?? ''}'),
          email: WfSignInReply.loginEmailOfConfig(cfg), now: DateTime.now());
    } catch (_) {
      return false;
    }
  }
}
