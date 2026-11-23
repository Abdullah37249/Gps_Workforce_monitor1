import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Services/session_beacon_service.dart';
import '../constants.dart';
import 'wf_api.dart';
import 'wf_breaks.dart';
import 'wf_today.dart';

import '../AppColors.dart';
import '../ui/app_toast.dart';
/// After login / fresh install: the server still holds an OPEN shift for this employee that the
/// APP started on another installation (storage cleared / reinstalled / new phone while clocked in).
///
/// v10.5 (audit 5, MOBILE_API §6 `session`): the employee is ASKED —
///   • Resume here: this phone continues the same session (same server session id), or
///   • Clock out now: ONE clock-out for that session id (a repeat never makes a second one).
/// Sessions not started by the app (biometric device, HR entry — no install id) are never offered.
class SessionRecoveryDialog {
  SessionRecoveryDialog._();

  static Color get _primary => AppColors.tealLight;
  static Color get _amber => AppColors.warning;
  static Color get _amberSoft => AppColors.warningBg;
  static Color get _textPri => AppColors.textPrimary;
  static Color get _textSec => AppColors.textSecondary;
  static Color get _border => AppColors.divider;

  static bool _showing = false;

  static String _t(DateTime? d) => d == null ? '—' : AppDateFmt.dateTime(d);

  /// Call once from Home (post-frame). Silent when nothing to recover.
  /// [known] (build 92): the open session the server named in its refusal — offered as it is.
  static Future<void> checkAndShow(BuildContext context, {bool force = false, ServerSession? known}) async {
    if (_showing) return;
    final s = known ?? await SessionBeaconService.instance.fetchRecoverableSession(force: force);
    if (s == null || !context.mounted) return;
    // Owner 16 Oct (Hashim): a session from an earlier day, or whose shift has ended, can neither
    // be continued nor closed from here (closing it "now" invented a clock-out a day later). The
    // server's message (/config unclosedSession) is shown instead; it is never clocked out.
    final cfg = await WfConfig.cached();
    final unclosed = cfg?['unclosedSession'] is Map ? Map<String, dynamic>.from(cfg!['unclosedSession'] as Map) : null;
    final past = unclosed != null ||
        isPastSession(s.clockInTime, DateTime.now(), (cfg?['shifts'] as List?) ?? const [],
            WfToday.lastCompanyToday ?? await WfToday.companyToday());
    if (past) {
      if (!context.mounted) return;
      await _showUnclosed(context, s, unclosed);
      return;
    }
    _showing = true;
    try {
      if (!context.mounted) return;
      final String? choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 460),
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
            decoration: BoxDecoration(
              color: AppColors.cardBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _border),
              boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 24, offset: const Offset(0, 8))],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(color: _amberSoft, shape: BoxShape.circle),
                      child: Icon(Icons.history_rounded, color: _amber, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('Your shift is still open',
                          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: _textPri)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'The server shows you clocked in, but this phone lost that clock-in (app data cleared, reinstalled or a new phone). '
                      'Continue that shift on this phone, or clock out now.',
                  style: TextStyle(fontSize: 12.5, color: _textSec, height: 1.4),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _border),
                  ),
                  child: Column(
                    children: [
                      _row('Clocked in', _t(s.clockInTime)),
                      if (s.onBreak) _row('Status', 'On a break'),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(ctx).pop('CLOSE'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _amber, side: BorderSide(color: _amber),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: const Text('Clock out now', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => Navigator.of(ctx).pop('RESUME'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _primary, foregroundColor: Colors.white, elevation: 0,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: const Text('Continue here', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      // Build 94 (Pixel 14 Nov): a clock-in finished while the dialog was open — "Continue" must
      // never replace that live session with the offered one.
      final nowIn = (await SharedPreferences.getInstance()..reload()).getBool('isClockedIn') ?? false;
      if (choice == 'RESUME' && nowIn) {
        debugPrint('🛡️ [Recovery] phone clocked in meanwhile — offered session not adopted');
      } else if (choice == 'RESUME') {
        await _resume(s);
      } else if (choice == 'CLOSE') {
        final ok = await SessionBeaconService.instance.resolve(s: s, action: 'CLOSE');
        AppToast.getSnackbar(ok ? 'Clocked out' : 'Not sent',
            ok ? 'The open shift was closed.' : 'Could not reach the server. Try again when online.',
            snackPosition: SnackPosition.TOP);
      }
    } finally {
      _showing = false;
    }
  }

  /// Continue the same server session on this phone: the clocked-in state is written with the
  /// server's session id (clock-out later sends it), then Home is rebuilt so the normal
  /// "restore after restart" path starts the timer and tracking.
  /// Pure: [clockIn] belongs to an earlier company day than [today], or the shift it belongs to
  /// has ended by [now]. Unknown clock-in → false (the old dialog).
  static bool isPastSession(DateTime? clockIn, DateTime now, List<dynamic> shifts, DateTime today) {
    if (clockIn == null) return false;
    final l = clockIn.toLocal();
    if (DateTime(l.year, l.month, l.day).isBefore(DateTime(today.year, today.month, today.day))) return true;
    final ci = clockIn.toUtc(), n = now.toUtc();
    for (final sh in shifts) {
      if (sh is! Map) continue;
      final start = DateTime.tryParse('${sh['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${sh['end'] ?? ''}')?.toUtc();
      if (start == null || end == null) continue;
      if (!ci.isBefore(start.subtract(const Duration(hours: 12))) && ci.isBefore(end)) return !n.isBefore(end);
    }
    return false;
  }

  static const String _kUnclosedShown = 'wf_unclosed_shown';

  static Future<void> _showUnclosed(BuildContext context, ServerSession s, Map<String, dynamic>? u) async {
    final key = '${u?['sessionId'] ?? s.attendanceId}';
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_kUnclosedShown) == key || !context.mounted) return;
    _showing = true;
    try {
      final msg = '${u?['message'] ?? ''}'.trim().isNotEmpty
          ? '${u!['message']}'
          : 'Your shift from ${_t(s.clockInTime)} has no clock-out. It cannot be continued or closed '
              'from this phone, and no clock-out time will be made up for it. HR can correct the day.';
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: Icon(Icons.history_toggle_off_rounded, color: AppColors.error, size: 32),
          title: const Text('Shift without a clock-out'),
          content: Text(msg),
          actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK'))],
        ),
      );
      await prefs.setString(_kUnclosedShown, key);
    } finally {
      _showing = false;
    }
  }

  static Future<void> _resume(ServerSession s) async {
    final prefs = await SharedPreferences.getInstance();
    final id = 'srv-${s.attendanceId}';
    final clockIn = s.clockInTime ?? DateTime.now();
    await prefs.setString('clockInTime', clockIn.toIso8601String());
    await prefs.setString('currentAttendanceId', id);
    await prefs.setString('attendanceId', id);
    await prefs.setString('clockInAttendanceId', id);
    await prefs.setString(WfApi.kSessionId, s.attendanceId);
    await prefs.setString('wf_session_in_$id', s.attendanceId);
    await prefs.setString('attendance_in_mode', 'online');
    await prefs.setBool('isClockedIn', true);
    await prefs.setBool('flutter.isClockedIn', true);
    await prefs.setInt('flutter.clockInTimeMs', clockIn.millisecondsSinceEpoch);
    await prefs.setInt('secondsPassed', DateTime.now().difference(clockIn).inSeconds.clamp(0, 1 << 30));
    if (s.onBreak) await prefs.setBool(WfBreaks.kOnBreak, true);
    Get.offAllNamed(routeHome);
  }

  static Widget _row(String k, String v, {bool small = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 105, child: Text(k, style: TextStyle(fontSize: 11.5, color: _textSec))),
        Expanded(
          child: Text(v,
              style: TextStyle(fontSize: small ? 11.5 : 12.5, fontWeight: FontWeight.w700, color: _textPri)),
        ),
      ],
    ),
  );
}