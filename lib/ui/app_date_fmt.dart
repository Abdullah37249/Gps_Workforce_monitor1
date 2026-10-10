// ═══════════════════════════════════════════════════════════════════════════
// app_date_fmt.dart — v10.10 (audit weeks 3–4): ONE way to show dates and times on screen.
//
//   date(d)      9 Oct 2026
//   time(d)      2:43 PM
//   dateTime(d)  9 Oct, 2:43 PM        (this year)   ·   9 Oct 2025, 2:43 PM   (another year)
//   shortDay(d)  Fri 9 Oct
//
// Display only — the server formats (yyyy-MM-dd, ISO UTC) stay where they are.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:intl/intl.dart';

class AppDateFmt {
  AppDateFmt._();

  static final _date = DateFormat('d MMM yyyy');
  static final _time = DateFormat('h:mm a');
  static final _dtThisYear = DateFormat('d MMM, h:mm a');
  static final _dtOtherYear = DateFormat('d MMM yyyy, h:mm a');
  static final _shortDay = DateFormat('EEE d MMM');

  static String date(DateTime d) => _date.format(d.toLocal());
  static String time(DateTime d) => _time.format(d.toLocal());
  static String shortDay(DateTime d) => _shortDay.format(d.toLocal());

  static String dateTime(DateTime d, {DateTime? now}) {
    final l = d.toLocal();
    return (l.year == (now ?? DateTime.now()).year ? _dtThisYear : _dtOtherYear).format(l);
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
