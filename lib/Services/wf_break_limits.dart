// ═════════════════════════════════════════════════════════════════════════════
// WfBreakLimits — build 97 (A16 test C1, 23 Nov, POL-013: lunch 30 min once, smoking 10, prayer 15,
// maxBreaksPerDay 3)
//
// After the first lunch ended, the lunch card went back to "Not started" with Start enabled, and a
// second lunch started offline — four breaks against the day's three (the server stored it and
// flagged too_many_breaks). Short breaks showed "Limit Reached" per type, but their day check counted
// only short breaks, and lunch had no check at all. Lunch is now once a day (unless its maxPerDay says
// more), and all of the day's breaks together count against maxBreaksPerDay — on the phone too.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

class WfBreakLimits {
  WfBreakLimits._();

  /// The lunch screen's list of today's lunches (break_viewmodel `break_today_list`).
  static const String kLunchList = 'break_today_list';

  /// Pure: lunches finished on [date] (yyyy-MM-dd) in the saved lunch list.
  static int lunchesTaken(List<String>? saved, String date) {
    var n = 0;
    for (final s in saved ?? const <String>[]) {
      try {
        final m = jsonDecode(s);
        if (m is Map && '${m['breakDate']}' == date && '${m['endTime'] ?? ''}'.trim().isNotEmpty) n++;
      } catch (_) {}
    }
    return n;
  }

  /// Pure: short breaks taken on [date] from the short-break counters (sb_cnt_<emp>_<type>_<date>).
  static int shortTaken(Map<String, Object?> counters, String date) {
    var n = 0;
    counters.forEach((k, v) {
      if (k.startsWith('sb_cnt_') && k.endsWith('_$date') && v is int) n += v;
    });
    return n;
  }

  /// Pure: why another lunch may not start (title, words), or null.
  static (String, String)? lunchRefusal({required int lunches, int? lunchMax, required int shortTaken, int? dayMax}) {
    final max = (lunchMax != null && lunchMax > 0) ? lunchMax : 1;
    if (lunches >= max) {
      return ('Lunch already taken',
          max == 1 ? 'You have taken your lunch break today.' : 'You have taken all $max lunch breaks today.');
    }
    if (dayLimitReached(lunches: lunches, shortTaken: shortTaken, dayMax: dayMax)) {
      return ('Limit Reached', 'You have taken all $dayMax break(s) allowed today.');
    }
    return null;
  }

  /// Pure: the day's limit for all breaks together is used (lunches count with the short ones).
  static bool dayLimitReached({required int lunches, required int shortTaken, int? dayMax}) =>
      dayMax != null && dayMax > 0 && lunches + shortTaken >= dayMax;
}
