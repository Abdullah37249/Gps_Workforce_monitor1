import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Services/session_beacon_service.dart';
import '../ViewModels/attendance_out_view_model.dart';

/// After login / fresh install: if the server still holds an OPEN shift for
/// this employee from ANOTHER installation (storage cleared / reinstalled
/// while clocked in), close it automatically and inform the user.
///
/// No "continue" option — a shift never carries over to a new install.
/// Clock-out time = the last moment the old installation reported in
/// (server LAST_SEEN); the server's shift-end trigger caps it as usual.
class SessionRecoveryDialog {
  SessionRecoveryDialog._();

  static const _primary = Color(0xFF0F766E);
  static const _amber   = Color(0xFFB45309);
  static const _amberSoft = Color(0xFFFEF3C7);
  static const _textPri = Color(0xFF1F2937);
  static const _textSec = Color(0xFF475569);
  static const _border  = Color(0xFFE7E5D9);

  static String _t(DateTime? d) => d == null ? '—' : DateFormat('dd MMM, hh:mm a').format(d);

  /// Call once from Home (post-frame). Silent when nothing to recover.
  static Future<void> checkAndShow(BuildContext context, {bool force = false}) async {
    final s = await SessionBeaconService.instance.fetchRecoverableSession(force: force);
    if (s == null) return;

    final DateTime closedAt = await _autoClose(s);
    if (!context.mounted) return;

    await showDialog(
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
            color: Colors.white,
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
                    decoration: const BoxDecoration(color: _amberSoft, shape: BoxShape.circle),
                    child: const Icon(Icons.history_rounded, color: _amber, size: 22),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('Previous shift closed',
                        style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: _textPri)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                'App data was cleared or the app was reinstalled while you were clocked in. '
                    'That shift has been closed automatically and sent to the server.',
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
                    _row('Clocked out', _t(closedAt)),
                    _row('Attendance ID', s.attendanceId, small: true),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              ElevatedButton(
                onPressed: () => Navigator.of(ctx).pop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _primary, foregroundColor: Colors.white, elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('OK', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Writes a real ATTENDANCE_OUT for the server's attendance id and tells
  /// the server the session is closed. Local clock-in state is NOT restored.
  static Future<DateTime> _autoClose(ServerSession s) async {
    final prefs = await SharedPreferences.getInstance();
    final String id = s.attendanceId;
    final DateTime clockIn = s.clockInTime ?? DateTime.now();
    DateTime closedAt = s.lastSeen ?? DateTime.now();
    if (closedAt.isBefore(clockIn)) closedAt = clockIn;

    // The OUT VM derives total_time from these keys; set them for this id only.
    await prefs.setString('clockInTime', clockIn.toIso8601String());
    await prefs.setString('currentAttendanceId', id);
    await prefs.setString('attendanceId', id);
    await prefs.setString('clockInAttendanceId', id);
    await prefs.setString('attendance_in_mode', 'recovered');
    await prefs.setString('attendance_out_mode', 'recovered');

    try {
      final empId = (prefs.get('emp_id') ?? prefs.getString('userId') ?? '').toString();
      final outVM = Get.isRegistered<AttendanceOutViewModel>()
          ? Get.find<AttendanceOutViewModel>()
          : Get.put(AttendanceOutViewModel(), permanent: true);
      await outVM.clockOut(
        empId: empId,
        clockOutTime: closedAt,
        totalDistance: 0.0,
        isAuto: true,
        reason: 'System Clock Out - App Data Cleared by User',
        customAddress: 'App data cleared / reinstalled on device',
        attendanceOutIdOverride: id,
      );
      await SessionBeaconService.instance.beacon(
          attendanceId: id, punch: 'OUT', punchTime: closedAt, attendanceMode: 'recovered');
      await SessionBeaconService.instance.resolve(s: s, action: 'CLOSE');
    } catch (e) {
      debugPrint('❌ [Recovery] auto clock-out failed: $e');
    }

    // Make sure this install is NOT left clocked in.
    await prefs.setBool('isClockedIn', false);
    await prefs.remove('clockInTime');
    await prefs.remove('currentAttendanceId');
    await prefs.remove('clockInAttendanceId');
    return closedAt;
  }

  static Widget _row(String k, String v, {bool small = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 105, child: Text(k, style: const TextStyle(fontSize: 11.5, color: _textSec))),
        Expanded(
          child: Text(v,
              style: TextStyle(fontSize: small ? 10.5 : 12.5, fontWeight: FontWeight.w700, color: _textPri)),
        ),
      ],
    ),
  );
}