import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Services/session_beacon_service.dart';
import '../constants.dart';
import 'wf_api.dart';
import 'wf_breaks.dart';

import '../ui/app_ui.dart';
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

  static String _t(DateTime? d) => d == null ? '—' : DateFormat('dd MMM, hh:mm a').format(d);

  /// Call once from Home (post-frame). Silent when nothing to recover.
  static Future<void> checkAndShow(BuildContext context, {bool force = false}) async {
    if (_showing) return;
    final s = await SessionBeaconService.instance.fetchRecoverableSession(force: force);
    if (s == null || !context.mounted) return;
    _showing = true;
    try {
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
                  'You clocked in from the app on another installation (app data cleared, reinstalled or a new phone). '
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
      if (choice == 'RESUME') {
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