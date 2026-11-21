// ═════════════════════════════════════════════════════════════════════════════
// WfDayBreaks — the breaks of ONE day (pure, no I/O; unit-tested)
//
// D-157 (Work-Force 21 Oct): /config shifts[] and GET /me/shift week[] carry each day's own
// effective `breaks` (the shift's own, else the Break time policy's; [] = no break that day)
// plus `breaksFrom` (shift | policy | none) and `maxBreaksPerDay`. Always use the day's
// entry — never one list for the whole week (Friday may have a Jumma break, Saturday none).
// Only when the day has no `breaks` key at all (old server) the top-level / policy list is used.
// ═════════════════════════════════════════════════════════════════════════════

typedef DayBreaks = ({List<Map<String, dynamic>> breaks, int? maxBreaksPerDay, bool noBreak, String from});

class WfDayBreaks {
  WfDayBreaks._();

  /// The breaks of [day]. [fallback] / [fallbackMax] are the top-level (policy) values,
  /// used only when [day] has no `breaks` key (old server). `noBreak` = the day says no break.
  static DayBreaks select(Map<dynamic, dynamic>? day, {List<dynamic>? fallback, int? fallbackMax}) {
    final hasKey = day != null && day.containsKey('breaks');
    final from = hasKey ? (day['breaksFrom']?.toString() ?? 'shift') : 'policy';
    final raw = hasKey ? (day['breaks'] as List? ?? const []) : (fallback ?? const []);
    final max = (hasKey && day.containsKey('maxBreaksPerDay'))
        ? (day['maxBreaksPerDay'] as num?)?.toInt()
        : ((day?['maxBreaksPerDay'] as num?)?.toInt() ?? fallbackMax);
    final none = from == 'none';
    // Work-Force (28 Oct): kind 'overtime' never comes in breaks[] (only shifts[].overtimeBreak);
    // left out here as a guard so it is never offered as a break to start
    final list = none ? <Map<String, dynamic>>[] :
        raw.whereType<Map>().where((b) => b['kind'] != 'overtime').map(normalise).toList();
    return (breaks: list, maxBreaksPerDay: max, noBreak: hasKey && (none || list.isEmpty), from: hasKey ? from : 'policy');
  }

  /// One break item, flat: `{name, minutes, paid, start, end}` (start/end "HH:mm" or null).
  /// Reads both the contract shape `{durationMinutes, window: {start,end}}` and the flat one.
  static Map<String, dynamic> normalise(Map<dynamic, dynamic> b) {
    final w = b['window'] is Map ? b['window'] as Map : const {};
    return <String, dynamic>{
      ...b.map((k, v) => MapEntry(k.toString(), v)),
      'name': b['name'],
      'minutes': (b['minutes'] ?? b['durationMinutes']) as num?,
      'start': b['start'] ?? w['start'],
      'end': b['end'] ?? w['end'],
    };
  }

  /// A lunch-type break: kind `normal` (server) or `lunch` (older contract). Short breaks are
  /// `short` or have no kind.
  static bool isLunchKind(Map<dynamic, dynamic> b) => b['kind'] == 'normal' || b['kind'] == 'lunch';

  /// E2E 21 Nov: a lunch with no fixed window ("any time", e.g. 60 min). The Lunch tab offers it
  /// at any time in the shift for its minutes; the Short breaks tab leaves it out. Null = none.
  static Map<String, dynamic>? anyTimeLunch(List<Map<String, dynamic>> breaks) {
    for (final b in breaks) {
      final m = (b['minutes'] as num?)?.toInt() ?? 0;
      if (isLunchKind(b) && b['start'] == null && b['end'] == null && m > 0) return b;
    }
    return null;
  }

  /// Server 1.14.2: the overtimeBreak id of the shift that ended in the 12 h before [now] (no shift
  /// running), for a break started in overtime; null when not in overtime or the shift has none.
  static String? overtimeBreakId(DateTime now, List<dynamic> shifts) {
    final n = now.toUtc();
    String? id;
    DateTime? latest;
    for (final s in shifts) {
      if (s is! Map) continue;
      final start = DateTime.tryParse('${s['start'] ?? ''}')?.toUtc();
      final end = DateTime.tryParse('${s['end'] ?? ''}')?.toUtc();
      if (start == null || end == null) continue;
      if (!n.isBefore(start) && n.isBefore(end)) return null;   // inside a shift
      if (!n.isBefore(end) && n.difference(end) <= const Duration(hours: 12) && (latest == null || end.isAfter(latest))) {
        latest = end;
        final ot = s['overtimeBreak'];
        id = ot is Map ? ot['id']?.toString() : null;
      }
    }
    return (id == null || id.isEmpty) ? null : id;
  }

  /// The /config shifts[] entry for [dateKey] (yyyy-MM-dd), or null.
  static Map<dynamic, dynamic>? configDay(Map<dynamic, dynamic>? cfg, String dateKey) {
    for (final d in (cfg?['shifts'] as List? ?? const [])) {
      if (d is Map && d['date'] == dateKey) return d;
    }
    return null;
  }

  /// Today's breaks from /config: the day's entry, else (no key / no entry) top-level `breaks`.
  static DayBreaks fromConfig(Map<dynamic, dynamic>? cfg, String dateKey) =>
      select(configDay(cfg, dateKey), fallback: cfg?['breaks'] as List?,
          fallbackMax: (cfg?['maxBreaksPerDay'] as num?)?.toInt());

  /// A /me/shift week[] day's breaks; top-level `breaks` / `maxBreaksPerDay` (policy) are the fallback.
  static DayBreaks fromMeShift(Map<dynamic, dynamic>? me, Map<dynamic, dynamic>? weekDay) =>
      select(weekDay, fallback: me?['breaks'] as List?, fallbackMax: (me?['maxBreaksPerDay'] as num?)?.toInt());
}
