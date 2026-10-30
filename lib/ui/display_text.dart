// ═══════════════════════════════════════════════════════════════════════════
// display_text.dart — v10.10 (test run 1): server words shown as plain words.
//
//   PlainLabel.of('male')            Male
//   PlainLabel.of('full_time')       Full time
//   PlainLabel.of('app')             App
//   InboxText.tidy('Due 10 Oct 16:21, request 2026-10-26')
//                                    Due 10 Oct 4:21 PM, request 26 Oct 2026
//
// Display only: what is sent to the server never goes through here.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:intl/intl.dart';

class PlainLabel {
  PlainLabel._();

  /// Words that read better than a plain capital letter.
  static const Map<String, String> _known = {
    'app': 'App',
    'gps': 'GPS',
    'id': 'ID',
    'cnic': 'CNIC',
    'nfc': 'NFC',
    'qr': 'QR code',
    'face': 'Face',
    'biometric': 'Fingerprint machine',
    'portal': 'Office portal',
    'manual': 'Entered by the office',
    'timekeeper': 'TimeKeeper',
    'walk_in': 'Walk-in',
    'in_progress': 'In progress',
    'on_hold': 'On hold',
    'full_time': 'Full time',
    'part_time': 'Part time',
  };

  /// Pure: a server value ("male", "permanent", "full_time", "APP") as words a person reads
  /// ("Male", "Permanent", "Full time", "App"). '' stays ''; text with capitals in the middle
  /// ("Team A", "iPhone") is kept as it is.
  static String of(dynamic raw) {
    final s = '${raw ?? ''}'.trim();
    if (s.isEmpty) return '';
    final key = s.toLowerCase();
    if (_known.containsKey(key)) return _known[key]!;
    final looksRaw = s == s.toLowerCase() || s == s.toUpperCase() || s.contains('_');
    if (!looksRaw) return s;
    final words = key.replaceAll(RegExp(r'[_\-]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (words.isEmpty) return '';
    return words[0].toUpperCase() + words.substring(1);
  }
}

class InboxText {
  InboxText._();

  static final _isoDay = RegExp(r'\b(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::\d{2}(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?\b');
  static final _clock24 = RegExp(r'(?<![\d:])([01]?\d|2[0-3]):([0-5]\d)(?![\d:])(?!\s?(?:AM|PM|am|pm))');

  /// Pure: notification text with the server's ISO dates ("2026-10-26") as "26 Oct 2026" and
  /// 24-hour times ("16:21") as "4:21 PM", so every notice reads like the rest of the app.
  static String tidy(String text) {
    if (text.isEmpty) return text;
    var out = text.replaceAllMapped(_isoDay, (m) {
      final d = DateTime.tryParse(m[0]!.replaceFirst(' ', 'T'));
      if (d == null) return m[0]!;
      if (m[4] == null) return DateFormat('dd MMM yyyy').format(DateTime(d.year, d.month, d.day));
      final l = m[6] != null ? d.toLocal() : d;
      return AppDateFmt.dateTime(l);
    });
    out = out.replaceAllMapped(_clock24, (m) {
      final h = int.parse(m[1]!);
      final h12 = h % 12 == 0 ? 12 : h % 12;
      return '$h12:${m[2]} ${h < 12 ? 'AM' : 'PM'}';
    });
    return out;
  }
}
