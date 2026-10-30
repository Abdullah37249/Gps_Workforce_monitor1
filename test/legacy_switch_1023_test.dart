import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_legacy_report.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_login_email_notice.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_events.dart' show kDeviceEventTypes;
import 'package:GPS_Workforce_Monitor/Services/wf_auth_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_session_end.dart';

void main() {
  test('report: sent = kept − waiting − refused, every kind present', () {
    final d = WfLegacyReport.data(kept: {'clockIn': 3, 'points': 100}, waiting: {'points': 10}, refused: {'clockIn': 1});
    expect(d['sent'], {'clockIn': 2, 'clockOut': 0, 'points': 90, 'selfies': 0});
    expect(d['deleted'], {'clockIn': 0, 'clockOut': 0, 'points': 0, 'selfies': 0});
    expect(kDeviceEventTypes, contains('LEGACY_IMPORT_REPORT'));
  });
  test('report: only old records refused before the switch count', () {
    final since = DateTime.utc(2026, 10, 25);
    final r = WfLegacyReport.refusedOf([
      {'stream': 'Attendance', 'what': 'Clock out', 'when': '2026-10-24T09:00:00Z'},
      {'stream': 'Location', 'what': 'Point', 'when': '2026-10-24T09:00:00Z'},
      {'stream': 'Location', 'what': 'Point', 'when': '2026-10-26T09:00:00Z'},   // new app's own
      {'stream': 'Breaks', 'what': 'Break start', 'when': '2026-10-24T09:00:00Z'},
    ], since);
    expect(r, {'clockIn': 0, 'clockOut': 1, 'points': 1, 'selfies': 0});
  });
  test('window reminder: only while open and with an email', () {
    final now = DateTime(2026, 10, 25, 9);
    expect(WfLoginEmailNotice.windowText(endsAt: DateTime(2026, 10, 27, 17), email: 'a@b.com', now: now),
        'Your old ID works until 27 Oct 2026, 05:00 PM. After that, sign in with a@b.com and your new password.');
    expect(WfLoginEmailNotice.windowText(endsAt: DateTime(2026, 10, 24), email: 'a@b.com', now: now), '');
    expect(WfLoginEmailNotice.windowText(endsAt: DateTime(2026, 10, 27), email: null, now: now), '');
  });
  test('v1.14.0: window ended only with an e-mail; 401 LEGACY_WINDOW_ENDED ends the session', () {
    final now = DateTime(2026, 10, 28);
    expect(WfLoginEmailNotice.windowEnded(endsAt: DateTime(2026, 10, 27), email: 'a@b.com', now: now), isTrue);
    expect(WfLoginEmailNotice.windowEnded(endsAt: DateTime(2026, 10, 27), email: null, now: now), isFalse);
    expect(WfLoginEmailNotice.windowEnded(endsAt: DateTime(2026, 10, 29), email: 'a@b.com', now: now), isFalse);
    expect(WfLoginEmailNotice.windowEnded(endsAt: null, email: 'a@b.com', now: now), isFalse);
    expect(WfAuthState.sessionEnded, contains('LEGACY_WINDOW_ENDED'));
    expect(WfSessionEnd.reasonOfCode('LEGACY_WINDOW_ENDED'), 'legacy_window_ended');
    expect(WfSessionEnd.message(reason: 'legacy_window_ended'), contains('sign in with your email'));
  });
}
