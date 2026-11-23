// ═══════════════════════════════════════════════════════════════════════════
// wf_today.dart — Contract (15 Oct): "today" comes from the server.
//
//   "Today" = heartbeat serverTime (+ time since it was received) in /config company.timezone.
//   GET /me/shift (ETag/304) → week[7]{date, kind, start, end, spansMidnight, today, holiday, leave…}
//   GET /me/day/:date        → day totals + clockSessions[]
//   GET /attendance/status?clientRefs=a,b (1–50) → per ref {clientRef, stored, accepted, counted,
//                                                    flags[], refusedBy[], message}
//
// The phone's own clock and weekday are only the fallback (no heartbeat yet / offline).
// ═══════════════════════════════════════════════════════════════════════════
import '../Repositories/attendance_repository.dart';
import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../Database/db_helper.dart';
import 'wf_api.dart';
import 'wf_worked_today.dart';

class WfToday {
  WfToday._();

  static const String kShift = 'wf_me_shift';
  static const String kShiftEtag = 'wf_me_shift_etag';

  /// The last company day worked out (for code that cannot wait); null before the first call.
  static DateTime? lastCompanyToday;

  // ── pure helpers ──────────────────────────────────────────────────────────

  static String dayKey(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  /// Contract (15 Oct): server time now = last heartbeat serverTime + phone time elapsed since it
  /// was received. Null (→ phone time) without one, when the phone clock went backwards since,
  /// or when the reading is older than [maxAge].
  static DateTime? serverNowFrom(String? serverTime, String? receivedAt, DateTime phoneNow,
      {Duration maxAge = const Duration(hours: 36)}) {
    final st = DateTime.tryParse(serverTime ?? '');
    final rx = DateTime.tryParse(receivedAt ?? '');
    if (st == null || rx == null) return null;
    final gone = phoneNow.difference(rx);
    if (gone.isNegative || gone > maxAge) return null;
    return st.toUtc().add(gone);
  }

  /// Contract (15 Oct): today's entry of GET /me/shift week[] — date == [todayKey], else today:true.
  /// Phase 1 (17 Oct, A32 test): the DATE wins. The kept copy is reused with its ETag (304) for the
  /// whole week, so its `today:true` stays on the day it was fetched — on 17 Oct the card showed
  /// 16 Oct's 12:15 end ("Done, shift over" at 11:47) and the automatic clock-out could follow it.
  /// 26 Oct (stale-data audit): the `today:true` flag is used only by a week without dates (an old
  /// reply); a dated week that does not hold [todayKey] is an old copy → null (no shift known), never
  /// the day it was fetched on.
  static Map<String, dynamic>? todayEntry(Map<dynamic, dynamic>? shift, String todayKey) {
    final week = shift?['week'];
    if (week is! List) return null;
    Map<String, dynamic>? flagged;
    var dated = false;
    for (final e in week) {
      if (e is! Map) continue;
      if ('${e['date']}' == todayKey) return Map<String, dynamic>.from(e);
      if (DateTime.tryParse('${e['date'] ?? ''}') != null) dated = true;
      if (e['today'] == true) flagged ??= Map<String, dynamic>.from(e);
    }
    return dated ? null : flagged;
  }

  /// Today's entry, except while yesterday's night shift (spansMidnight) is still running at [now].
  static Map<String, dynamic>? currentEntry(Map<dynamic, dynamic>? shift, String todayKey, DateTime now) {
    final t = todayEntry(shift, todayKey);
    final week = shift?['week'];
    final d = DateTime.tryParse(todayKey);
    if (week is List && d != null) {
      final y = dayKey(DateTime(d.year, d.month, d.day - 1));
      for (final e in week) {
        if (e is Map && '${e['date']}' == y && e['spansMidnight'] == true) {
          final w = entryTimes(e);
          if (w != null && now.isBefore(w.end) && !now.isBefore(w.start)) return Map<String, dynamic>.from(e);
        }
      }
    }
    return t;
  }

  /// Whether the entry is a working shift (not a day off, holiday or full-day leave).
  static bool isWorking(Map<dynamic, dynamic> e) {
    final kind = '${e['kind'] ?? 'workday'}'.toLowerCase();
    if (kind != 'workday' && kind != 'work') return false;
    if (e['holiday'] == true || (e['holiday'] is Map)) return false;
    final leave = e['leave'];
    if (leave is Map) {
      final part = '${leave['part'] ?? 'full'}'.toLowerCase();
      if (part == 'full' || part == 'day' || part == 'full_day') return false;
    }
    return true;
  }

  /// Start / end of the entry as instants (local DateTimes). start/end may be full ISO instants or
  /// "HH:mm" on the entry's date (end on the next day for spansMidnight or end ≤ start).
  static ({DateTime start, DateTime end})? entryTimes(Map<dynamic, dynamic> e) {
    if (!isWorking(e)) return null;
    final s = '${e['start'] ?? ''}', en = '${e['end'] ?? ''}';
    final si = s.contains('T') ? DateTime.tryParse(s)?.toLocal() : null;
    final ei = en.contains('T') ? DateTime.tryParse(en)?.toLocal() : null;
    if (si != null && ei != null && ei.isAfter(si)) return (start: si, end: ei);
    final d = DateTime.tryParse('${e['date'] ?? ''}');
    final hs = _hm(s), he = _hm(en);
    if (d == null || hs == null || he == null) return null;
    final start = DateTime(d.year, d.month, d.day, hs[0], hs[1]);
    var end = DateTime(d.year, d.month, d.day, he[0], he[1]);
    if (e['spansMidnight'] == true || !end.isAfter(start)) end = end.add(const Duration(days: 1));
    return (start: start, end: end);
  }

  static List<int>? _hm(String t) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(t.trim());
    if (m == null) return null;
    final h = int.parse(m.group(1)!), mi = int.parse(m.group(2)!);
    return h > 23 || mi > 59 ? null : [h, mi];
  }

  /// Contract (15 Oct): seconds worked today from GET /me/day — the server's workedMinutes plus
  /// the open session's time since the reply was fetched — and the session count.
  static ({int seconds, int sessions}) workedFromDay(Map<dynamic, dynamic> day, DateTime fetchedAt, DateTime now) {
    final sessions = (day['clockSessions'] as List?)?.whereType<Map>().toList() ?? const <Map>[];
    int? n(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    // Pixel retest (15 Oct): the day-level workedMinutes read 1 while the sessions held ~7 h — the
    // sessions are the source (an open session's workedMinutes runs to the time of the reply)
    final total = day['totals'] is Map ? day['totals'] as Map : day;
    final fromSessions = sessions.fold<int>(0, (a, s) => a + (n(s['workedMinutes']) ?? 0));
    // Work-Force: while a session is open the day row has no total yet → sum the sessions; once the
    // day is closed the server's total applies the shift rules (unpaid breaks, gaps) and wins
    final open = sessions.any((s) => s['open'] == true);
    final dayTotal = n(total['workedMinutes']);
    var minutes = open || dayTotal == null ? (sessions.isNotEmpty ? fromSessions : (dayTotal ?? 0)) : dayTotal;
    var sec = minutes * 60;
    if (sessions.any((s) => s['open'] == true)) {
      final gone = now.difference(fetchedAt).inSeconds;
      if (gone > 0) sec += gone;
    }
    return (seconds: sec, sessions: sessions.length);
  }

  /// Contract (15 Oct): "Clocked out automatically at 2:15 PM (Shift end)" from the LATEST clock-out
  /// of the day, only when that clock-out was automatic. Owner (10 Nov, Pixel): an earlier automatic
  /// clock-out is never shown after a later clock-out by the employee.
  static String? autoOutFromDay(Map<dynamic, dynamic> day, String Function(DateTime) hm) {
    final sessions = (day['clockSessions'] as List?)?.whereType<Map>().toList() ?? const <Map>[];
    for (final s in sessions.reversed) {
      final out = s['out'];
      if (out is! Map) continue;
      final reason = out['reason']?.toString();
      if (reason == null || reason == 'user') return null;
      String? when;
      final local = out['local']?.toString();
      if (local != null && local.trim().isNotEmpty) {
        final p = DateTime.tryParse(local);
        // E2E 21 Nov: a bare "16:10" was shown as is, next to "04:10 PM" everywhere else
        final hhmm = RegExp(r'^(\d{1,2}):(\d{2})(:\d{2})?$').firstMatch(local.trim());
        when = p != null
            ? hm(p.isUtc ? p.toLocal() : p)
            : hhmm != null
                ? hm(DateTime(2000, 1, 1, int.parse(hhmm.group(1)!), int.parse(hhmm.group(2)!)))
                : local.trim();
      } else {
        final at = DateTime.tryParse('${out['at'] ?? ''}');
        if (at != null) when = hm(at.toLocal());
      }
      if (when == null) continue;
      // short words — the server's reasonLabel is a whole sentence ("Clocked out automatically at …")
      // 13 Nov (iPhone 92 test): the session was closed by the employee's own choice after signing
      // in again (reinstall / another phone) — not automatic, and no data was necessarily cleared.
      if (reason == 'app_data_cleared') return 'Clocked out at $when (closed when you signed in again)';
      if (reason == 'signed_in_elsewhere') return 'Clocked out at $when (you signed in on another phone)';
      final label = autoOutReasonWords(reason);
      return 'Clocked out automatically at $when ($label)';
    }
    return null;
  }

  /// Pure (phone test 10 Nov, Samsung offline): the home line when the phone's own automatic
  /// clock-out ([localRaw] = wf_last_auto_out {atMs, reason}) is newer than the latest clock-out in
  /// [day] (e.g. a kept server copy from before going offline) — the phone's line wins; otherwise
  /// the server's [autoOutFromDay].
  static String? autoOutLatest(Map<dynamic, dynamic>? day, String? localRaw, DateTime now,
      String Function(DateTime) hm) {
    final server = day == null ? null : autoOutFromDay(day, hm);
    DateTime? local;
    try {
      final m = jsonDecode(localRaw ?? '') as Map;
      local = DateTime.fromMillisecondsSinceEpoch((m['atMs'] as num).toInt());
    } catch (_) {}
    if (local == null || local.year != now.year || local.month != now.month || local.day != now.day) {
      return server;
    }
    DateTime? serverLast;
    final sessions = (day?['clockSessions'] as List?)?.whereType<Map>() ?? const <Map>[];
    for (final s in sessions) {
      final out = s['out'];
      if (out is! Map) continue;
      final at = DateTime.tryParse('${out['at'] ?? ''}');
      if (at != null && (serverLast == null || at.isAfter(serverLast))) serverLast = at;
    }
    // 5 s slack: the server keeps the phone's own instant, so the same clock-out is never "newer"
    if (serverLast != null && !local.isAfter(serverLast.add(const Duration(seconds: 5)))) return server;
    return WfWorkedToday.autoOutLine(localRaw, now, hm) ?? server;
  }

  /// Pure: the reason code in a few words for the home line.
  static String autoOutReasonWords(String reason) => switch (reason) {
        'shift_end' => 'shift end',
        'overtime_end' => 'overtime ended',
        'shift_end_server' => 'closed by server',
        'location_off' => 'user turned location off',   // owner 5 Nov
        'permission_revoked' => 'location permission removed',
        'auto_time_off' => 'automatic time turned off',
        'midnight' => 'end of day',
        'stale_session' => 'session left open',
        'admin' || 'admin_signout' => 'by an administrator',
        'app_data_cleared' => 'closed when you signed in again',
        'signed_in_elsewhere' => 'you signed in on another phone',
        _ => reason.replaceAll('_', ' '),
      };

  /// Contract (15 Oct): the /attendance/status reply as a list of per-ref maps (list, {items}, or
  /// a map keyed by clientRef).
  static List<Map<String, dynamic>> statusItems(dynamic j) {
    dynamic l = j;
    if (l is Map && l['items'] is List) l = l['items'];
    if (l is Map && l['refs'] is List) l = l['refs'];
    if (l is List) return [for (final e in l) if (e is Map) Map<String, dynamic>.from(e)];
    if (l is Map) {
      return [
        for (final e in l.entries)
          if (e.value is Map) {'clientRef': '${e.key}', ...Map<String, dynamic>.from(e.value as Map)}
      ];
    }
    return const [];
  }

  /// Pure: "Accepted" / "Refused (reason)" / "Not received yet", plus the flags in plain words.
  static String verdict(Map<dynamic, dynamic>? s) {
    if (s == null || s['stored'] != true) return 'Not received yet';
    final flags = (s['flags'] as List?)?.map((f) => flagWords('$f')).toList() ?? const [];
    final tail = flags.isEmpty ? '' : ' · ${flags.join(', ')}';
    if (s['accepted'] == false || ((s['refusedBy'] as List?)?.isNotEmpty ?? false)) {
      final why = [
        ...?(s['refusedBy'] as List?)?.map((e) => '$e'.replaceAll('_', ' ')),
        if ((s['message']?.toString() ?? '').isNotEmpty) s['message'].toString(),
      ].join('; ');
      return 'Refused${why.isEmpty ? '' : ' ($why)'}$tail';
    }
    return 'Accepted$tail';
  }

  static String flagWords(String f) => switch (f) {
        'selfie_missing' => 'selfie missing',
        'selfie_sent_later' => 'selfie sent later',
        'outside_fence' => 'outside the area',
        'mock_location' => 'fake location',
        'offline' => 'made offline',
        'corrected' => 'corrected',
        'chain_broken' => 'record chain broken',
        'clock_tamper' => 'phone clock changed',
        'place_not_picked' => 'place not picked',
        _ => f.replaceAll('_', ' '),
      };

  // ── the clock ─────────────────────────────────────────────────────────────

  static bool _tzReady = false;

  static Future<tz.Location?> _zone() async {
    try {
      final zone = ((await WfConfig.cached())?['company'] as Map?)?['timezone']?.toString();
      if (zone == null || zone.isEmpty) return null;
      if (!_tzReady) {
        tz_data.initializeTimeZones();
        _tzReady = true;
      }
      return tz.getLocation(zone);
    } catch (_) {
      return null;
    }
  }

  /// Contract (15 Oct): the current instant by the server's clock, as the company's wall time
  /// (a TZDateTime in company.timezone; the phone's local time without a /config zone).
  static Future<DateTime> companyNow() async {
    DateTime instant = DateTime.now();
    try {
      final p = await SharedPreferences.getInstance();
      instant = serverNowFrom(p.getString(WfApi.kLastServerTime), p.getString(WfApi.kLastHeartbeat), DateTime.now()) ??
          instant;
    } catch (_) {}
    final loc = await _zone();
    return loc == null ? instant.toLocal() : tz.TZDateTime.from(instant, loc);
  }

  /// Contract (15 Oct): the company's date today (midnight, no time).
  static Future<DateTime> companyToday() async {
    final n = await companyNow();
    return lastCompanyToday = DateTime(n.year, n.month, n.day);
  }

  // ── GET /me/shift ─────────────────────────────────────────────────────────

  static Map<String, dynamic>? _shift;
  static String? _shiftEtag;   // 26 Oct: the ETag of the week in [_shift]

  /// 26 Oct (stale-data audit): whether the last [shift] call heard the server (200 or 304) — a
  /// null "today" is then the server's answer (no shift today), not a missing copy.
  static bool lastShiftFetchOk = false;

  /// 26 Oct (stale-data audit): forgets what is held in memory (sign-out; WfApi.resetMemory).
  static void reset() {
    _shift = null;
    _shiftEtag = null;
    lastCompanyToday = null;
    lastShiftFetchOk = false;
  }

  /// Contract (15 Oct): GET /me/shift with If-None-Match; the cached copy on 304 / offline.
  static Future<Map<String, dynamic>?> shift({bool refresh = true}) async {
    final prefs = await SharedPreferences.getInstance();
    // 26 Oct (Pixel test, roster 18:30): the shift service (another isolate) saved the new week and
    // its ETag; this isolate then sent that ETag with its OLD week in memory, got 304 and kept
    // showing 18:00. The memory copy is used only while it is the copy of the saved ETag.
    try { await prefs.reload(); } catch (_) {}
    final savedEtag = prefs.getString(kShiftEtag);
    if (_shift == null || _shiftEtag != savedEtag) {
      try {
        final raw = prefs.getString(kShift);
        if (raw != null && raw.isNotEmpty) {
          _shift = Map<String, dynamic>.from(jsonDecode(raw) as Map);
          _shiftEtag = savedEtag;
        }
      } catch (_) {}
    }
    if (!refresh) return _shift;
    var ok = false;
    try {
      final etag = _shiftEtag;
      final r = await WfApi.get('/me/shift',
              extra: (_shift != null && etag != null && etag.isNotEmpty) ? {'If-None-Match': etag} : null)
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 304 && _shift != null) ok = true;
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body);
        if (j is Map) {
          _shift = Map<String, dynamic>.from(j);
          await prefs.setString(kShift, jsonEncode(_shift));
          final e = r.headers['etag'];
          if (e != null) await prefs.setString(kShiftEtag, e);
          _shiftEtag = e;
          ok = true;
        }
      }
    } catch (_) {}
    lastShiftFetchOk = ok;
    return _shift;
  }

  /// Today's entry of /me/shift (null = no copy yet / not in the week).
  static Future<Map<String, dynamic>?> todayShift({bool refresh = true}) async {
    final s = await shift(refresh: refresh);
    if (s == null) return null;
    return currentEntry(s, dayKey(await companyToday()), DateTime.now());
  }

  // ── GET /me/day/<today> ───────────────────────────────────────────────────

  /// Contract (15 Oct): today's day from the server with the moment it was fetched; null offline.
  static Future<({Map<String, dynamic> day, DateTime fetchedAt})?> today() async {
    try {
      final date = await companyToday();
      final d = await WfSelf.attendanceDay(date).timeout(const Duration(seconds: 15));
      // Audit 23 Oct (F10-02): an old kept copy (offline) keeps the time it was fetched, not now
      final cachedAt = cachedAtOf(d);
      if (cachedAt != null) return (day: d, fetchedAt: cachedAt);
      final at = DateTime.now();
      // 21 Oct: kept so Home can show today's sessions offline / after a restart
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(kDayCache, jsonEncode({'date': dayKey(date), 'at': at.toIso8601String(), 'day': d}));
      } catch (_) {}
      return (day: d, fetchedAt: at);
    } catch (_) {
      return null;
    }
  }

  static const String kDayCache = 'wf_me_day_today';

  /// Pure (Audit 23 Oct, F10-02): the local time a served-from-cache body was made; null = fresh.
  static DateTime? cachedAtOf(Map? d) {
    if (d == null || d['_cached'] != true) return null;
    return (DateTime.tryParse('${d['_cachedAt']}') ?? DateTime.fromMillisecondsSinceEpoch(0)).toLocal();
  }

  /// 21 Oct: the last /me/day reply kept on the phone, only when it is for today's company date.
  static Future<({Map<String, dynamic> day, DateTime fetchedAt})?> cachedToday() async {
    try {
      final p = await SharedPreferences.getInstance();
      final m = jsonDecode(p.getString(kDayCache) ?? '');
      if (m is! Map || m['date'] != dayKey(await companyToday()) || m['day'] is! Map) return null;
      return (day: Map<String, dynamic>.from(m['day'] as Map), fetchedAt: DateTime.parse('${m['at']}'));
    } catch (_) {
      return null;
    }
  }

  // ── GET /attendance/status ────────────────────────────────────────────────

  /// The phone's recent clock-ins / clock-outs with their clientRefs (newest first, ≤ [limit] each).
  static Future<List<({String kind, String at, String ref})>> recentPunches({int limit = 5}) async {
    final out = <({String kind, String at, String ref})>[];
    try {
      await WfIds.ensure();
      await WfApi.loadRefV2();
      final db = await DBHelper().database;
      final ins = await db.query(DBHelper.attendanceTable,
          columns: ['attendance_in_id', 'attendance_in_date', 'attendance_in_time'], orderBy: 'rowid DESC', limit: limit);
      for (final r in ins) {
        final id = '${r['attendance_in_id'] ?? ''}';
        if (id.isEmpty) continue;
        out.add((
          kind: 'Clock-in',
          at: '${r['attendance_in_date'] ?? ''} ${r['attendance_in_time'] ?? ''}'.trim(),
          ref: WfApi.ref(WfApi.clockInSeed(id, AttendanceRepository.sentDate(r['attendance_in_date']), r['attendance_in_time'])),
        ));
      }
      final outs = await db.query(DBHelper.attendanceOutTable,
          columns: ['attendance_out_id', 'attendance_out_date', 'attendance_out_time'], orderBy: 'rowid DESC', limit: limit);
      for (final r in outs) {
        final id = '${r['attendance_out_id'] ?? ''}';
        if (id.isEmpty) continue;
        out.add((
          kind: 'Clock-out',
          at: '${r['attendance_out_date'] ?? ''} ${r['attendance_out_time'] ?? ''}'.trim(),
          ref: WfApi.ref('out|$id|${r['attendance_out_date']}|${r['attendance_out_time']}'),
        ));
      }
    } catch (_) {}
    return out;
  }

  /// Contract (15 Oct): verdicts for [refs] (≤ 50) keyed by clientRef; null when the server
  /// could not be asked.
  static Future<Map<String, Map<String, dynamic>>?> status(List<String> refs) async {
    if (refs.isEmpty) return const {};
    try {
      final q = refs.take(50).map(Uri.encodeQueryComponent).join(',');
      final r = await WfApi.get('/attendance/status?clientRefs=$q').timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      return {for (final s in statusItems(jsonDecode(r.body))) '${s['clientRef']}': s};
    } catch (_) {
      return null;
    }
  }
}
