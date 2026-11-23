// ═══════════════════════════════════════════════════════════════════════════
// app_strings.dart — v10.10 (audit weeks 3–4): user-facing texts in plain English, in one place,
// and friendly error messages (raw exception text is never shown to the user).
//
// Call sites still to switch (files owned by another change today):
//   break_viewmodel.dart:647  '⛔ Clock-In Required'          → AppStrings.clockInRequiredTitle
//   break_viewmodel.dart:710  'Break start nahi ho saki: $e' → AppStrings.breakStartFailed + AppErrors.friendly(e)
//   break_viewmodel.dart:728  'Break ⛔' / no schedule      → AppStrings.breakNotAllowedTitle / breakNoSchedule
//   break_viewmodel.dart:740  'Break Abhi Allowed Nahi ⛔'   → AppStrings.breakTooEarly(start, end)
//   break_viewmodel.dart:743  'Break Time Guzar Gaya ⛔'     → AppStrings.breakTooLate(start, end)
//   break_viewmodel.dart:789  'Break Khatam ✅'              → AppStrings.breakEndedTitle
//   break_viewmodel.dart:800  'Break end nahi ho saki: $e'   → AppStrings.breakEndFailed + AppErrors.friendly(e)
//   short_break_viewmodel.dart:309 '⛔ Clock-In Required'    → AppStrings.clockInRequiredTitle
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';
import '../Services/wf_api.dart' show WfApiError;
import '../Services/wf_errors.dart';

class AppStrings {
  AppStrings._();

  static const clockInRequiredTitle = 'Clock in first';
  static const clockInRequiredBody = 'You need to be clocked in to take a break.';
  static const breakNotAllowedTitle = 'Break not available';
  static const breakNoSchedule = 'It is not break time yet. Please wait for your scheduled break.';
  /// E2E 21 Nov: no lunch on today's shift (was "wait for your scheduled break").
  static const breakNoneToday = 'There is no lunch break on your shift today.';
  /// E2E 21 Nov: a lunch with no fixed window.
  static const lunchAnyTime = 'Any time';
  static const breakStartFailed = 'The break could not be started.';
  static const breakEndFailed = 'The break could not be ended.';
  static const breakEndedTitle = 'Break ended';

  static String breakTooEarly(String start, String end) =>
      'Your break is from $start to $end. You can start it at $start.';
  static String breakTooLate(String start, String end) =>
      'Your break was from $start to $end. That time has passed.';
}

class AppErrors {
  AppErrors._();

  /// Pure: a short message a person can act on, for any error. The technical text goes to the
  /// log / crash report, never to the screen.
  // owner (19 Oct, errors): one mapper for the whole app (WfErrors.text); the queued-records
  // wording for no internet is kept here
  static String friendly(Object? e) {
    if (e is SocketException || e is HttpException) {
      return 'No internet connection. It is saved on the phone and will be sent when you are online.';
    }
    if (e is TimeoutException) return 'The server took too long to answer. Please try again.';
    if (e != null && e is! WfApiError) {
      final s = e.toString().toLowerCase();
      if (s.contains('socket') || s.contains('failed host lookup') || s.contains('network is unreachable') ||
          s.contains('connection refused') || s.contains('connection reset')) {
        return 'No internet connection. It is saved on the phone and will be sent when you are online.';
      }
      if (s.contains('timeout') || s.contains('timed out')) return 'The server took too long to answer. Please try again.';
      if (s.contains('permission') && s.contains('location')) return 'Location permission is off. Turn it on in Settings.';
      if (s.contains('location service') || s.contains('location services')) return 'Location (GPS) is off. Turn it on and try again.';
      if (s.contains('camera')) return 'The camera could not be opened. Please try again.';
    }
    return WfErrors.text(e);
  }

}
