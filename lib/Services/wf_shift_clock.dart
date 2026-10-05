// ═════════════════════════════════════════════════════════════════════════════
// WfShiftClock — the ONE automatic clock-out rule (v10.5, audit item 11, MOBILE_API.md §6)
//
// From /config:  "autoClockOut": { "atShiftEnd": true, "maxOpenHours": 16 }
//                "shifts": [{ "start": "…Z", "end": "…Z", "spansMidnight": … }, …]
// The deadline of an open session is the earlier of
//   • the END of the shift the clock-in belongs to (only when atShiftEnd), and
//   • clock-in + maxOpenHours.
// Shift times are instants, so a night shift (20:00 → 04:00) simply ends the next morning —
// nothing happens at midnight any more. A clock-in made AFTER its shift ended (overtime, §7.2)
// has no shift-end deadline: only maxOpenHours (and the overtime cap of the overtime service).
//
// The deadline is written to preferences (`wf_auto_clockout_at`, epoch ms, and
// `wf_auto_clockout_reason`); TimerCard acts on it while the app runs, and the native
// LocationMonitorService reads the same two values (flutter.wf_auto_clockout_*) when the app is
// closed and leaves a critical event that TimerCard turns into the clock-out. Replaces the
// three 23:58 rules (TimerCard, AttendanceOutViewModel, LocationMonitorService), the
// cached_end_time wall-clock polls and the "previous day = stale" restart rule.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

class WfAutoClockOut {
  final DateTime at;
  final String reason;   // old reason text, mapped by WfApi.mapReason (shift_end / stale_session)
  const WfAutoClockOut(this.at, this.reason);
  @override
  String toString() => 'WfAutoClockOut($at, $reason)';
}

class WfShiftClock {
  WfShiftClock._();

  static const String kAt = 'wf_auto_clockout_at';
  static const String kReason = 'wf_auto_clockout_reason';
  static const String shiftEndReason = 'System Clock out - On Shift end';
  static const String maxOpenReason = 'stale_session_auto';

  /// Without any /config yet (first start offline) a session is still closed after this long.
  static const int fallbackMaxOpenHours = 16;

  /// Pure: the deadline for a session that started at [clockIn].
  static WfAutoClockOut? deadline({
    required DateTime clockIn,
    required List<dynamic> shifts,
    Map<dynamic, dynamic>? autoClockOut,
    bool haveConfig = true,
  }) {
    final atShiftEnd = autoClockOut == null ? haveConfig : autoClockOut['atShiftEnd'] != false;
    final num? maxH = autoClockOut != null
        ? autoClockOut['maxOpenHours'] as num?
        : (haveConfig ? null : fallbackMaxOpenHours);
    final ci = clockIn.toUtc();

    DateTime? shiftEnd;
    if (atShiftEnd) {
      for (final s in shifts) {
        if (s is! Map) continue;
        final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
        final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
        if (start == null || end == null || !end.isAfter(start)) continue;
        // the shift this clock-in belongs to: before its end, and not earlier than 12 h before its start
        if (!ci.isBefore(end) || ci.isBefore(start.subtract(const Duration(hours: 12)))) continue;
        if (shiftEnd == null || end.isBefore(shiftEnd)) shiftEnd = end;
      }
    }

    DateTime? at;
    String reason = '';
    if (shiftEnd != null) {
      at = shiftEnd;
      reason = shiftEndReason;
    }
    if (maxH != null && maxH > 0) {
      final m = ci.add(Duration(minutes: (maxH * 60).round()));
      if (at == null || m.isBefore(at)) {
        at = m;
        reason = maxOpenReason;
      }
    }
    return at == null ? null : WfAutoClockOut(at.toLocal(), reason);
  }

  /// The deadline for [clockIn] from the cached /config.
  static Future<WfAutoClockOut?> forClockIn(DateTime clockIn) async {
    final cfg = await WfConfig.cached();
    return deadline(
      clockIn: clockIn,
      shifts: (cfg?['shifts'] as List?) ?? const [],
      autoClockOut: cfg?['autoClockOut'] is Map ? cfg!['autoClockOut'] as Map : null,
      haveConfig: cfg != null,
    );
  }

  /// Computes and stores the deadline of the open session (clock-in, app start, /config reload).
  static Future<WfAutoClockOut?> arm([DateTime? clockIn]) async {
    final prefs = await SharedPreferences.getInstance();
    final ci = clockIn ?? DateTime.tryParse(prefs.getString('clockInTime') ?? '');
    if (ci == null || !(prefs.getBool('isClockedIn') ?? false)) {
      await disarm();
      return null;
    }
    final d = await forClockIn(ci);
    if (d == null) {
      await disarm();
    } else {
      await prefs.setInt(kAt, d.at.millisecondsSinceEpoch);
      await prefs.setString(kReason, d.reason);
    }
    return d;
  }

  static Future<void> disarm() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kAt);
    await prefs.remove(kReason);
  }

  /// The stored deadline (null = none).
  static Future<WfAutoClockOut?> stored() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final ms = prefs.getInt(kAt);
    if (ms == null || ms <= 0) return null;
    return WfAutoClockOut(DateTime.fromMillisecondsSinceEpoch(ms), prefs.getString(kReason) ?? shiftEndReason);
  }

  /// Pure: true when [clockIn] is after the end of a shift that ended in the 12 hours before it
  /// (an overtime clock-in, §7.2) and no shift is running at that moment.
  static bool afterShiftEnd(DateTime clockIn, List<dynamic> shifts) {
    final ci = clockIn.toUtc();
    var ended = false;
    for (final s in shifts) {
      if (s is! Map) continue;
      final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (start == null || end == null) continue;
      if (!ci.isBefore(start) && ci.isBefore(end)) return false;   // inside a shift
      if (!ci.isBefore(end) && ci.difference(end) <= const Duration(hours: 12)) ended = true;
    }
    return ended;
  }

  static Future<bool> isOvertimeClockIn(DateTime clockIn) async {
    final cfg = await WfConfig.cached();
    final ot = cfg?['overtime'];
    if (ot is Map && ot['enabled'] == false) return false;
    return afterShiftEnd(clockIn, (cfg?['shifts'] as List?) ?? const []);
  }
}
