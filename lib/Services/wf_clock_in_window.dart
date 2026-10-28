// ═════════════════════════════════════════════════════════════════════════════
// WfClockInWindow — the clock-in buffer policy (Work-Force, 28 Oct; pure apart from [lastClockIn])
//
// The server refuses a clock-in (409, also offline ones: stored "refused"):
//   CLOCKIN_NOT_OPEN — earlier than clockIn.minutesBeforeShift before the shift start;
//   CLOCKIN_CLOSED   — later than allowAfterShiftStartMinutes after the start, for the shift's FIRST
//                      clock-in only (clocking in again after a clock-out is allowed).
// The rules are the clock-in date's own: /config shifts[].dayRules.clockIn (a rule may start
// tomorrow); the top-level clockIn block only when the day has none (older server).
// The app blocks the same clock-ins first, online and offline. When it cannot tell (no shift, no
// rule, unknown history) it lets the clock-in through and the server decides.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_shift_clock.dart';

typedef ClockInRefusal = ({String code, int minutes, DateTime start});

class WfClockInWindow {
  WfClockInWindow._();

  static const String notOpen = 'CLOCKIN_NOT_OPEN';
  static const String closed = 'CLOCKIN_CLOSED';

  /// Kept across clock-outs (unlike clockInTime): the last clock-in on this phone.
  static const String kLastClockIn = 'wf_last_clock_in_at';

  static Future<void> noteClockIn(DateTime at) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(kLastClockIn, at.toUtc().toIso8601String());
    } catch (_) {}
  }

  static Future<DateTime?> lastClockIn() async {
    try {
      final p = await SharedPreferences.getInstance();
      return DateTime.tryParse(p.getString(kLastClockIn) ?? '');
    } catch (_) {
      return null;
    }
  }

  /// The clockIn rule block for [shift]: its dayRules, else the top-level one.
  static Map<dynamic, dynamic>? rulesFor(Map<dynamic, dynamic>? cfg, Map<dynamic, dynamic>? shift) {
    final dr = shift?['dayRules'];
    if (dr is Map && dr['clockIn'] is Map) return dr['clockIn'] as Map;
    final top = cfg?['clockIn'];
    return top is Map ? top : null;
  }

  /// Pure: why a clock-in at [now] is refused, or null. [lastClockIn] = the phone's last clock-in
  /// (null = not known: the first-clock-in cut-off is then left to the server).
  static ClockInRefusal? check(DateTime now, Map<dynamic, dynamic>? cfg, {DateTime? lastClockIn}) {
    final shifts = (cfg?['shifts'] as List?) ?? const [];
    final shift = WfShiftClock.runningShift(now, shifts);
    if (shift == null) return null;
    final start = DateTime.tryParse('${shift['start'] ?? ''}')?.toUtc();
    final end = DateTime.tryParse('${shift['end'] ?? ''}')?.toUtc();
    if (start == null || end == null || !end.isAfter(start)) return null;
    final n = now.toUtc();
    if (!n.isBefore(end)) return null;   // after the end: the shift-end / overtime rules decide
    final rule = rulesFor(cfg, shift);
    if (rule == null) return null;
    int? mins(String k) => (rule[k] as num?)?.toInt();

    final before = mins('minutesBeforeShift');
    if (before != null && before > 0 && n.isBefore(start.subtract(Duration(minutes: before)))) {
      return (code: notOpen, minutes: before, start: start);
    }
    final after = mins('allowAfterShiftStartMinutes');
    if (after != null && after > 0 && n.isAfter(start.add(Duration(minutes: after))) && lastClockIn != null) {
      // the shift's first clock-in: none on this phone since the earliest a clock-in could count
      final opens = start.subtract((before ?? 0) > 0 ? Duration(minutes: before!) : const Duration(hours: 12));
      if (lastClockIn.toUtc().isBefore(opens)) return (code: closed, minutes: after, start: start);
    }
    return null;
  }

  /// Plain words for [r] (also used for the server's 409 with the same codes).
  static String text(ClockInRefusal r) => r.code == notOpen
      ? 'You can clock in from ${r.minutes} minutes before your shift starts.'
      : 'Clock-in closed ${r.minutes} minutes after your shift started. Please contact your supervisor.';
}
