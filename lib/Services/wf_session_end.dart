// ═════════════════════════════════════════════════════════════════════════════
// wf_session_end.dart — owner D-132 (19 Oct, MOBILE_API §5.6): clock out FIRST, then sign out.
//
// When the company ends this phone's session (admin sign-out, device reset / revoke, admin
// password reset, inactive, app access off, moved to timekeeper, signed in on another phone) the
// SERVER writes the clock-out at that moment and tells the phone:
//   • command SIGN_OUT / SIGNED_IN_ELSEWHERE {reason, clockOut, sessionId, closedAt} (push + heartbeat)
//   • the 401 / 403 body of the next call {code, message, clockOut, closedAt}
// The phone sends everything unsent (send-only pass), closes the shift locally at closedAt and
// NEVER sends a clock-out of its own, stops GPS and the shift alarms, wipes, and the sign-in
// screen says why — "Your company signed you out and ended your shift at 3:42 PM".
// Server batch (next release): an inbox NOTIFY (account_deactivated, app_access_off,
// password_reset_by_admin, phone_revoked; refType employee) arrives JUST BEFORE the SIGN_OUT.
// Its body is kept (noteNotice) and is the sign-in screen's text: the following SIGN_OUT or a
// later 401 only adds the server's clock-out sentence, never a generic text of its own.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WfSessionEnd {
  WfSessionEnd._();

  static const String kInfo = 'wf_session_end';   // {reason, clockOut, closedAt, message}

  /// Pure: the reason of a 401 / 403 code (the command carries its own `reason`).
  static String? reasonOfCode(String code) => switch (code) {
        'SIGNED_IN_ELSEWHERE' => 'signed_in_elsewhere',
        'DEVICE_REVOKED' => 'device_revoked',
        'TOKEN_REVOKED' => 'admin_signout',
        'PASSWORD_RESET' => 'password_reset',
        'EMPLOYEE_INACTIVE' => 'employee_inactive',
        'APP_ACCESS_OFF' => 'access_off',
        'TOKEN_EXPIRED' => 'token_expired',
        'LEGACY_WINDOW_ENDED' => 'legacy_window_ended',   // v1.14.0 (§4.2b)
        _ => null,
      };

  /// Pure: what the sign-in screen says. [serverMessage] is used for app access off / moved to a
  /// timekeeper (the company's own words); the shift sentence is added when the server ended it.
  static String message({String? reason, bool clockOut = false, DateTime? closedAt, String? serverMessage, String? notice}) {
    final n = notice?.trim() ?? '';
    final base = n.isNotEmpty ? n : switch (reason) {
      'signed_in_elsewhere' => 'You signed in on another phone, so this phone was signed out.',
      'admin_signout' || 'device_reset' => 'Your company signed you out on this phone.',
      'device_revoked' => 'This phone is no longer allowed for your account. Please contact your administrator.',
      'password_reset' => 'Your password was reset by your company. Sign in with the new password.',
      'employee_inactive' => 'Your account is no longer active. Please contact your HR.',
      'access_off' || 'moved_to_timekeeper' =>
        (serverMessage != null && serverMessage.trim().isNotEmpty) ? serverMessage.trim() : 'Your company turned off app access for you.',
      'token_expired' => 'You were signed out because the app was not used for a long time. Please sign in again.',
      // D-147: the 3-day window for old employee IDs is over
      'LEGACY_WINDOW_ENDED' || 'legacy_window_ended' => 'Old employee IDs can no longer be used. Please sign in with your email.',
      _ => (serverMessage != null && serverMessage.trim().isNotEmpty) ? serverMessage.trim() : 'Your session has ended. Please sign in again.',
    };
    if (!clockOut) return base;
    if (base.contains('ended your shift')) return base;   // the notice already says it
    final at = closedAt == null ? '' : ' at ${AppDateFmt.time(closedAt)}';
    final again = reason == 'signed_in_elsewhere' ? ' Clock in again on the new phone.' : '';
    return '$base Your company ended your shift$at.$again';
  }

  /// Pure: the message for a command / error body map ({reason | code, clockOut, closedAt, message}).
  static String messageOf(Map? m, {String? code, String? notice}) => message(
        notice: notice,
        reason: '${m?['reason'] ?? ''}'.isNotEmpty ? '${m!['reason']}' : (code == null ? null : reasonOfCode(code)),
        clockOut: m?['clockOut'] == true,
        closedAt: DateTime.tryParse('${m?['closedAt'] ?? ''}'),
        serverMessage: m?['message'] is String ? m!['message'] as String : null,
      );

  /// Pure (Pixel test 19 Oct): may [next] replace what is kept? A later, vaguer reply (a plain
  /// 401 TOKEN_INVALID from the live feed seconds after TOKEN_REVOKED) never replaces a kept
  /// reason or a server clock-out.
  static bool replaces(Map? kept, Map next) {
    if (kept == null) return true;
    final keptStrong = kept['clockOut'] == true || '${kept['reason'] ?? ''}'.isNotEmpty;
    final nextStrong = next['clockOut'] == true || '${next['reason'] ?? ''}'.isNotEmpty;
    return nextStrong || !keptStrong;
  }

  /// Inbox events that come just before a SIGN_OUT → the reason they stand for.
  static const Map<String, String> noticeReasons = {
    'account_deactivated': 'employee_inactive',
    'app_access_off': 'access_off',
    'password_reset_by_admin': 'password_reset',
    'phone_revoked': 'device_revoked',
  };

  /// A kept notice older than this is not carried into a sign-out (it was about another one).
  static const Duration noticeFresh = Duration(minutes: 30);

  /// Pure: the kept notice text that still applies at [now], or null.
  static String? freshNotice(Map? kept, DateTime now) {
    final text = '${kept?['notice'] ?? ''}'.trim();
    final at = DateTime.tryParse('${kept?['noticeAt'] ?? ''}');
    if (text.isEmpty || at == null) return null;
    final age = now.toUtc().difference(at.toUtc());
    return age > noticeFresh || age.isNegative && age.abs() > const Duration(minutes: 5) ? null : text;
  }

  /// Pure: what is kept after [next] ({reason, clockOut, closedAt, message} of a command / 401
  /// body, already decided to replace) arrives on top of [kept] — the notice text stays the message.
  static Map<String, dynamic> merged(Map? kept, Map? m, {String? code, DateTime? now}) {
    final notice = freshNotice(kept, now ?? DateTime.now());
    final reason = m?['reason'] ?? (code == null ? null : reasonOfCode(code));
    return {
      'reason': reason ?? (notice != null ? kept!['reason'] : null),
      'clockOut': m?['clockOut'] == true,
      'closedAt': m?['closedAt'],
      'message': messageOf(m, code: code, notice: notice),
      if (notice != null) 'notice': notice,
      if (notice != null) 'noticeAt': kept!['noticeAt'],
    };
  }

  /// Keeps what the server said, for the sign-out that may run later (app opened after a push).
  static Future<void> note(Map? m, {String? code}) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final next = {'reason': m?['reason'] ?? (code == null ? null : reasonOfCode(code)), 'clockOut': m?['clockOut'] == true};
      Map? kept;
      try { kept = jsonDecode(p.getString(kInfo) ?? 'null') as Map?; } catch (_) {}
      if (!replaces(kept, next)) return;
      await p.setString(kInfo, jsonEncode(merged(kept, m, code: code)));
    } catch (_) {}
  }

  /// Pure: the kept state after a session-end inbox notice ([event] in [noticeReasons], text
  /// [body]); null = not such a notice. A clock-out already kept (SIGN_OUT came first) stays.
  static Map<String, dynamic>? withNotice(Map? kept, String? event, String? body, DateTime now) {
    final reason = noticeReasons[event ?? ''];
    final text = (body ?? '').trim();
    if (reason == null || text.isEmpty) return null;
    final clockOut = kept?['clockOut'] == true;
    final closedAt = kept?['closedAt'];
    return {
      'reason': '${kept?['reason'] ?? ''}'.isNotEmpty ? kept!['reason'] : reason,
      'clockOut': clockOut,
      'closedAt': closedAt,
      'message': message(reason: reason, clockOut: clockOut, closedAt: DateTime.tryParse('${closedAt ?? ''}'), notice: text),
      'notice': text,
      'noticeAt': now.toUtc().toIso8601String(),
    };
  }

  /// A NOTIFY push: keeps the text of a session-end notice for the sign-in screen. Never throws.
  static Future<void> noteNotice(String? event, String? body) async {
    try {
      if (!noticeReasons.containsKey(event ?? '')) return;
      final p = await SharedPreferences.getInstance();
      await p.reload();
      Map? kept;
      try { kept = jsonDecode(p.getString(kInfo) ?? 'null') as Map?; } catch (_) {}
      final next = withNotice(kept, event, body, DateTime.now());
      if (next != null) await p.setString(kInfo, jsonEncode(next));
    } catch (_) {}
  }

  /// The kept sign-in-screen text (null = none kept).
  static Future<String?> keptMessage() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final raw = p.getString(kInfo);
      if (raw == null) return null;
      return '${(jsonDecode(raw) as Map)['message'] ?? ''}'.trim().isEmpty ? null : '${(jsonDecode(raw) as Map)['message']}';
    } catch (_) {
      return null;
    }
  }
}
