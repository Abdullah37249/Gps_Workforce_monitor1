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
import 'package:intl/intl.dart';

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

  /// "9:31 AM – 9:46 AM" / "2:24 PM – now".
  String times(DateTime now) {
    String hm(DateTime? d) => d == null ? '—' : DateFormat('h:mm a').format(d);
    return '${hm(inP?.at)} – ${open ? 'now' : hm(outP?.at)}';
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
      'location_off' => 'Clocked out automatically: location was turned off',
      'permission_revoked' => 'Clocked out automatically: location permission removed',
      'auto_time_off' => 'Clocked out automatically: automatic time turned off',
      'midnight' => 'Clocked out automatically at the end of the day',
      'admin' || 'admin_signout' => 'Clocked out by an administrator',
      _ => 'Clocked out automatically',
    };
  }

  bool get automatic => !open && outP != null && outP!.reason != null && outP!.reason != 'user';
}

/// Pure: "1 h 05 m" / "14 m".
String sessionMinutes(int m) => m >= 60 ? '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m' : '$m m';
