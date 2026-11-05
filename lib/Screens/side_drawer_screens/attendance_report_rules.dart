// ═══════════════════════════════════════════════════════════════════════════
// attendance_report_rules.dart — v10.10 (test run 1): the pure rules of the attendance report
// (unit-tested in test/v1010_run1_other_screens_test.dart).
//
//   P1  a day whose worked time is shorter than its clock-in → clock-out span says why
//       ("1h not counted: breaks / shift rules") instead of a bare "46m" next to "12:48 – 2:34"
//   P2  the FROM / TO pickers never get an initial day outside their allowed range (the crash
//       "initialDate must be on or before lastDate")
//   P4  today is never "Absent" while the day is still running; an open day has no "?" out-time
// ═══════════════════════════════════════════════════════════════════════════

class AttendanceReportRules {
  /// Pure (device audit 20 Oct): the kept server copy plus this phone's sent punches. Days from
  /// [keptOn] ("yyyy-MM-dd", the copy's day) on that the phone has punches for are shown from the
  /// phone (the copy is older than them); days the copy lacks come from the phone too.
  static List<Map<String, dynamic>> mergeKeptWithPhone(
      List<Map<String, dynamic>> kept, List<Map<String, dynamic>> phone, {required String keptOn}) {
    String day(Map<String, dynamic> r) {
      final t = '${r['attendance_in_date'] ?? ''}';
      return t.length >= 10 ? t.substring(0, 10) : t;   // both are "yyyy-MM-dd" here
    }
    final phoneDays = {for (final r in phone) day(r)};
    final keptDays = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final r in kept) {
      final d = day(r);
      if (d.compareTo(keptOn) >= 0 && phoneDays.contains(d)) continue;
      keptDays.add(d);
      out.add(r);
    }
    for (final r in phone) {
      if (!keptDays.contains(day(r))) out.add(r);
    }
    return out;
  }

  AttendanceReportRules._();

  /// "13:05", "13:05:59", "1:05 PM" → minutes after midnight; null when unreadable.
  static int? minuteOfDay(String? raw) {
    final s = (raw ?? '').trim();
    final m = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?\s*([AaPp][Mm])?$').firstMatch(s);
    if (m == null) return null;
    var h = int.parse(m[1]!);
    final min = int.parse(m[2]!);
    final ap = m[3]?.toUpperCase();
    if (ap == 'PM' && h < 12) h += 12;
    if (ap == 'AM' && h == 12) h = 0;
    if (h > 23 || min > 59) return null;
    return h * 60 + min;
  }

  /// Minutes from clock-in to clock-out (over midnight for a night shift); null when either is missing.
  static int? spanMinutes(String? inRaw, String? outRaw) {
    final a = minuteOfDay(inRaw), b = minuteOfDay(outRaw);
    if (a == null || b == null) return null;
    return b >= a ? b - a : b + 1440 - a;
  }

  /// "1h 46m", "46m", "2h".
  static String duration(int minutes) {
    if (minutes <= 0) return '0m';
    final h = minutes ~/ 60, m = minutes % 60;
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  /// P1: when the server counted less than the span (breaks, rounding, shift limits), the words that
  /// say so — e.g. "1h not counted (breaks / shift rules)"; null when there is nothing to explain.
  /// [breakMinutes], when the server sends it, is named as such.
  static String? uncountedNote(String? inRaw, String? outRaw, int workedMinutes, {int? breakMinutes}) {
    final span = spanMinutes(inRaw, outRaw);
    if (span == null || workedMinutes <= 0) return null;
    final gap = span - workedMinutes;
    if (gap < 1) return null;
    if (breakMinutes != null && breakMinutes > 0 && breakMinutes >= gap - 1) return '${duration(gap)} break not counted';
    return '${duration(gap)} not counted (breaks / shift rules)';
  }

  /// P2: [d] moved into [first]…[last] (by day), so showDatePicker never asserts.
  static DateTime clampDay(DateTime d, DateTime first, DateTime last) {
    final day = DateTime(d.year, d.month, d.day);
    final f = DateTime(first.year, first.month, first.day), l = DateTime(last.year, last.month, last.day);
    if (l.isBefore(f)) return l;
    if (day.isBefore(f)) return f;
    if (day.isAfter(l)) return l;
    return day;
  }

  /// P4: the status words for a day. Today is "Not clocked in yet" (not Absent) and an open day
  /// is "In progress"; other days keep the server's word.
  static String dayStatus(String serverLabel, {required bool isToday, required bool hasIn, required bool hasOut}) {
    if (!isToday) return serverLabel;
    if (!hasIn && !hasOut) return 'Not in yet';   // owner 5 Nov: the portal's words
    if (hasIn && !hasOut) return 'In progress';
    return serverLabel;
  }

  /// P4: the out-time shown for a day without a clock-out: "now" for today, otherwise "no clock-out".
  static String missingOut({required bool isToday}) => isToday ? 'now' : 'no clock-out';
}
