// ═════════════════════════════════════════════════════════════════════════════
// WfOvertimeEnd — D-186 full release (server 1.36.0, MOBILE_API §38; build 97, owner 23 Nov)
//
// A 1.36 /config (it has `generatedAt`) gives every day of shifts[] (yesterday + 7 days) its own
// overtime rules, so the phone ends and judges overtime by itself, also offline:
//   • overtime {waitingMinutes, minimumMinutes, maxMinutesPerDay, needsApproval} (null = none that day)
//   • overtimeEndAt — the date's overtime end (shift end + daily maximum / 1 min before the next
//     clock-in opens / start + 23 h 59 m); nextClockInOpensAt; dayCapFromFirstClockIn (weekly off /
//     holiday: counted from the first clock-in of the date)
// A clock-in in the waiting time is accepted and its overtime counts from afterShift.overtimeStartsAt;
// a clock-in at or after overtimeEndAt is refused OVERTIME_LIMIT_USED; the session ends at the
// earliest of max(clock-in, overtimeStartsAt) + the minutes left, overtimeEndAt and 1 min before the
// next window (the server's overtime.autoClockOutAt; computed here the same way when offline).
// A 1.35 /config (no generatedAt) keeps the build 95 rules.
// The employee-facing lines come in English, Urdu and Arabic (§38 table).
// ═════════════════════════════════════════════════════════════════════════════
import 'package:get/get.dart';
import 'package:intl/intl.dart';

class WfOvertimeEnd {
  WfOvertimeEnd._();

  /// Pure: does this /config come from a 1.36 server (D-186 full rules)?
  static bool v136(Map<dynamic, dynamic>? cfg) => cfg != null && '${cfg['generatedAt'] ?? ''}'.trim().isNotEmpty;

  static DateTime? _t(Object? v) => DateTime.tryParse('${v ?? ''}')?.toUtc();

  /// Pure: the day's overtime rules, or null when that day has no overtime.
  static Map<dynamic, dynamic>? rulesOf(Map<dynamic, dynamic>? entry) {
    final o = entry?['overtime'];
    return o is Map ? o : null;
  }

  /// Pure: the shifts[] entry an overtime session clocked in at [clockIn] belongs to — the shift that
  /// ended last before it (while before its afterShift.windowEndsAt, else within 12 h; never while a
  /// shift runs), else the day without shift hours (weekly off / holiday) of [date] (yyyy-MM-dd).
  static Map<dynamic, dynamic>? entryFor(DateTime clockIn, List<dynamic> shifts, String date) {
    final ci = clockIn.toUtc();
    Map<dynamic, dynamic>? ended;
    DateTime? endedAt;
    for (final s in shifts) {
      if (s is! Map) continue;
      final start = _t(s['start']), end = _t(s['end']);
      if (start == null || end == null) continue;
      if (!ci.isBefore(start) && ci.isBefore(end)) return null;   // inside a shift: not overtime
      if (ci.isBefore(end)) continue;
      final as = s['afterShift'];
      final until = as is Map ? _t(as['windowEndsAt']) : null;
      final inWindow = until != null ? ci.isBefore(until) : ci.difference(end) <= const Duration(hours: 12);
      if (inWindow && (endedAt == null || end.isAfter(endedAt))) {
        ended = s;
        endedAt = end;
      }
    }
    if (ended != null) return ended;
    for (final s in shifts) {
      if (s is Map && '${s['date'] ?? ''}' == date && _t(s['start']) == null) return s;
    }
    return null;
  }

  /// Pure: when the overtime of a session clocked in at [clockIn] starts counting
  /// (afterShift.overtimeStartsAt when the clock-in was in the waiting time).
  static DateTime countsFrom(DateTime clockIn, Map<dynamic, dynamic>? entry) {
    final ci = clockIn.toUtc();
    final as = entry?['afterShift'];
    final starts = as is Map ? _t(as['overtimeStartsAt']) : null;
    return (starts != null && starts.isAfter(ci)) ? starts : ci;
  }

  /// Pure: the end of an overtime session (UTC) — the earliest of [countsFrom] + [minutesLeft], the
  /// date's overtimeEndAt, 1 min before the next clock-in opens and, on a day counted from its first
  /// clock-in, [firstClockIn] + 23 h 59 m. Null when the day has no overtime.
  static DateTime? sessionEnd({required DateTime clockIn, required Map<dynamic, dynamic> entry,
      int? minutesLeft, DateTime? firstClockIn}) {
    if (rulesOf(entry) == null) return null;
    final c = <DateTime>[];
    final endAt = _t(entry['overtimeEndAt']);
    if (endAt != null) c.add(endAt);
    final next = _t(entry['nextClockInOpensAt']);
    if (next != null) c.add(next.subtract(const Duration(minutes: 1)));
    if (minutesLeft != null) {
      c.add(countsFrom(clockIn, entry).add(Duration(minutes: minutesLeft < 0 ? 0 : minutesLeft)));
    }
    if (entry['dayCapFromFirstClockIn'] == true) {
      c.add((firstClockIn ?? clockIn).toUtc().add(const Duration(hours: 23, minutes: 59)));
    }
    if (c.isEmpty) return null;
    c.sort();
    return c.first;
  }

  /// Pure: the smallest of the minutes left today / this week / this month in a server `overtime`
  /// object (/config overtimeNow, clock-in reply, heartbeat); null when none is given.
  static int? leftOf(Object? overtime) {
    if (overtime is! Map) return null;
    int? m;
    for (final k in const ['remainingTodayMinutes', 'remainingWeekMinutes', 'remainingMonthMinutes']) {
      final v = overtime[k];
      if (v is num && (m == null || v < m)) m = v.toInt();
    }
    return m;
  }

  /// Pure (1.36): is a clock-in at [now] past the date's overtime end? Weekly off / holiday too.
  static bool pastOvertimeEnd(DateTime now, Map<dynamic, dynamic>? entry) {
    if (rulesOf(entry) == null) return false;
    final endAt = _t(entry!['overtimeEndAt']);
    return endAt != null && !now.toUtc().isBefore(endAt);
  }

  // ── Words (§38 table) ──────────────────────────────────────────────────────

  /// The employee's language: the app's language (Arabic / Urdu when set), else English.
  static String lang() {
    final c = (Get.locale?.languageCode ?? 'en').toLowerCase();
    return c == 'ar' || c == 'ur' ? c : 'en';
  }

  static String _pick(String lang, String en, String ur, String ar) => lang == 'ar' ? ar : lang == 'ur' ? ur : en;

  static String sessionLine(bool approval, String lang) => approval
      ? _pick(lang, 'Overtime session — paid only after approval.', 'اوور ٹائم سیشن — منظوری کے بعد ہی ادائیگی ہوگی۔',
          'جلسة عمل إضافي — تُدفع بعد الموافقة فقط.')
      : _pick(lang, 'Overtime session.', 'اوور ٹائم سیشن۔', 'جلسة عمل إضافي.');

  static String waitingLine(String time, String lang) =>
      _pick(lang, 'Overtime counts from $time.', 'اوور ٹائم $time سے شمار ہوگا۔', 'يُحتسب العمل الإضافي من $time.');

  static String minimumLine(int minutes, String lang) => _pick(lang, 'Overtime below $minutes minutes is not counted.',
      '$minutes منٹ سے کم اوور ٹائم شمار نہیں ہوتا۔', 'لا يُحتسب العمل الإضافي الأقل من $minutes دقيقة.');

  static String limitUsedText(String lang) => _pick(lang,
      'You have used your overtime limit for this shift. Please contact your admin.',
      'آپ اس شفٹ کی اوور ٹائم حد استعمال کر چکے ہیں۔ براہ کرم اپنے ایڈمن سے رابطہ کریں۔',
      'لقد استخدمت حد العمل الإضافي لهذه الوردية. يرجى التواصل مع المسؤول.');

  /// Pure (A16 phone test 23 Nov, agreed with the Production Server): a clock-in at or after the
  /// date's overtimeEndAt while overtime minutes were left. The code stays OVERTIME_LIMIT_USED /
  /// after_shift_end, but "You have used your overtime limit" was wrong (5 of 15 min left): the
  /// overtime TIME ended. "Overtime for this shift ended at 1:37 PM. You can clock in again from
  /// 8:30 AM tomorrow." (nextClockInOpensAt; that part is left out when it is not known).
  static String endedText(Map<dynamic, dynamic>? entry, DateTime now, String lang) {
    final end = _t(entry?['overtimeEndAt']);
    final next = _t(entry?['nextClockInOpensAt']);
    // Build 97 (Work-Force Dev, server 1.38 §38): a day without shift hours (weekly off / holiday)
    // says "today", as the server's own words do ("Overtime for today ended at …")
    final noShift = entry != null && _t(entry['start']) == null;
    final first = noShift
        ? (end == null
            ? _pick(lang, 'Overtime for today has ended.', 'آج کا اوور ٹائم ختم ہو گیا ہے۔', 'انتهى العمل الإضافي لهذا اليوم.')
            : _pick(lang, 'Overtime for today ended at ${clock(end)}.', 'آج کا اوور ٹائم ${clock(end)} پر ختم ہو گیا۔',
                'انتهى العمل الإضافي لهذا اليوم الساعة ${clock(end)}.'))
        : end == null
        ? _pick(lang, 'Overtime for this shift has ended.', 'اس شفٹ کا اوور ٹائم ختم ہو گیا ہے۔',
            'انتهى العمل الإضافي لهذه الوردية.')
        : _pick(lang, 'Overtime for this shift ended at ${clock(end)}.', 'اس شفٹ کا اوور ٹائم ${clock(end)} پر ختم ہو گیا۔',
            'انتهى العمل الإضافي لهذه الوردية الساعة ${clock(end)}.');
    if (next == null || !next.isAfter(now.toUtc())) return first;
    final n = next.toLocal(), t = now.toLocal();
    final day = DateTime(n.year, n.month, n.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    final at = clock(next);
    final when = day <= 0
        ? at
        : day == 1
            ? _pick(lang, '$at tomorrow', 'کل $at', '$at غدًا')
            : '$at, ${DateFormat('EEE d MMM').format(n)}';
    return '$first ${_pick(lang, 'You can clock in again from $when.', 'آپ $when سے دوبارہ کلاک اِن کر سکتے ہیں۔',
        'يمكنك تسجيل الحضور مجددًا من $when.')}';
  }

  static String waitingForApproval(String lang) => _pick(lang, 'Waiting for approval', 'منظوری کا انتظار', 'بانتظار الموافقة');

  /// Pure: "6:30 PM" in the phone's time.
  static String clock(DateTime t) => DateFormat('h:mm a').format(t.toLocal());

  /// Pure: the note for an accepted overtime clock-in reply's afterShift (null = not overtime).
  /// 1.36 sends noteCode; 1.35 only the English note, mapped to the same lines when it matches.
  static String? replyNote(Object? afterShift, String lang) {
    if (afterShift is! Map || afterShift['overtime'] != true) return null;
    final code = '${afterShift['noteCode'] ?? ''}'.trim();
    final note = '${afterShift['note'] ?? ''}'.trim();
    final lines = <String>[];
    if (code == 'overtime_session' || code == 'overtime_session_approval' || code == 'overtime_waiting') {
      final approval = code == 'overtime_session_approval' ||
          (code == 'overtime_waiting' && afterShift['pendingApproval'] == true);
      lines.add(sessionLine(approval, lang));
      final starts = _t(afterShift['overtimeStartsAt']);
      if ((code == 'overtime_waiting' || afterShift['waiting'] == true) && starts != null) {
        lines.add(waitingLine(clock(starts), lang));
      }
    } else if (note == 'Overtime session.') {
      lines.add(sessionLine(false, lang));
    } else if (note == 'Overtime session — paid only after approval.' || note.isEmpty) {
      lines.add(sessionLine(true, lang));
    } else {
      return note;   // another server text: shown as sent
    }
    final min = afterShift['minimumMinutes'];
    if (min is num && min > 0) lines.add(minimumLine(min.toInt(), lang));
    return lines.join(' ');
  }

  /// Pure (1.36, offline): the note for an overtime clock-in at [now] the server has not answered,
  /// from the day's rules; null when not an overtime day.
  static String? localNote(DateTime now, Map<dynamic, dynamic>? entry, String lang) {
    final r = rulesOf(entry);
    if (r == null) return null;
    final lines = <String>[sessionLine(r['needsApproval'] == true, lang)];
    final from = countsFrom(now, entry);
    if (from.isAfter(now.toUtc())) lines.add(waitingLine(clock(from), lang));
    final min = r['minimumMinutes'];
    if (min is num && min > 0) lines.add(minimumLine(min.toInt(), lang));
    return lines.join(' ');
  }

  /// Pure (1.35, offline): "Your overtime starts at 6:30 PM. …" (§38 check 3).
  static String notStartedText(DateTime starts) {
    final t = clock(starts);
    return 'Your overtime starts at $t. Clock-in after shift end will be allowed from $t.';
  }
}
