// ═══════════════════════════════════════════════════════════════════════════
// app_date_fmt.dart — v10.10 (audit weeks 3–4): ONE way to show dates and times on screen.
//
//   date(d)      9 Oct 2026
//   time(d)      02:43 PM
//   dateTime(d)  09 Oct 2026, 02:43 PM
//   clock("14:30") 02:30 PM   (a server "HH:MM" / "HH:MM:SS" text; keeps a "+1" next-day mark)
//   shortDay(d)  Fri 9 Oct
//
// Owner, 30 Oct (server 1.24): every time a person reads is the 12-hour clock, zero-padded.
// Display only — the server formats (yyyy-MM-dd, ISO UTC, 24-hour "HH:MM") stay where they are,
// and everything the app sends stays 24-hour.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:intl/intl.dart';

class AppDateFmt {
  AppDateFmt._();

  static final _date = DateFormat('dd MMM yyyy');
  static final _time = DateFormat('hh:mm a');
  static final _dateTime = DateFormat('dd MMM yyyy, hh:mm a');
  static final _shortDay = DateFormat('EEE dd MMM');

  static String date(DateTime d) => _date.format(d.toLocal());
  static String time(DateTime d) => _time.format(d.toLocal());
  static String shortDay(DateTime d) => _shortDay.format(d.toLocal());

  static String dateTime(DateTime d) => _dateTime.format(d.toLocal());

  static final _hhmm = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?(\s*\+\d+)?$');

  /// A server 24-hour "HH:MM" / "HH:MM:SS" text (optionally "… +1") as "hh:mm AM/PM" (+1 kept);
  /// a company-local "yyyy-MM-ddTHH:MM" (no zone) as its time; '' when missing; any other text
  /// unchanged (never guessed at).
  static String clock(dynamic hhmm) {
    final s = '${hhmm ?? ''}'.trim();
    final m = _hhmm.firstMatch(s);
    if (m == null) {
      final local = RegExp(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?$').hasMatch(s) ? DateTime.tryParse(s) : null;
      return local == null ? s : _time.format(local);
    }
    final h = int.parse(m.group(1)!), min = int.parse(m.group(2)!);
    if (h > 23 || min > 59) return s;
    final next = (m.group(3) ?? '').trim();
    return '${_time.format(DateTime(2000, 1, 1, h, min))}${next.isEmpty ? '' : ' $next'}';
  }

  /// "start – end" of two server "HH:MM" texts; '' when both are missing.
  static String clockRange(dynamic start, dynamic end, {String sep = ' – '}) {
    final a = clock(start), b = clock(end);
    if (a.isEmpty && b.isEmpty) return '';
    return '$a$sep$b';
  }

  /// v10.10 (run 1, P3/P7): a server calendar date ("2007-05-10", or ISO with a time) as "10 May 2007";
  /// '' when missing, unreadable or a placeholder year before 1901 (e.g. "1900-01-05").
  /// A date-only value is not shifted by the time zone.
  static String calendarDate(dynamic raw) {
    final s = '${raw ?? ''}'.trim();
    if (s.isEmpty) return '';
    final d = DateTime.tryParse(s);
    if (d == null || d.year < 1901) return '';
    final local = s.length <= 10 ? d : d.toLocal();
    return _date.format(DateTime(local.year, local.month, local.day));
  }

  /// v10.10 (run 1, CR12): "2026-10" (or "2026-10-01") as "Oct 2026"; the raw text when unreadable.
  static String monthYear(dynamic ym) {
    final s = '${ym ?? ''}'.trim();
    final d = DateTime.tryParse(s.length == 7 ? '$s-01' : s);
    return d == null ? s : DateFormat('MMM yyyy').format(d);
  }

  /// From a server ISO string; '' when missing or unreadable.
  static String fromIso(dynamic iso, {String Function(DateTime)? as}) {
    final d = DateTime.tryParse('${iso ?? ''}');
    if (d == null) return '';
    return (as ?? dateTime)(d);
  }
}
