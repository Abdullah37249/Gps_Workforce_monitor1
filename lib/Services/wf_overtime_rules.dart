// ═════════════════════════════════════════════════════════════════════════════
// WfOvertimeRules — owner rules (server 16 Oct, 21:00)
//
// 1. Clock-in after the shift end: /config.shifts[] {hasShiftRule, overtimeAllowed,
//    clockIn.afterShiftEnd 'refuse' | 'overtime'}. 'refuse' blocks after that day's end (a night
//    shift ends on the next date); a day without a start (off day / holiday / leave) with 'refuse'
//    blocks all day; hasShiftRule false is never blocked. Judged on the phone, so it works offline.
// 2. Overtime auto clock-out at the server's `autoClockOutAt` (/config.overtime, the clock-in reply
//    and the heartbeat's overtime) — kept here and used by WfShiftClock as the deadline.
// 3. A clock-in sent later from the queue can come back 200 {refused: true, code:
//    'OVERTIME_NOT_ALLOWED', message}: the open local session is closed and the message shown.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_shift_clock.dart';

class WfClockInRefusal {
  final String why;       // after_shift_end | no_shift_day
  final String message;
  const WfClockInRefusal(this.why, this.message);
}

class WfOvertimeRules {
  WfOvertimeRules._();

  static const String kAutoAt = 'wf_ot_auto_at';            // epoch ms from the server
  static const String kRefused = 'wf_clockin_refused';      // {attendanceId, message}
  static const String overtimeReason = 'Overtime End - Auto Clockout';
  static const String serverClosedReason = 'Closed by server - shift end';
  static const String kServerClosed = 'wf_server_closed';   // {sessionId, at}
  static const String noShiftText = 'No shift is assigned to you, so you cannot clock in. Ask HR to assign your shift.';

  /// Pure: why a clock-in at [now] is refused by the shift rules, or null when it is allowed.
  /// [today] is the company date (yyyy-MM-dd). Old servers without the fields → never blocked.
  static WfClockInRefusal? clockInRefusal(DateTime now, List<dynamic> shifts, String today) {
    final n = now.toUtc();
    Map? todayEntry;
    Map? ended;          // the latest shift that already ended (≤ 24 h ago)
    DateTime? endedAt;
    for (final s in shifts) {
      if (s is! Map) continue;
      if (s['hasShiftRule'] == false) {
        // 16 Oct (NO_SHIFT): no shift assigned → no clock-in; an old server (no refuse field) never blocks
        final ci = s['clockIn'];
        if (ci is Map && '${ci['refuse'] ?? ''}' == 'NO_SHIFT') {
          return const WfClockInRefusal('no_shift_rule', noShiftText);
        }
        return null;
      }
      final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      // a shift running now (or starting within 12 h) allows the clock-in
      if (start != null && end != null && n.isBefore(end) &&
          !n.isBefore(start.subtract(const Duration(hours: 12)))) {
        return null;
      }
      if ('${s['date'] ?? ''}' == today) todayEntry = s;
      if (end != null && !n.isBefore(end) && n.difference(end) <= const Duration(hours: 24) &&
          (endedAt == null || end.isAfter(endedAt))) {
        ended = s;
        endedAt = end;
      }
    }
    final todayStart = DateTime.tryParse('${todayEntry?['start'] ?? ''}')?.toUtc();
    // today's shift still ahead (a night shift tonight) → the shift that ended last decides
    final s = (todayEntry != null && (todayStart == null || !n.isBefore(todayStart))) ? todayEntry : ended;
    if (s == null || !_refuses(s)) return null;
    if (DateTime.tryParse('${s['start'] ?? ''}') == null) {
      return const WfClockInRefusal('no_shift_day',
          'You have no shift today and overtime is not allowed, so you cannot clock in.');
    }
    return const WfClockInRefusal('after_shift_end',
        'Your shift has ended and overtime is not allowed today, so you cannot clock in.');
  }

  static bool _refuses(Map s) {
    if (s['hasShiftRule'] == false) return false;
    final ci = s['clockIn'];
    final rule = ci is Map ? '${ci['afterShiftEnd'] ?? ''}' : '';
    if (rule.isNotEmpty) return rule == 'refuse';
    return false;   // field not sent (old server) → never blocked here
  }

  /// Keeps the server's overtime auto clock-out time from an `overtime` object (null = no change;
  /// an object without autoClockOutAt clears it).
  static Future<void> noteServer(Object? overtime, {bool remaining = true}) async {
    if (overtime is! Map) return;
    final prefs = await SharedPreferences.getInstance();
    final rem = overtime['remainingTodayMinutes'];
    // the minutes left as the overtime session STARTS; later beats during it would shorten it
    if (rem is num && remaining) {
      await prefs.setInt(kRemaining, rem.toInt());
    }
    final at = DateTime.tryParse('${overtime['autoClockOutAt'] ?? ''}');
    if (at == null) {
      await prefs.remove(kAutoAt);
    } else {
      await prefs.setInt(kAutoAt, at.millisecondsSinceEpoch);
    }
  }

  /// The overtime auto clock-out instant: the server's latest value, else /config.overtime.
  static Future<DateTime?> autoAt(Map<String, dynamic>? cfg) async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(kAutoAt);
    if (ms != null && ms > 0) return DateTime.fromMillisecondsSinceEpoch(ms);
    final ot = cfg?['overtime'];
    final now = cfg?['overtimeNow'];
    return DateTime.tryParse('${(now is Map ? now['autoClockOutAt'] : null) ?? (ot is Map ? ot['autoClockOutAt'] : null) ?? ''}')
        ?.toLocal();
  }

  static const String kRemaining = 'wf_ot_remaining_min';   // from the server's latest `overtime`

  /// The overtime minutes a session clocked in at [clockIn] may last (owner rule 16 Oct: counted
  /// from the overtime clock-in). Null = not an overtime session / overtime not allowed.
  static Future<int?> minutesFor(DateTime clockIn, Map<String, dynamic>? cfg) async {
    final shifts = (cfg?['shifts'] as List?) ?? const [];
    if (!WfShiftClock.afterShiftEnd(clockIn, shifts)) return null;
    final ot = cfg?['overtime'];
    if (ot is Map && ot['enabled'] == false) return null;
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getInt(kRemaining);
    if (kept != null) return kept > 0 ? kept : null;
    final now = cfg?['overtimeNow'];
    final n = (now is Map ? now['remainingTodayMinutes'] : null) ?? (ot is Map ? ot['dailyCapMinutes'] : null);
    return n is num && n > 0 ? n.toInt() : null;
  }

  static Future<void> clearAutoAt() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kAutoAt);
  }

  /// Pure: the refusal in a 200 reply to a clock-in sent later (null = accepted).
  static String? refusedMessage(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['refused'] == true) {
        final m = '${j['message'] ?? ''}'.trim();
        return m.isEmpty ? 'The server did not accept this clock-in: overtime is not allowed.' : m;
      }
    } catch (_) {}
    return null;
  }

  /// Home listens: a refused clock-in to close locally ({attendanceId, message}).
  static final ValueNotifier<Map<String, String>?> refused = ValueNotifier(null);

  static Future<void> noteRefused(String attendanceId, String message) async {
    final v = {'attendanceId': attendanceId, 'message': message};
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kRefused, jsonEncode(v));
    } catch (_) {}
    refused.value = v;
  }

  /// A refusal kept while the app was closed (null = none).
  static Future<Map<String, String>?> pendingRefused() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(kRefused);
      if (s == null) return null;
      return Map<String, String>.from((jsonDecode(s) as Map).map((k, v) => MapEntry('$k', '$v')));
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearRefused() async {
    refused.value = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kRefused);
  }

  // ── SESSION_CLOSED (heartbeat command, §9.3): the server closed the open session at shift end ──

  /// Home listens: {sessionId, at} — close locally at `at`, never send a clock-out for it.
  static final ValueNotifier<Map<String, String>?> serverClosed = ValueNotifier(null);

  static Future<void> noteServerClosed(Map<String, dynamic>? cmd) async {
    final at = DateTime.tryParse('${cmd?['at'] ?? ''}');
    if (at == null) return;
    final v = {'sessionId': '${cmd?['sessionId'] ?? ''}', 'at': at.toUtc().toIso8601String()};
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kServerClosed, jsonEncode(v));
    } catch (_) {}
    serverClosed.value = v;
  }

  static Future<Map<String, String>?> pendingServerClosed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(kServerClosed);
      if (s == null) return null;
      return Map<String, String>.from((jsonDecode(s) as Map).map((k, v) => MapEntry('$k', '$v')));
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearServerClosed() async {
    serverClosed.value = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kServerClosed);
  }
}
