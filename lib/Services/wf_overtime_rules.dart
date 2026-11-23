// ═════════════════════════════════════════════════════════════════════════════
// WfOvertimeRules — owner rules (server 16 Oct, 21:00)
//
// 1. Clock-in after the shift end: /config.shifts[] {hasShiftRule, overtimeAllowed,
//    clockIn.afterShiftEnd 'refuse' | 'overtime'}. 'refuse' blocks after that day's end (a night
//    shift ends on the next date); a day without a start (off day / holiday / leave) with 'refuse'
//    blocks all day; hasShiftRule false is never blocked. Judged on the phone, so it works offline.
// 2. Owner rule: every session ends at its shift end; overtime is a new clock-in after it, clocked
//    out after the allowed minutes counted from that clock-in (WfShiftClock.deadline).
// 3. A clock-in sent later from the queue can come back 200 {refused: true, code:
//    'OVERTIME_NOT_ALLOWED', message}: the open local session is closed and the message shown.
// 4. Build 97 (D-186 full, server 1.36.0, §38): a 1.36 /config (generatedAt) accepts a clock-in in the
//    waiting time and refuses OVERTIME_LIMIT_USED at/after the date's overtimeEndAt (WfOvertimeEnd);
//    a 1.35 /config refuses the waiting time offline (OVERTIME_NOT_STARTED). Both: remainingMinutes ≤ 0
//    refuses, and the after-shift policy is skipped when the phone clocked in during that shift.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_overtime_end.dart';
import 'wf_shift_clock.dart';
import 'wf_today.dart';
import 'wf_outbox.dart' show WfNet;
import 'package:connectivity_plus/connectivity_plus.dart' show ConnectivityResult;

class WfClockInRefusal {
  final String why;       // after_shift_end | no_shift_day
  final String message;
  const WfClockInRefusal(this.why, this.message);
}

class WfOvertimeRules {
  WfOvertimeRules._();

  static const String kRefused = 'wf_clockin_refused';      // {attendanceId, message}
  static const String overtimeReason = 'Overtime End - Auto Clockout';
  /// Owner (21 Nov): the company changed the overtime rules during an overtime session. Sent as
  /// overtime_end until the server has overtime_rules_changed (Work-Force Dev, D-186).
  static const String rulesChangedReason = 'Overtime Rules Changed - Auto Clockout';
  static const String serverClosedReason = 'Closed by server - shift end';
  static const String kServerClosed = 'wf_server_closed';   // {sessionId, at}
  static const String noShiftText = 'No shift is assigned to you, so you cannot clock in. Ask HR to assign your shift.';
  static const String notEmployedText =
      'Before your joining date: clock-in opens on the day you join. If that date is wrong, ask HR.';

  /// Pure (prod 31 Oct, server day kind 'not_employed' / refusal NOT_EMPLOYED): a day before the
  /// employee's joining date. Older servers never send either.
  static bool isNotEmployedDay(Map s) {
    final ci = s['clockIn'];
    return '${s['kind'] ?? ''}'.toLowerCase() == 'not_employed' ||
        (ci is Map && '${ci['refuse'] ?? ''}' == 'NOT_EMPLOYED');
  }

  /// Pure: why a clock-in at [now] is refused by the shift rules, or null when it is allowed.
  /// [today] is the company date (yyyy-MM-dd). Old servers without the fields → never blocked.
  /// Build 97: [ownClockIns] = this phone's clock-ins (scenario 1, §38 amendment); [v136] = a 1.36 /config.
  static WfClockInRefusal? clockInRefusal(DateTime now, List<dynamic> shifts, String today,
      {List<DateTime> ownClockIns = const [], bool v136 = false, int? phoneLeft}) {
    final n = now.toUtc();
    // 16 Oct (NO_SHIFT): no shift assigned → no clock-in; an old server (no refuse field) never blocks.
    // Prod 31 Oct (GULHA1 EMP-0005, first day): only TODAY's entry decides — yesterday came first in the
    // list and had no shift before his start date. A shift running now still wins (as the server judges).
    // clockIn.refuse on other days is optional (the server sends it on today's entry only).
    Map? noRuleToday;
    for (final s in shifts) {
      if (s is! Map || '${s['date'] ?? ''}' != today) continue;
      if (s['hasShiftRule'] == false || isNotEmployedDay(s)) noRuleToday = s;
    }
    if (noRuleToday != null && !shifts.any((s) => s is Map && _runsAt(s, n))) {
      if (isNotEmployedDay(noRuleToday)) return const WfClockInRefusal('not_employed', notEmployedText);
      final ci = noRuleToday['clockIn'];
      return ci is Map && '${ci['refuse'] ?? ''}' == 'NO_SHIFT'
          ? const WfClockInRefusal('no_shift_rule', noShiftText)
          : null;
    }
    Map? todayEntry;
    Map? ended;          // the latest shift that already ended (≤ 24 h ago)
    DateTime? endedAt;
    for (final s in shifts) {
      if (s is! Map || s['hasShiftRule'] == false || isNotEmployedDay(s)) continue;   // another day without a shift rule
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
    // D-182 (14 Nov, MOBILE_API §38): the server's own after-shift answer for that shift wins
    final after = s == null
        ? null
        : afterShiftRefusal(s['afterShift'], n, entry: s, ownClockIns: ownClockIns, v136: v136, phoneLeft: phoneLeft);
    if (after != null) return after.allowed ? null : after.refusal;
    // Build 97 (1.36): a weekly off / holiday is also refused at or after its overtime end
    if (v136 && s != null && DateTime.tryParse('${s['start'] ?? ''}') == null && WfOvertimeEnd.pastOvertimeEnd(n, s)) {
      // A16 23 Nov: the overtime time ended (not "used your overtime limit")
      return WfClockInRefusal('after_shift_end', WfOvertimeEnd.endedText(s, n, WfOvertimeEnd.lang()));
    }
    if (s == null || !_refuses(s)) return null;
    if (DateTime.tryParse('${s['start'] ?? ''}') == null) {
      return const WfClockInRefusal('no_shift_day',
          'You have no shift today and overtime is not allowed, so you cannot clock in.');
    }
    return const WfClockInRefusal('after_shift_end',
        'Your shift has ended and overtime is not allowed today, so you cannot clock in.');
  }

  /// Pure (D-182, §38): /config shifts[].afterShift for a clock-in at [n]. null = no block / the
  /// window is over (the older rules decide); allowed = clock-in OK (overtime, approval needed);
  /// otherwise the refusal with the server's message. "Overtime starts at 6:30 PM" stops blocking
  /// at that time, also offline.
  ///
  /// Build 97 (§38, offline order): (1/2) allowed false → the server's code — except
  /// AFTER_SHIFT_NOT_ALLOWED when the phone clocked in during that shift ([entry], [ownClockIns]:
  /// scenario 1 skips the after-shift policy); (3) before overtimeStartsAt → OVERTIME_NOT_STARTED on a
  /// 1.35 /config, accepted on 1.36 ([v136]: the overtime counts from then); (4) remainingMinutes ≤ 0,
  /// or on 1.36 at/after the date's overtimeEndAt → OVERTIME_LIMIT_USED.
  /// Build 97 (A16 23 Nov): [phoneLeft] = the minutes left by the phone's own count (the tile's
  /// "Allowed · N min left", today's overtime on this phone taken off); the smaller of it and
  /// remainingMinutes decides, as for the session's end.
  static ({bool allowed, WfClockInRefusal? refusal})? afterShiftRefusal(Object? block, DateTime n,
      {Map<dynamic, dynamic>? entry, List<DateTime> ownClockIns = const [], bool v136 = false, int? phoneLeft}) {
    if (block is! Map) return null;
    final until = DateTime.tryParse('${block['windowEndsAt'] ?? ''}')?.toUtc();
    if (until != null && !n.toUtc().isBefore(until)) return null;
    final code = '${block['code'] ?? ''}';
    final starts = DateTime.tryParse('${block['overtimeStartsAt'] ?? ''}')?.toUtc();
    if (block['allowed'] != true) {
      final worked = code == 'AFTER_SHIFT_NOT_ALLOWED' && entry != null && workedInShift(entry, ownClockIns);
      if (!worked) {
        if (code == 'OVERTIME_NOT_STARTED' && starts != null && (v136 || !n.toUtc().isBefore(starts))) {
          return (allowed: true, refusal: null);
        }
        final m = '${block['message'] ?? ''}'.trim();
        return (allowed: false, refusal: WfClockInRefusal('after_shift_end', m.isNotEmpty ? m : refusedText(code)));
      }
    }
    if (!v136 && starts != null && n.toUtc().isBefore(starts)) {
      return (allowed: false, refusal: WfClockInRefusal('after_shift_end', WfOvertimeEnd.notStartedText(starts)));
    }
    final rem = block['remainingMinutes'];
    if (v136 && WfOvertimeEnd.pastOvertimeEnd(n, entry)) {
      // A16 23 Nov (with the Production Server): the overtime time ended — it says when, and when the
      // next clock-in opens, instead of "You have used your overtime limit" (5 of 15 min were left)
      return (allowed: false, refusal: WfClockInRefusal('after_shift_end', WfOvertimeEnd.endedText(entry, n, WfOvertimeEnd.lang())));
    }
    // A16 23 Nov (offline): the phone ended an overtime session itself because its own count used the
    // minutes up ("Allowed · 0 min left"), yet /config's older remainingMinutes (15) let the next
    // clock-in through — it would have been clocked out again at once
    if ((rem is num && rem <= 0) || (phoneLeft != null && phoneLeft <= 0)) {
      return (allowed: false, refusal: WfClockInRefusal('after_shift_end', WfOvertimeEnd.limitUsedText(WfOvertimeEnd.lang())));
    }
    return (allowed: true, refusal: null);
  }

  /// Pure (build 97): N of the tile "Allowed · N min left"; null for any other tile.
  static int? leftInTile(String tile) {
    final m = RegExp(r'^Allowed · (\d+) min left$').firstMatch(tile.trim());
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// Pure (§38 amendment, scenario 1): one of [ownClockIns] lies in the shift of [entry]
  /// (start − dayRules.clockIn.minutesBeforeShift … end).
  static bool workedInShift(Map<dynamic, dynamic> entry, List<DateTime> ownClockIns) {
    final start = DateTime.tryParse('${entry['start'] ?? ''}')?.toUtc();
    final end = DateTime.tryParse('${entry['end'] ?? ''}')?.toUtc();
    if (start == null || end == null) return false;
    final dr = entry['dayRules'];
    final ci = dr is Map ? dr['clockIn'] : null;
    final before = ci is Map && ci['minutesBeforeShift'] is num ? (ci['minutesBeforeShift'] as num).toInt() : 0;
    final from = start.subtract(Duration(minutes: before));
    return ownClockIns.any((t) => !t.toUtc().isBefore(from) && t.toUtc().isBefore(end));
  }

  // ── Build 97: this phone's own clock-ins (scenario 1 offline; the first clock-in of a day off) ──
  static const String kOwnClockIns = 'wf_own_clockins';

  /// Keeps [clockIn] (the open session's clock-in) — last 3 days, at most 20.
  static Future<void> noteOwnClockIn(DateTime clockIn) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final iso = clockIn.toUtc().toIso8601String();
      final list = prefs.getStringList(kOwnClockIns) ?? <String>[];
      if (list.contains(iso)) return;
      final keep = keepOwn([...list, iso], DateTime.now());
      await prefs.setStringList(kOwnClockIns, keep);
    } catch (_) {}
  }

  /// Pure: the kept list — within 3 days of [now], the newest 20, oldest first.
  @visibleForTesting
  static List<String> keepOwn(List<String> list, DateTime now) {
    final ok = list.where((s) {
      final t = DateTime.tryParse(s);
      return t != null && now.toUtc().difference(t.toUtc()) <= const Duration(days: 3);
    }).toList()
      ..sort();
    return ok.length > 20 ? ok.sublist(ok.length - 20) : ok;
  }

  static Future<List<DateTime>> ownClockIns() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(kOwnClockIns) ?? const <String>[])
          .map((s) => DateTime.tryParse(s)).whereType<DateTime>().toList();
    } catch (_) {
      return const [];
    }
  }

  /// The earliest own clock-in on the phone date [date] (yyyy-MM-dd); null when none.
  static Future<DateTime?> firstOwnClockIn(String date) async {
    DateTime? first;
    for (final t in await ownClockIns()) {
      if (dayKey(t.toLocal()) != date) continue;
      if (first == null || t.isBefore(first)) first = t;
    }
    return first;
  }

  /// Owner (19 Oct): an overtime clock-in needs today's rules — HR may have turned overtime off or
  /// the minutes may be used up since the phone last heard from the server.
  static const String staleRulesText =
      'Connect to the internet to clock in for overtime. Your phone needs today\'s overtime rules from your company first.';

  /// Pure: is a clock-in at [now] an overtime clock-in? After a shift that ended (≤ 12 h ago) with
  /// none running, or on a day without a shift (off day / holiday) — never during or before a shift.
  static bool isOvertimeClockIn(DateTime now, List<dynamic> shifts, String today) {
    if (WfShiftClock.afterShiftEnd(now, shifts)) return true;
    final n = now.toUtc();
    for (final s in shifts) {
      if (s is! Map) continue;
      final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (start == null || end == null) continue;
      // inside a shift, or early for one starting within 12 h → a normal shift clock-in
      if (n.isBefore(end) && !n.isBefore(start.subtract(const Duration(hours: 12)))) return false;
    }
    for (final s in shifts) {
      if (s is Map && '${s['date']}' == today) return s['start'] == null;   // a day without a shift
    }
    return false;
  }

  /// Pure (owner, 19 Oct): the saved rules are too old for an overtime clock-in when they were not
  /// confirmed by the server today (the company's date, [today] yyyy-MM-dd).
  static bool rulesTooOld(DateTime? fetchedAt, String today) {
    if (fetchedAt == null) return true;
    final l = fetchedAt.toLocal();
    final d = '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
    return d != today;
  }

  static bool _runsAt(Map s, DateTime n) {
    if (s['hasShiftRule'] == false || isNotEmployedDay(s)) return false;
    final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
    final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
    return start != null && end != null && !n.isBefore(start) && n.isBefore(end);
  }

  static bool _refuses(Map s) {
    if (s['hasShiftRule'] == false) return false;
    final ci = s['clockIn'];
    final rule = ci is Map ? '${ci['afterShiftEnd'] ?? ''}' : '';
    if (rule.isNotEmpty) return rule == 'refuse';
    return false;   // field not sent (old server) → never blocked here
  }

  /// Keeps the overtime minutes left from a server `overtime` object (clock-in reply, heartbeat).
  /// [remaining] false while clocked in: a running overtime session keeps the minutes it started with.
  /// Build 97: [openSession] — the object is about the open session (fresh clock-in reply, heartbeat
  /// while clocked in): on a 1.36 server its autoClockOutAt is that session's end (kServerEnd). On 1.36
  /// the minutes kept are the smallest of today / this week / this month (nothing counts past a limit).
  static Future<void> noteServer(Object? overtime, {bool remaining = true, bool openSession = false}) async {
    if (overtime is! Map) return;
    final v136 = WfOvertimeEnd.v136(await WfConfig.cached());
    if (openSession && v136) await noteServerEnd(overtime['autoClockOutAt']);
    if (!remaining) return;
    final rem = v136 ? WfOvertimeEnd.leftOf(overtime) : overtime['remainingTodayMinutes'];
    if (rem is num) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kRemaining, rem.toInt());
      // Audit 23 Oct (F9-01): remember the company day the value belongs to
      await prefs.setString(kRemainingDay, dayKey(await WfToday.companyToday()));
      // 26 Oct (stale-data audit): and when it was heard (the tile compares it with /config's age)
      await prefs.setString(kRemainingAt, DateTime.now().toIso8601String());
    }
  }

  static const String kRemainingAt = 'wf_ot_remaining_at';   // when kRemaining was heard (ISO)

  /// Build 97 (1.36): the server's end of the open session {at, clockIn} (overtime.autoClockOutAt).
  static const String kServerEnd = 'wf_ot_server_end';

  static Future<void> noteServerEnd(Object? autoClockOutAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final at = DateTime.tryParse('${autoClockOutAt ?? ''}');
      final ci = prefs.getString('clockInTime');
      if (at == null || ci == null || !(prefs.getBool('isClockedIn') ?? false)) {
        await prefs.remove(kServerEnd);
        return;
      }
      await prefs.setString(kServerEnd, jsonEncode({'at': at.toUtc().toIso8601String(), 'clockIn': ci}));
    } catch (_) {}
  }

  /// The server's end for the session clocked in at [clockIn] (null = none heard for it).
  static Future<DateTime?> serverEndFor(DateTime clockIn) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(kServerEnd);
      if (s == null) return null;
      final j = jsonDecode(s) as Map;
      final ci = DateTime.tryParse('${j['clockIn'] ?? ''}');
      if (ci == null || ci.difference(clockIn).inSeconds.abs() > 2) return null;
      return DateTime.tryParse('${j['at'] ?? ''}')?.toUtc();
    } catch (_) {
      return null;
    }
  }

  /// Build 97 (1.36): the minutes an overtime session on [entry]'s date may still use — the kept
  /// server figure, else /config's overtimeNow, else the day's afterShift.remainingMinutes — never more
  /// than the day's maximum minus the overtime this phone already worked that day.
  static Future<int?> minutesLeft136(Map<String, dynamic>? cfg, Map<dynamic, dynamic> entry) async {
    final as = entry['afterShift'];
    final r = WfOvertimeEnd.rulesOf(entry);
    final fromServer = await keptRemaining() ?? WfOvertimeEnd.leftOf(cfg?['overtimeNow']) ??
        (as is Map && as['remainingMinutes'] is num ? (as['remainingMinutes'] as num).toInt() : null);
    final max = r?['maxMinutesPerDay'];
    return allowedMinutes(fromServer, max is num ? max.toInt() : null, await usedToday());
  }

  /// 26 Oct (stale-data audit): when the kept minutes were heard (null = before this fix / none).
  static Future<DateTime?> keptRemainingAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return DateTime.tryParse(prefs.getString(kRemainingAt) ?? '');
    } catch (_) {
      return null;
    }
  }

  /// 26 Oct (stale-data audit): pure — /config's overtimeNow may be shown instead of the kept
  /// heartbeat minutes only when /config was fetched on the company day [today] AND after the kept
  /// value was heard (the heartbeat is fresher than a /config kept from the morning).
  static bool cfgOvertimeNowFresh(DateTime? cfgFetchedAt, DateTime? keptAt, String today) {
    if (cfgFetchedAt == null || rulesTooOld(cfgFetchedAt, today)) return false;
    return keptAt == null || cfgFetchedAt.isAfter(keptAt);
  }

  static const String kRemaining = 'wf_ot_remaining_min';   // from the server's latest `overtime`
  static const String kRemainingDay = 'wf_ot_remaining_day'; // company day (yyyy-MM-dd) of kRemaining

  static String dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Audit 23 Oct (F9-01): pure — the kept minutes count only on the day they were kept
  /// (a value without a day is from before this fix: not trusted).
  static int? keptForToday(int? kept, String? keptDay, String today) =>
      (kept != null && keptDay == today) ? kept : null;

  /// The kept minutes left, or null when they are from another company day.
  static Future<int?> keptRemaining() async {
    final prefs = await SharedPreferences.getInstance();
    return keptForToday(prefs.getInt(kRemaining), prefs.getString(kRemainingDay),
        dayKey(await WfToday.companyToday()));
  }

  /// The overtime minutes a session clocked in at [clockIn] may last (owner rule 16 Oct: counted
  /// from the overtime clock-in). Null = not an overtime session / overtime not allowed.
  static Future<int?> minutesFor(DateTime clockIn, Map<String, dynamic>? cfg) async {
    final shifts = (cfg?['shifts'] as List?) ?? const [];
    if (!WfShiftClock.afterShiftEnd(clockIn, shifts)) return null;
    final ot = cfg?['overtime'];
    if (ot is Map && ot['enabled'] == false) return null;
    final kept = await keptRemaining();   // Audit 23 Oct (F9-01): yesterday's value is ignored
    final now = cfg?['overtimeNow'];
    final n = kept ?? (now is Map ? now['remainingTodayMinutes'] : null) ?? (ot is Map ? ot['dailyCapMinutes'] : null);
    final cap = ot is Map ? ot['dailyCapMinutes'] : null;
    final m = allowedMinutes(n is num ? n.toInt() : null, cap is num ? cap.toInt() : null, await usedToday());
    return m != null && m > 0 ? m : null;
  }

  /// Pure (E2E 21 Nov): minutes an overtime session may last — the server's / kept figure, but never
  /// more than the day's cap minus the overtime this phone already worked today (raw minutes).
  @visibleForTesting
  static int? allowedMinutes(int? serverOrKept, int? cap, int usedToday) {
    final fromCap = cap == null ? null : cap - usedToday;
    if (serverOrKept == null) return fromCap;
    if (fromCap == null) return serverOrKept;
    return serverOrKept < fromCap ? serverOrKept : fromCap;
  }

  /// Pure (E2E 21 Nov): the tile "Allowed · N min left" with N capped by the day's cap minus
  /// [used]; other texts unchanged.
  static String tileWithUsed(String text, Map<String, dynamic>? cfg, int used) {
    final m = RegExp(r'^Allowed · (\d+) min left$').firstMatch(text);
    final ot = cfg?['overtime'];
    final cap = ot is Map ? ot['dailyCapMinutes'] : null;
    if (m == null || cap is! num || used <= 0) return text;
    final left = allowedMinutes(int.parse(m.group(1)!), cap.toInt(), used) ?? 0;
    return left > 0 ? 'Allowed · $left min left' : 'Allowed · 0 min left';
  }

  /// Pure (build 99, iPhone test 23 Nov): the off-duty tile "Allowed · N min left" never says more than
  /// the minutes left until the overtime window ends ([windowEnd] = /config shifts[].overtimeEndAt).
  /// At 20:31 it said "195 min left" (the day's 240 − 45 used) while overtime ended at 22:00, 89 min
  /// away. Other texts, an unknown end, or a window already over stay as they are ("Ended …" shows then).
  static String capToWindow(String text, DateTime now, DateTime? windowEnd) {
    final m = RegExp(r'^Allowed · (\d+) min left$').firstMatch(text);
    if (m == null || windowEnd == null || !now.isBefore(windowEnd)) return text;
    final toEnd = windowEnd.difference(now).inMinutes;
    return toEnd < int.parse(m.group(1)!) ? 'Allowed · $toEnd min left' : text;
  }

  static const String kUsedToday = 'wf_ot_used_today_min';
  static const String kUsedDay = 'wf_ot_used_today_day';

  /// E2E 21 Nov: overtime minutes worked today on this phone (0 on another company day).
  static Future<int> usedToday() async {
    final prefs = await SharedPreferences.getInstance();
    return keptForToday(prefs.getInt(kUsedToday), prefs.getString(kUsedDay), dayKey(await WfToday.companyToday())) ?? 0;
  }

  /// E2E 21 Nov: adds [minutes] of a finished overtime session that started at [start].
  static Future<void> addUsedToday(int minutes, DateTime start) async {
    final prefs = await SharedPreferences.getInstance();
    final today = dayKey(await WfToday.companyToday());
    final before = keptForToday(prefs.getInt(kUsedToday), prefs.getString(kUsedDay), today) ?? 0;
    await prefs.setInt(kUsedToday, before + minutes);
    await prefs.setString(kUsedDay, today);
  }

  /// Pure: the Home card's "Overtime" tile for today, from the server's truth: /config shifts[]
  /// today's entry ([today], yyyy-MM-dd) `overtimeAllowed` and `clockIn.afterShiftEnd`, with
  /// `overtime.enabled` as the company switch and `overtimeNow.remainingTodayMinutes` (else
  /// [keptRemaining], the server's latest value kept in prefs) for the minutes left.
  /// "Allowed · N min left" | "Allowed" | "Not allowed" | null when unknown (the tile shows "—").
  /// 26 Oct (stale-data audit): [cfgNowFresh] false → the kept (date-checked) minutes win over
  /// overtimeNow ([cfgOvertimeNowFresh]); null keeps the old order (overtimeNow first).
  /// Build 97: [ownClockIns] — after a clock-in during the shift the after-shift policy no longer
  /// refuses (scenario 1), also before /config is read again.
  static String? overtimeTileText(Map<String, dynamic>? cfg, String today,
      {int? keptRemaining, bool? cfgNowFresh, List<DateTime> ownClockIns = const []}) {
    if (cfg == null) return null;
    final ot = cfg['overtime'];
    if (ot is Map && ot['enabled'] == false) return 'Not allowed';
    Map? entry;
    for (final s in (cfg['shifts'] as List? ?? const [])) {
      if (s is Map && '${s['date'] ?? ''}' == today) { entry = s; break; }
    }
    if (entry == null) return null;
    // D-182 (§38, Pixel 14 Nov): the tile said "Allowed · 240 min left" while afterShift refused the
    // clock-in. A refusal for good (not allowed / limit used) wins over the older fields.
    final as = entry['afterShift'];
    if (as is Map && as['allowed'] == false &&
        ((as['code'] == 'AFTER_SHIFT_NOT_ALLOWED' && !workedInShift(entry, ownClockIns)) || as['code'] == 'OVERTIME_LIMIT_USED')) {
      return 'Not allowed';
    }
    final ci = entry['clockIn'];
    final rule = ci is Map ? '${ci['afterShiftEnd'] ?? ''}' : '';
    final allowed = entry['overtimeAllowed'];
    if (allowed == false || rule == 'refuse') return 'Not allowed';
    if (allowed != true && rule != 'overtime') return null;
    final now = cfg['overtimeNow'];
    // build 97 (1.36): nothing counts past the day / week / month limit → the smallest of them
    final fromCfg = WfOvertimeEnd.v136(cfg) ? WfOvertimeEnd.leftOf(now) : (now is Map ? now['remainingTodayMinutes'] : null);
    final n = cfgNowFresh == false ? keptRemaining : (fromCfg ?? keptRemaining);
    if (n is! num) return 'Allowed';
    return 'Allowed · ${n.toInt().clamp(0, 1 << 30)} min left';
  }

  /// Pure: the refusal in a 200 reply to a clock-in sent later (null = accepted).
  /// Phase 0 (17 Oct audit): with no message the reason comes from the code — it said "overtime is
  /// not allowed" for every refusal (§30.9: also time zone, selfie, place, geofence).
  /// Pure: a refused clock-in in plain words (Work-Force 17 Oct: location codes added).
  static String refusedText(String code) => switch (code) {
        'OVERTIME_NOT_ALLOWED' => 'The server did not accept this clock-in: overtime is not allowed.',
        // D-182 (§38): the server sends its own message; these are only for a reply without one
        'AFTER_SHIFT_NOT_ALLOWED' => 'Clock-in after shift end is not allowed for you. Please contact your admin.',
        'OVERTIME_NOT_STARTED' => 'Your overtime has not started yet. Please try again later.',
        'OVERTIME_LIMIT_USED' => 'You have used your overtime limit for this shift. Please contact your admin.',
        'NO_SHIFT' => noShiftText,
        'NOT_EMPLOYED' => notEmployedText,
        'LOCATION_REQUIRED' => 'Not accepted: your location could not be found when you clocked in. Turn on location and try again.',
        'WEAK_GPS' => 'Not accepted: the GPS signal was too weak. Move to open sky and try again.',
        'LOCATION_INACTIVE' => 'Not accepted: this work site is no longer active. Ask HR which site to use.',
        '' => 'The server did not accept this clock-in.',
        _ => 'The server did not accept this clock-in ($code).',
      };

  /// Pure (E2E 21 Nov): the refusal was for a weak GPS fix (code, receipt code or geo.reason).
  static bool weakGpsRefusal(Map<dynamic, dynamic> j) {
    final geo = j['geo'];
    final rc = j['receipt'];
    return j['code'] == 'WEAK_GPS' || (geo is Map && geo['reason'] == 'WEAK_GPS') ||
        (rc is Map && (rc['code'] == 'WEAK_GPS' || rc['reason'] == 'WEAK_GPS'));
  }

  static String? refusedMessage(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['refused'] == true) {
        // E2E 21 Nov: a geofence refusal for a weak fix (geo.reason WEAK_GPS) was shown with the
        // server's "outside your allowed location" — the employee was inside; the fix was weak
        if (weakGpsRefusal(j)) return refusedText('WEAK_GPS');
        final m = '${j['message'] ?? ''}'.trim();
        if (m.isNotEmpty) return m;
        return refusedText('${j['code'] ?? ''}'.trim());
      }
    } catch (_) {}
    return null;
  }

  /// D-182 (§38): the clock-in reply's afterShift note ("Overtime session — paid only after
  /// approval."), shown once by Home.
  static final ValueNotifier<String?> afterShiftNote = ValueNotifier(null);
  static const String afterShiftDefault = 'Overtime session — paid only after approval.';

  /// Pure: the note to show for a clock-in reply (null = not an after-shift overtime clock-in).
  /// Build 97 (§38): 1.36 sends noteCode / waiting / minimumMinutes — the lines in the employee's language.
  static String? afterShiftNoteOf(Object? reply) {
    if (reply is! Map) return null;
    return WfOvertimeEnd.replyNote(reply['afterShift'], WfOvertimeEnd.lang());
  }

  static DateTime? _serverNoteAt, _localNoteAt;

  /// Build 97: the phone has no network at all right now (a failed check = it may have one).
  static Future<bool> _noNetwork() async {
    try {
      final r = await WfNet.check().timeout(const Duration(seconds: 2));
      return r.isEmpty || r.every((x) => x == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  /// A fresh clock-in reply's note — not when the phone already said it for this clock-in.
  static void showServerNote(String note) {
    final now = DateTime.now();
    _serverNoteAt = now;
    final l = _localNoteAt;
    if (l != null && now.difference(l) < const Duration(minutes: 2)) return;
    afterShiftNote.value = note;
  }

  /// Build 97 (1.36, offline / slow): an overtime clock-in after the shift end the server has not
  /// answered within [wait] gets its note from the day's rules (session, "counts from", minimum).
  static Future<void> localNoteLater(DateTime clockIn, {Duration wait = const Duration(seconds: 30)}) async {
    try {
      final cfg = await WfConfig.cached();
      if (!WfOvertimeEnd.v136(cfg)) return;
      final entry = WfOvertimeEnd.entryFor(clockIn, (cfg?['shifts'] as List?) ?? const [], dayKey(clockIn.toLocal()));
      if (entry == null || DateTime.tryParse('${entry['start'] ?? ''}') == null) return;   // after a shift only
      final text = WfOvertimeEnd.localNote(clockIn, entry, WfOvertimeEnd.lang());
      if (text == null) return;
      // Build 97 (A16 23 Nov): with no network at all no reply can come — the note showed 31 s
      // after an offline clock-in; now at once
      await Future.delayed(await _noNetwork() ? Duration.zero : wait);
      final s = _serverNoteAt;
      if (s != null && !s.isBefore(clockIn.subtract(const Duration(seconds: 5)))) return;
      _localNoteAt = DateTime.now();
      afterShiftNote.value = text;
    } catch (_) {}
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
