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
import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_overtime_end.dart';
import 'wf_overtime_rules.dart';
import 'wf_today.dart';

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
    int? overtimeMinutes,
    DateTime? overtimeEndAt,
  }) {
    final atShiftEnd = autoClockOut == null ? haveConfig : autoClockOut['atShiftEnd'] != false;
    final num? maxH = autoClockOut != null
        ? autoClockOut['maxOpenHours'] as num?
        : (haveConfig ? null : fallbackMaxOpenHours);
    final ci = clockIn.toUtc();

    final DateTime? shiftEnd = atShiftEnd ? shiftEndFor(ci, shifts) : null;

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
    // 16 Oct rules: the server's overtime auto clock-out time (overtime_end)
    // Owner rule (16 Oct): EVERY session is clocked out at its shift end. Overtime is a NEW
    // clock-in after the shift end; its timer starts at that clock-in and it is clocked out when
    // the allowed overtime minutes are used up.
    // Build 97 (D-186 full, 1.36): the overtime session's own end (WfOvertimeEnd.sessionEnd / the
    // server's autoClockOutAt) replaces clock-in + minutes — it counts from overtimeStartsAt and stops
    // at the date's overtime end
    if (shiftEnd == null && overtimeEndAt != null) {
      final o = overtimeEndAt.toUtc();
      if (at == null || o.isBefore(at)) {
        at = o;
        reason = WfOvertimeRules.overtimeReason;
      }
    } else if (shiftEnd == null && overtimeMinutes != null && overtimeMinutes > 0) {
      final o = ci.add(Duration(minutes: overtimeMinutes));
      if (at == null || o.isBefore(at)) {
        at = o;
        reason = WfOvertimeRules.overtimeReason;
      }
    }
    return at == null ? null : WfAutoClockOut(at.toLocal(), reason);
  }

  /// Pure: the end (UTC) of the /config shift a clock-in at [clockIn] belongs to — before its end,
  /// and not earlier than 12 h before its start; null when none (also used by §7 earlyOut).
  static DateTime? shiftEndFor(DateTime clockIn, List<dynamic> shifts) {
    final ci = clockIn.toUtc();
    // A16 24 Nov: an overtime clock-in (after a shift's end, before its overtimeEndAt) belongs to
    // that overtime, not to the next shift starting within 12 h — it was armed for the next shift's
    // end (03:00) and ran past the 14:45 overtime end.
    final inOvertime = inOvertimeWindow(ci, shifts);
    DateTime? shiftEnd;
    for (final s in shifts) {
      if (s is! Map) continue;
      final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (start == null || end == null || !end.isAfter(start)) continue;
      if (!ci.isBefore(end) || ci.isBefore(start.subtract(const Duration(hours: 12)))) continue;
      if (inOvertime && ci.isBefore(start)) continue;
      if (shiftEnd == null || end.isBefore(shiftEnd)) shiftEnd = end;
    }
    return shiftEnd;
  }

  /// Pure (E2E 21 Nov): the start (UTC) of the same shift [shiftEndFor] picks; null when none.
  static DateTime? shiftStartFor(DateTime clockIn, List<dynamic> shifts) {
    final end = shiftEndFor(clockIn, shifts);
    if (end == null) return null;
    for (final s in shifts) {
      if (s is! Map) continue;
      final e = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (e != null && e.isAtSameMomentAs(end)) return DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
    }
    return null;
  }

  /// The deadline for [clockIn] from the cached /config.
  static Future<WfAutoClockOut?> forClockIn(DateTime clockIn) async {
    final cfg = await WfConfig.cached();
    final shifts = (cfg?['shifts'] as List?) ?? const [];
    return deadline(
      clockIn: clockIn,
      shifts: shifts,
      autoClockOut: cfg?['autoClockOut'] is Map ? cfg!['autoClockOut'] as Map : null,
      haveConfig: cfg != null,
      overtimeMinutes: await WfOvertimeRules.minutesFor(clockIn, cfg),
      overtimeEndAt: await overtimeEnd136(clockIn, cfg),
    );
  }

  /// Build 97 (D-186 full, §38): on a 1.36 /config, the end of an overtime session clocked in at
  /// [clockIn] — the server's autoClockOutAt for it when heard, else computed from the day's rules
  /// (also offline); never past the date's overtimeEndAt. Null on a 1.35 /config, inside a shift, or
  /// on a day without overtime.
  static Future<DateTime?> overtimeEnd136(DateTime clockIn, Map<String, dynamic>? cfg) async {
    if (!WfOvertimeEnd.v136(cfg)) return null;
    final date = WfOvertimeRules.dayKey(clockIn.toLocal());
    final entry = WfOvertimeEnd.entryFor(clockIn, (cfg?['shifts'] as List?) ?? const [], date);
    if (entry == null || WfOvertimeEnd.rulesOf(entry) == null) return null;
    var end = await WfOvertimeRules.serverEndFor(clockIn) ??
        WfOvertimeEnd.sessionEnd(
          clockIn: clockIn,
          entry: entry,
          minutesLeft: await WfOvertimeRules.minutesLeft136(cfg, entry),
          firstClockIn: await WfOvertimeRules.firstOwnClockIn(date),
        );
    final dateEnd = DateTime.tryParse('${entry['overtimeEndAt'] ?? ''}')?.toUtc();
    if (end != null && dateEnd != null && end.isAfter(dateEnd)) end = dateEnd;
    return end;
  }

  /// Build 97 (1.36): the minimum overtime minutes of the session's day (below them nothing counts).
  static const String kOtMinimum = 'wf_ot_session_minimum';

  /// Computes and stores the deadline of the open session (clock-in, app start, /config reload).
  static Future<WfAutoClockOut?> arm([DateTime? clockIn]) async {
    final prefs = await SharedPreferences.getInstance();
    final ci = clockIn ?? DateTime.tryParse(prefs.getString('clockInTime') ?? '');
    if (ci == null || !(prefs.getBool('isClockedIn') ?? false)) {
      await disarm();
      return null;
    }
    unawaited(WfOvertimeRules.noteOwnClockIn(ci));   // build 97: scenario 1 offline, first clock-in of a day off
    var d = await forClockIn(ci);
    // Owner (21 Nov): overtime stopped for an overtime session already running (switched off, no
    // longer allowed, limit used) → clocked out now, when the phone learns it — never backdated
    try {
      final cfg = await WfConfig.cached();
      final shifts = (cfg?['shifts'] as List?) ?? const [];
      if (cfg != null && afterShiftEnd(ci, shifts)) {
        final day = endedShiftDate(ci, shifts) ?? WfOvertimeRules.dayKey(await WfToday.companyToday());
        final tile = WfOvertimeRules.tileWithUsed(
            WfOvertimeRules.overtimeTileText(cfg, day, keptRemaining: await WfOvertimeRules.keptRemaining(),
                    ownClockIns: await WfOvertimeRules.ownClockIns()) ?? '',
            cfg, await WfOvertimeRules.usedToday());
        final stop = overtimeStopReason(tile, cfg, day);
        if (stop != null) d = WfAutoClockOut(DateTime.now(), stop);
      }
    } catch (_) {}
    if (d != null && d.at.isBefore(DateTime.now())) d = WfAutoClockOut(DateTime.now(), d.reason);
    if (d == null) {
      await disarm();
    } else {
      await prefs.setInt(kAt, d.at.millisecondsSinceEpoch);
      await prefs.setString(kReason, d.reason);
      // an overtime session: its start, so the minutes it used come off the day's allowance
      if (d.reason == WfOvertimeRules.overtimeReason) {
        // Build 97 (1.36): a clock-in in the waiting time counts from overtimeStartsAt
        var from = ci;
        int? minimum;
        try {
          final cfg = await WfConfig.cached();
          if (WfOvertimeEnd.v136(cfg)) {
            final entry = WfOvertimeEnd.entryFor(ci, (cfg?['shifts'] as List?) ?? const [], WfOvertimeRules.dayKey(ci.toLocal()));
            if (entry != null) {
              from = WfOvertimeEnd.countsFrom(ci, entry).toLocal();
              final m = WfOvertimeEnd.rulesOf(entry)?['minimumMinutes'];
              if (m is num && m > 0) minimum = m.toInt();
            }
          }
        } catch (_) {}
        await prefs.setString(kOtStart, from.toIso8601String());
        if (minimum != null) {
          await prefs.setInt(kOtMinimum, minimum);
        } else {
          await prefs.remove(kOtMinimum);
        }
      }
    }
    return d;
  }

  /// Pure (owner 21 Nov): why a running overtime session must end now, from the day's tile text
  /// ([WfOvertimeRules.overtimeTileText] + used minutes); null = it goes on. Limit used → the overtime
  /// end; anything else "Not allowed" → the rules changed.
  static String? overtimeStopReason(String tile, Map<dynamic, dynamic>? cfg, String day) {
    if (tile == 'Allowed · 0 min left') return WfOvertimeRules.overtimeReason;
    if (tile != 'Not allowed') return null;
    for (final s in (cfg?['shifts'] as List? ?? const [])) {
      if (s is Map && '${s['date'] ?? ''}' == day) {
        final as = s['afterShift'];
        if (as is Map && as['code'] == 'OVERTIME_LIMIT_USED') return WfOvertimeRules.overtimeReason;
      }
    }
    return WfOvertimeRules.rulesChangedReason;
  }

  /// Pure: the /config date (yyyy-MM-dd) of the shift that ended in the 12 h before [clockIn] — an
  /// overtime session belongs to that day (also past midnight); null when none.
  static String? endedShiftDate(DateTime clockIn, List<dynamic> shifts) {
    final ci = clockIn.toUtc();
    DateTime? latest;
    String? date;
    for (final s in shifts) {
      if (s is! Map) continue;
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (end == null || ci.isBefore(end) || ci.difference(end) > const Duration(hours: 12)) continue;
      if (latest == null || end.isAfter(latest)) { latest = end; date = s['date']?.toString(); }
    }
    return date;
  }

  static const String kOtStart = 'wf_ot_session_start';

  /// Pure (build 97): an overtime session counted from [start] to [end] stayed under [minimum] minutes.
  static bool belowMinimum(DateTime start, DateTime end, int? minimum) =>
      minimum != null && minimum > 0 && end.difference(start).inSeconds < minimum * 60;

  static Future<void> disarm() async {
    final prefs = await SharedPreferences.getInstance();
    // owner 16 Oct: 10 min allowed, 5 used → the next overtime clock-in gets 5 (also offline;
    // online the server's remainingTodayMinutes replaces it at the next heartbeat / clock-in)
    final start = DateTime.tryParse(prefs.getString(kOtStart) ?? '');
    if (start != null) {
      final endMs = prefs.getInt(kAt);
      var end = DateTime.now();
      if (endMs != null && endMs < end.millisecondsSinceEpoch) end = DateTime.fromMillisecondsSinceEpoch(endMs);
      final out = DateTime.tryParse(prefs.getString('fastClockOutTime') ?? '');
      if (out != null && out.isAfter(start) && out.isBefore(end)) end = out;
      final used = end.difference(start).inMinutes;
      final left = prefs.getInt(WfOvertimeRules.kRemaining);
      if (left != null) await prefs.setInt(WfOvertimeRules.kRemaining, (left - used).clamp(0, left));
      // E2E 21 Nov (Pixel): every overtime session got the full 10 min again (the server's
      // remainingTodayMinutes only drops when the day is recomputed, and rounds to 15) — the raw
      // minutes used today are kept on the phone and come off the cap
      final usedUp = (end.difference(start).inSeconds + 59) ~/ 60;   // part minutes count (cap side)
      await WfOvertimeRules.addUsedToday(usedUp < 0 ? 0 : usedUp, start);
      // Build 97 (D-186 full): below the day's minimum the overtime is not counted — tell the employee
      final minimum = prefs.getInt(kOtMinimum);
      if (belowMinimum(start, end, minimum)) {
        WfOvertimeRules.afterShiftNote.value = WfOvertimeEnd.minimumLine(minimum!, WfOvertimeEnd.lang());
      }
      await prefs.remove(kOtStart);
      await prefs.remove(kOtMinimum);
    }
    await prefs.remove(kAt);
    await prefs.remove(kReason);
    // leftovers of the old overtime timer (removed 16 Oct; this deadline replaced it)
    await prefs.remove('overtime_session_clock_in_time');
    await prefs.remove('overtime_session_end_time');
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

  /// Pure (build 99, iPhone test 23 Nov): [now] is after a shift's end and before its overtime end
  /// (/config shifts[].overtimeEndAt), and overtime is not switched off for that day — a clock-in now is
  /// overtime for that shift, never one "too early" for the next shift. [runningShift] counts the next
  /// shift from 12 h before its start, so after 21:00 a Monday 09:00–18:00 overtime clock-in was
  /// refused "Too early to clock in" (Tuesday 09:00 is 11.5 h away) while overtime ran until 22:00.
  static bool inOvertimeWindow(DateTime now, List<dynamic> shifts) {
    final n = now.toUtc();
    for (final s in shifts) {
      if (s is! Map || s['overtimeAllowed'] == false) continue;
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      final otEnd = DateTime.tryParse('${s['overtimeEndAt'] ?? ''}')?.toUtc();
      if (end == null || otEnd == null) continue;
      if (!n.isBefore(end) && n.isBefore(otEnd)) return true;
    }
    return false;
  }

  /// v10.10 (night shifts): the shift running at [now] from /config shifts[] (yesterday … +6 days,
  /// full instants) — the one with start − 12 h ≤ now < end and the earliest end; otherwise the
  /// latest one already started. Used instead of the phone's weekday, which is the next day after
  /// midnight on a night shift.
  static Map<dynamic, dynamic>? runningShift(DateTime now, List<dynamic> shifts) {
    final n = now.toUtc();
    Map<dynamic, dynamic>? best;
    DateTime? bestEnd;
    Map<dynamic, dynamic>? latest;
    DateTime? latestStart;
    for (final s in shifts) {
      if (s is! Map) continue;
      final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (start == null || end == null || !end.isAfter(start)) continue;
      if (!n.isBefore(start.subtract(const Duration(hours: 12))) && n.isBefore(end)) {
        if (bestEnd == null || end.isBefore(bestEnd)) { best = s; bestEnd = end; }
      } else if (!n.isBefore(start) && (latestStart == null || start.isAfter(latestStart))) {
        latest = s; latestStart = start;
      }
    }
    return best ?? latest;
  }

  /// A break window ("HH:MM" local, shifts[].breaks[]) placed inside [shift]: a time earlier than
  /// the shift's start time falls on the next date (02:00 on a 22:00 shift), and the end is after
  /// the start. Null when the shift or the times cannot be read.
  static ({DateTime start, DateTime end})? breakWindow(Map<dynamic, dynamic> shift, Map<dynamic, dynamic> brk) {
    final ss = DateTime.tryParse('${shift['start'] ?? ''}')?.toLocal();
    final bs = _hm('${brk['start'] ?? ''}');
    final be = _hm('${brk['end'] ?? ''}');
    if (ss == null || bs == null || be == null) return null;
    DateTime at(List<int> hm) {
      var d = DateTime(ss.year, ss.month, ss.day, hm[0], hm[1]);
      if (d.isBefore(DateTime(ss.year, ss.month, ss.day, ss.hour, ss.minute))) d = d.add(const Duration(days: 1));
      return d;
    }
    final start = at(bs);
    var end = DateTime(start.year, start.month, start.day, be[0], be[1]);
    if (!end.isAfter(start)) end = end.add(const Duration(days: 1));
    return (start: start, end: end);
  }

  static List<int>? _hm(String t) {
    final p = t.trim().split(':');
    if (p.length < 2) return null;
    final h = int.tryParse(p[0]), m = int.tryParse(p[1].substring(0, p[1].length.clamp(0, 2)));
    if (h == null || m == null || h > 23 || m > 59) return null;
    return [h, m];
  }

  static Future<bool> isOvertimeClockIn(DateTime clockIn) async {
    final cfg = await WfConfig.cached();
    final ot = cfg?['overtime'];
    if (ot is Map && ot['enabled'] == false) return false;
    return afterShiftEnd(clockIn, (cfg?['shifts'] as List?) ?? const []);
  }
}
