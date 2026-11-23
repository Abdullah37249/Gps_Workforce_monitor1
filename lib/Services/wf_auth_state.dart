// ═════════════════════════════════════════════════════════════════════════════
// WfAuthState — ONE place that reacts to the server's account / session answers
// (v10.5, audit item 7, MOBILE_API.md §3 error table). Called by WfApi for every response.
//
//   401 TOKEN_INVALID / TOKEN_REVOKED /    → stop tracking, upload what is waiting, wipe, back to
//       SIGNED_IN_ELSEWHERE / DEVICE_REVOKED  sign-in with the server's message (WfWipe, never a
//                                             clock-out). Never on /auth/sign-in itself.
//   409 CONSENT_REQUIRED                   → the consent notice again (queued data waits)
//   403 EMPLOYEE_INACTIVE / APP_ACCESS_OFF / TENANT_DEACTIVATED → the server's message, tracking stops
//   423 ACCOUNT_FROZEN                     → the server's freeze message (at most every 10 minutes)
//   426 APP_UPDATE_REQUIRED                → the blocking "Update required" screen
// Before 10.5 these only set flags that nothing read until the next timer poll.
// ═════════════════════════════════════════════════════════════════════════════
import 'wf_session_end.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Screens/location_consent_dialog.dart';
import '../Screens/SelfService/change_password_screen.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'wf_auth.dart';
import 'wf_wipe.dart';
import 'wf_api.dart' show WfApi;
import 'wf_background_sync.dart';

import '../ui/app_toast.dart';
class WfAuthState {
  WfAuthState._();

  // Work-Force 17 Oct: PASSWORD_RESET (HR reset the password), TOKEN_EXPIRED (phone unused 30 days)
  static const sessionEnded = {'TOKEN_INVALID', 'TOKEN_REVOKED', 'SIGNED_IN_ELSEWHERE', 'DEVICE_REVOKED', 'PASSWORD_RESET', 'TOKEN_EXPIRED',
    'LEGACY_WINDOW_ENDED',   // v1.14.0 (§4.2b)
    // engine step 2 (§37.5): the renewal token was refused — sign in again
    'RENEWAL_INVALID', 'RENEWAL_EXPIRED', 'RENEWAL_REUSED', 'TRIAL_ENDED'};   // v1.14.0 (§4.2b): the old-ID window ended (sent after clock-out)
  static const String kUpdateRequiredBuild = 'wf_update_required_build';

  /// Set by Home: shows the blocking update dialog.
  static VoidCallback? onUpdateRequired;
  /// server 1.17 (28 Oct): an UPDATE_APP reminder arrived — Home shows the closable prompt.
  static VoidCallback? onUpdateReminder;

  static bool _signingOut = false, _consentOpen = false;
  static DateTime? _consentAskedAt;

  /// Consent is outstanding (a server 409 CONSENT_REQUIRED, or a call the app held back for it):
  /// shows the notice once. Never while one is on screen (LocationConsentDialog.isShowing), never
  /// on the sign-in screens (sign-in shows it itself) and at most every 10 s, so a burst of held
  /// calls doesn't open it again and again (Work-Force finding #2).
  static Future<void> consentNeeded() async {
    if (_consentOpen || LocationConsentDialog.isShowing) return;
    final now = DateTime.now();
    if (_consentAskedAt != null && now.difference(_consentAskedAt!) < const Duration(seconds: 10)) return;
    final ctx = Get.context;
    if (ctx == null || Get.currentRoute.contains('login') || await WfAuth.token() == null) return;
    _consentAskedAt = now;
    _consentOpen = true;
    Timer(const Duration(milliseconds: 300), () async {
      try {
        final c = Get.context;
        if (c != null && c.mounted) await LocationConsentDialog.show(c, onConsentGranted: () {});
      } finally {
        _consentOpen = false;
      }
    });
  }
  static bool _pwOpen = false;

  /// 409 PASSWORD_CHANGE_REQUIRED: the flag Home checks + the required Change password screen
  /// (no back button; "Sign out instead" stays). Never twice at once, never on the sign-in screens.
  static Future<void> passwordChangeNeeded() async {
    try { (await SharedPreferences.getInstance()).setBool('wf_must_change_password', true); } catch (_) {}
    if (_pwOpen || Get.context == null || Get.currentRoute.contains('login') || Get.currentRoute.contains('ChangePassword')) return;
    _pwOpen = true;
    Timer(const Duration(milliseconds: 300), () async {
      try { await Get.to(() => const ChangePasswordScreen(required: true)); } finally { _pwOpen = false; }
    });
  }

  static DateTime? _frozenShown;
  static const blocked = {'EMPLOYEE_INACTIVE', 'APP_ACCESS_OFF', 'TENANT_DEACTIVATED'};

  static String _message(http.Response r, String fallback) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['message'] != null) {
        final m = j['message'];
        return m is List ? m.join('\n') : m.toString();
      }
    } catch (_) {}
    return fallback;
  }

  static Map<String, dynamic> _body(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map) return Map<String, dynamic>.from(j);
    } catch (_) {}
    return <String, dynamic>{};
  }

  static Future<void> onResponse(http.Response r, String path, String code) async {
    if (path.startsWith('/auth/sign-in') || path == '/consent') return;
    // v10.10 (§27, D-117): 401 APP_ACCESS_OFF (HR made a timekeeper record my attendance) works like
    // DEVICE_REVOKED: what is waiting goes through the send-only pass, then the phone is wiped
    // v1.14.0 (§4.2b): 409 LEGACY_WINDOW_ENDED answers a NEW clock-in after the old-ID window — the
    // same sign-out (send-only pass, then e-mail sign-in) as the 401 after a clock-out
    if (r.statusCode == 401 && (sessionEnded.contains(code) || code == 'APP_ACCESS_OFF') ||
        r.statusCode == 409 && code == 'LEGACY_WINDOW_ENDED') {
      if (_signingOut || await WfAuth.token() == null) return;
      // D-132 (19 Oct, §5.6): the body says whether the server clocked the shift out (closedAt) —
      // the phone never sends a clock-out; the sign-in screen says why and when
      final body = _body(r);
      if (code == 'APP_ACCESS_OFF' && '${body['message'] ?? ''}'.isEmpty) body['message'] = WfAuth.timekeeperMessage;
      await WfSessionEnd.note(body, code: code);
      if (WfBackgroundSync.inBackground) {
        // no screen here: recording stops now; the sign-out runs when the app is opened
        final prefs = await SharedPreferences.getInstance();
        await WfApi.markPendingSignOut(prefs, '${r.statusCode} $code on $path');
        // engine step 2 (§37.5): after a refused RENEWAL recording and queuing go on (nothing can be
        // sent until the employee signs in again when the app is opened); never a clock-out
        if (path != '/auth/renew') await WfBackgroundSync.stopRecording('session_ended');
        return;
      }
      _signingOut = true;
      // the first, fullest reply wins (a later plain TOKEN_INVALID must not hide "ended your shift")
      final msg = await WfSessionEnd.keptMessage() ?? WfSessionEnd.messageOf(body, code: code);
      // after the current call returns (the caller may still be writing its own state)
      Timer(const Duration(milliseconds: 300), () async {
        try { await WfWipe.signOutAndWipe(message: msg, reason: '${r.statusCode} $code on $path'); } finally { _signingOut = false; }
      });
      return;
    }
    if (r.statusCode == 409 && code == 'CONSENT_REQUIRED') {
      await consentNeeded();
      return;
    }
    // Work-Force 17 Oct: a password set by HR must be changed first — open the required screen once
    if (r.statusCode == 409 && code == 'PASSWORD_CHANGE_REQUIRED') {
      await passwordChangeNeeded();
      return;
    }
    if (r.statusCode == 403 && blocked.contains(code)) {
      // Phase 1 (17 Oct audit B5/M5, Work-Force A9): 403 EMPLOYEE_INACTIVE / APP_ACCESS_OFF /
      // TENANT_DEACTIVATED is about the ACCOUNT — stop and sign out (what is unsent is kept for the
      // send-only pass, as for DEVICE_REVOKED). Before, a toast every 10 min while the phone kept
      // the sign-in and the company's cached data.
      if (_signingOut || await WfAuth.token() == null) return;
      final body = _body(r);   // D-132: {clockOut, closedAt} — the server ended the shift
      await WfSessionEnd.note(body, code: code);
      final msg = code == 'TENANT_DEACTIVATED'
          ? _message(r, 'Your access was stopped. Please contact your administrator.')
          : (await WfSessionEnd.keptMessage() ?? WfSessionEnd.messageOf(body, code: code));
      if (WfBackgroundSync.inBackground) {
        // no screen here: recording stops now; the sign-out runs when the app is opened
        final prefs = await SharedPreferences.getInstance();
        await WfApi.markPendingSignOut(prefs, '${r.statusCode} $code on $path');
        await WfBackgroundSync.stopRecording('access_stopped');
        return;
      }
      _signingOut = true;
      try { await LocationBulkTracker.instance.stopWithoutSending(); } catch (_) {}
      Timer(const Duration(milliseconds: 300), () async {
        try { await WfWipe.signOutAndWipe(message: msg, reason: '${r.statusCode} $code on $path'); } finally { _signingOut = false; }
      });
      return;
    }
    if (r.statusCode == 423) {
      final now = DateTime.now();
      if (_frozenShown != null && now.difference(_frozenShown!).inMinutes < 10) return;
      _frozenShown = now;
      AppToast.getSnackbar('Account frozen', _message(r, 'Your company account is frozen. Recording is paused.'),
          snackPosition: SnackPosition.TOP, duration: const Duration(seconds: 6));
      return;
    }
    if (r.statusCode == 426) {
      try {
        final info = await PackageInfo.fromPlatform();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(kUpdateRequiredBuild, info.buildNumber);
      } catch (e) {
        debugPrint('⚠️ [AUTH STATE] 426: $e');
      }
      onUpdateRequired?.call();
    }
  }

  /// True when the server answered 426 to THIS build (a newer build clears it by itself).
  static Future<bool> updateRequiredByServer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final b = prefs.getString(kUpdateRequiredBuild);
      if (b == null) return false;
      return b == (await PackageInfo.fromPlatform()).buildNumber;
    } catch (_) {
      return false;
    }
  }
}
