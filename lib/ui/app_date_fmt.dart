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

  /// From a server ISO string; '' when missing or unreadable.
  static String fromIso(dynamic iso, {String Function(DateTime)? as}) {
    final d = DateTime.tryParse('${iso ?? ''}');
    if (d == null) return '';
    return (as ?? dateTime)(d);
  }
}
