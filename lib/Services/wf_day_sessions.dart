// ═══════════════════════════════════════════════════════════════════════════
// wf_day_sessions.dart — owner (15 Oct): the employee's own day, session by session.
//
//   GET /me/day/:date → clockSessions[] { id, open, in:{at, local, source, location, inside,
//     offline, sentAt}, out:{…, reason, reasonLabel}|null, breaks[{start,end,minutes}],
//     breakMinutes, workedMinutes, overtime }
//
// A three-session day showed as one row "9:31 AM – now", hiding two automatic clock-outs and
// the time between them; and no place at all. Each session now shows where, when, how long,
// how it ended and whether it was sent later.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';

class ClockPunch {
  final DateTime? at, sentAt;
  final String? location, reason, reasonLabel, source;
  final bool? inside;
  final bool offline;
  const ClockPunch({this.at, this.sentAt, this.location, this.reason, this.reasonLabel, this.source, this.inside, this.offline = false});

  static ClockPunch? from(dynamic m) {
    if (m is! Map) return null;
    DateTime? t(dynamic v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();
    String? s(dynamic v) => v == null || '$v'.trim().isEmpty ? null : '$v';
    return ClockPunch(
      at: t(m['at']), sentAt: t(m['sentAt']), location: s(m['location']), reason: s(m['reason']),
      reasonLabel: s(m['reasonLabel']), source: s(m['source']), inside: m['inside'] is bool ? m['inside'] as bool : null,
      offline: m['offline'] == true,
    );
  }

  /// "sent later (2 min)" when it reached the server later than it happened.
  String? get sentLater {
    if (!offline || at == null) return null;
    final s = sentAt;
    if (s == null) return 'sent later';
    final m = s.difference(at!).inMinutes;
    return m >= 1 ? 'sent later (${m >= 60 ? '${m ~/ 60} h ${m % 60} min' : '$m min'})' : 'sent later';
  }
}

class ClockSession {
  final String id;
  final bool open, overtime;
  final ClockPunch? inP, outP;
  final int breakCount;
  final int? breakMinutes, workedMinutes;
  const ClockSession({required this.id, required this.open, required this.overtime, this.inP, this.outP,
    this.breakCount = 0, this.breakMinutes, this.workedMinutes});

  static ClockSession from(Map m) {
    int? i(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    return ClockSession(
      id: '${m['id'] ?? ''}', open: m['open'] == true, overtime: m['overtime'] == true,
      inP: ClockPunch.from(m['in']), outP: ClockPunch.from(m['out']),
      breakCount: (m['breaks'] as List?)?.length ?? 0, breakMinutes: i(m['breakMinutes']), workedMinutes: i(m['workedMinutes']),
    );
  }

  static List<ClockSession> listFrom(dynamic day) {
    final l = day is Map ? day['clockSessions'] : null;
    if (l is! List) return const [];
    return [for (final m in l) if (m is Map) ClockSession.from(m)];
  }

  /// Where — the place of the clock-in (and the clock-out's when different).
  String get place {
    final a = inP?.location, b = outP?.location;
    if (a == null && b == null) return 'Place not recorded';
    if (a != null && b != null && a != b) return '$a → $b';
    return (a ?? b)!;
  }

  /// Open and started today. A saved copy can keep yesterday's session "open" after the server
  /// closed it (Infinix offline test, 30 Oct: "04:47 PM – now" on the next day).
  bool runningAt(DateTime now) {
    if (!open) return false;
    final a = inP?.at?.toLocal();
    return a == null || (a.year == now.year && a.month == now.month && a.day == now.day);
  }

  /// "9:31 AM – 9:46 AM" / "2:24 PM – now" / "2:24 PM – no clock-out" (open, an earlier day).
  String times(DateTime now) {
    String hm(DateTime? d) => d == null ? '—' : AppDateFmt.time(d);
    return '${hm(inP?.at)} – ${runningAt(now) ? 'now' : open ? 'no clock-out' : hm(outP?.at)}';
  }

  /// How it ended, in plain words.
  String get ended {
    if (open) return 'In progress';
    final o = outP;
    if (o == null) return 'No clock-out';
    if (o.reasonLabel != null) return o.reasonLabel!;
    return switch (o.reason) {
      'user' => 'Clocked out by you',
      'shift_end' => 'Clocked out automatically at shift end',
      'overtime_end' => 'Clocked out automatically when overtime ended',
      'shift_end_server' => 'Closed by server — phone did not clock out',
      'location_off' => 'Clocked out automatically: user turned location off',
      'permission_revoked' => 'Clocked out automatically: location permission removed',
      'auto_time_off' => 'Clocked out automatically: automatic time turned off',
      'midnight' => 'Clocked out automatically at the end of the day',
      'admin' || 'admin_signout' => 'Clocked out by an administrator',
      'app_data_cleared' => 'Closed when you signed in again',
      'signed_in_elsewhere' => 'Clocked out: you signed in on another phone',
      _ => 'Clocked out automatically',
    };
  }

  bool get automatic => !open && outP != null && outP!.reason != null && outP!.reason != 'user';
}

/// Pure: "1 h 05 m" / "14 m".
String sessionMinutes(int m) => m >= 60 ? '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m' : '$m m';

// ── 21 Oct (iPhone, EMP-0009): after a sign-out + sign-in the phone's tables were empty, so Home's
// "Today 5:34 PM – 5:58 PM · 23 min worked" and "5 sessions" vanished although the server had all
// five. Home now merges today's server sessions with the phone's own (unsent included). ──

/// One session of today, from the server or from the phone.
class DaySpan {
  final String? id, ref;
  final DateTime inAt;
  final DateTime? outAt;
  final int? workedMinutes;   // the server's figure (breaks taken off); null → out − in
  const DaySpan({this.id, this.ref, required this.inAt, this.outAt, this.workedMinutes});

  int get minutes => workedMinutes ?? (outAt == null ? 0 : outAt!.difference(inAt).inMinutes.clamp(0, 2880));

  /// Today's server sessions (GET /me/day clockSessions[]) as spans; the ones without a clock-in time are left out.
  static List<DaySpan> fromServerDay(dynamic day) {
    final l = day is Map ? day['clockSessions'] : null;
    if (l is! List) return const [];
    final out = <DaySpan>[];
    for (final m in l) {
      if (m is! Map) continue;
      final s = ClockSession.from(m);
      final at = s.inP?.at;
      if (at == null) continue;
      String? str(dynamic v) => v == null || '$v'.trim().isEmpty ? null : '$v';
      final inMap = m['in'];
      out.add(DaySpan(
        id: str(m['id']),
        ref: str(m['clientRef']) ?? (inMap is Map ? str(inMap['clientRef']) : null),
        inAt: at, outAt: s.open ? null : s.outP?.at, workedMinutes: s.workedMinutes,
      ));
    }
    return out;
  }
}

/// Pure: the server's sessions plus the phone's ones the server does not have yet. Same session =
/// same id, same clientRef, or (the phone rarely knows either) clock-ins within 2 minutes. The
/// server's copy wins; a phone copy fills in a clock-out the server has not received. Oldest first.
List<DaySpan> mergeDaySpans(List<DaySpan> server, List<DaySpan> local) {
  final out = [...server];
  bool same(DaySpan a, DaySpan b) =>
      (a.id != null && a.id == b.id) || (a.ref != null && a.ref == b.ref) ||
      a.inAt.difference(b.inAt).inSeconds.abs() <= 120;
  for (final l in local) {
    final i = out.indexWhere((s) => same(s, l));
    if (i < 0) {
      out.add(l);
    } else if (out[i].outAt == null && l.outAt != null) {
      final s = out[i];
      out[i] = DaySpan(id: s.id, ref: s.ref, inAt: s.inAt, outAt: l.outAt);
    }
  }
  out.sort((a, b) => a.inAt.compareTo(b.inAt));
  return out;
}

/// Pure: today's spans only (clock-in or clock-out on [now]'s date), the latest finished one,
/// the count and the minutes worked — null when there is none today.
/// Pure. Owner 10 Nov (Pixel 13:07): right after a clock-out the kept server day may still hold the
/// session open; the phone's own clock-out [localOut] closes it so "Total today … · N sessions"
/// counts the session at once (it read "2 h 57 m · 3 sessions" for two minutes after the 4th).
/// Only the latest open span that started before [localOut] is closed; null when one stays open.
List<DaySpan>? closeOpenWithLocalOut(List<DaySpan> spans, DateTime? localOut) {
  if (localOut == null) return null;
  final out = <DaySpan>[];
  for (final s in spans) {
    if (s.outAt == null) {
      if (!s.inAt.isBefore(localOut)) return null;
      out.add(DaySpan(id: s.id, ref: s.ref, inAt: s.inAt, outAt: localOut));   // server's so-far minutes dropped
    } else {
      out.add(s);
    }
  }
  return out.where((s) => s.outAt == null).length > 0 ? null : out;
}

({DateTime inAt, DateTime? lastOut, DateTime? lastIn, int count, int minutes})? todayFromSpans(
    List<DaySpan> spans, DateTime now) {
  bool today(DateTime? d) => d != null && d.year == now.year && d.month == now.month && d.day == now.day;
  final t = spans.where((s) => today(s.inAt) || today(s.outAt)).toList();
  if (t.isEmpty) return null;
  DaySpan? last;
  for (final s in t) {
    if (s.outAt != null && (last == null || s.outAt!.isAfter(last.outAt!))) last = s;
  }
  return (inAt: t.first.inAt, lastIn: last?.inAt, lastOut: last?.outAt, count: t.length,
      minutes: t.fold(0, (a, s) => a + s.minutes));
}
