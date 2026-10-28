// Parity audit gaps (28 Oct): Retry-After header, heartbeat accuracy, PERSON_INACTIVE wording.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/ViewModels/attendance_view_model.dart';
import 'package:GPS_Workforce_Monitor/ui/sync_streams.dart';
import 'package:GPS_Workforce_Monitor/Screens/company_help_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_network.dart';

void main() {
  test('Retry-After header in seconds; missing / bad / zero → null', () {
    expect(WfNetwork.retryAfterHeader({'retry-after': '45'}), 45);
    expect(WfNetwork.retryAfterHeader({'retry-after': ' 12 '}), 12);
    expect(WfNetwork.retryAfterHeader({}), isNull);
    expect(WfNetwork.retryAfterHeader({'retry-after': 'Wed, 21 Oct 2026 07:28:00 GMT'}), isNull);
    expect(WfNetwork.retryAfterHeader({'retry-after': '0'}), isNull);
  });

  test('heartbeat accuracy only when the saved fix is the position sent', () {
    final fix = jsonEncode({'lat': 31.5, 'lng': 74.3, 'acc': 12.5});
    expect(WfApi.fixAccuracy(fix, 31.5, 74.3), 12.5);
    expect(WfApi.fixAccuracy(fix, 31.6, 74.3), isNull);
    expect(WfApi.fixAccuracy(jsonEncode({'lat': 31.5, 'lng': 74.3, 'acc': 0}), 31.5, 74.3), isNull);
    expect(WfApi.fixAccuracy(null, 31.5, 74.3), isNull);
  });

  test('PERSON_INACTIVE is about another person, never "your record"', () {
    final t = WfErrors.serverTexts['PERSON_INACTIVE']!;
    expect(t, contains('This person'));
    expect(t, isNot(contains('Your employee record')));
  });

  test('§7.1 checks: failed ones as the server words them, worst first; exempt / passed / info give none', () {
    final w = ClockInPostResult.warnings([
      {'check': 'weak_gps', 'passed': false, 'severity': 'low', 'blocking': false, 'message': 'Weak GPS.'},
      {'check': 'root', 'passed': false, 'severity': 'high', 'blocking': false, 'message': 'The phone is rooted.'},
      {'check': 'mock_location', 'passed': false, 'severity': 'info', 'blocking': false, 'message': 'Exempt.', 'exemptUntil': '2026-11-30T00:00:00Z'},
      {'check': 'emulator', 'passed': true, 'severity': 'info', 'blocking': false, 'message': 'OK'},
    ]);
    expect(w, ['The phone is rooted.', 'Weak GPS.']);
    expect(ClockInPostResult.warnings(const []), isEmpty);
  });

  test('§7 TIMEZONE_NOT_ALLOWED: the server message as it is; offline record status in plain words', () {
    const m = 'Your phone\'s time zone (Asia/Dubai) is not allowed. Set it to Asia/Karachi.';
    expect(AttendanceViewModel.clockInRefusalText(code: 'TIMEZONE_NOT_ALLOWED', message: m, status: 409), m);
    expect(AttendanceViewModel.clockInRefusalText(code: 'TIMEZONE_NOT_ALLOWED', message: '', status: 409), contains('time zone'));
    expect(plainError('409 TIMEZONE_NOT_ALLOWED'), 'Your phone\'s time zone was not allowed, so this clock-in was not counted.');
  });

  test('§6 mustPickPlace: only with the flag, sites to choose from and no chosen one of them', () {
    final cfg = {'employee': {'mustPickPlace': true}, 'locations': [{'id': 'a'}, {'id': 'b'}]};
    expect(WfConfig.placeMissing(cfg, null), isTrue);
    expect(WfConfig.placeMissing(cfg, 'x'), isTrue);
    expect(WfConfig.placeMissing(cfg, 'b'), isFalse);
    expect(WfConfig.placeMissing({'employee': {'mustPickPlace': false}, 'locations': [{'id': 'a'}]}, null), isFalse);
    expect(WfConfig.placeMissing({'employee': {'mustPickPlace': true}, 'locations': []}, null), isFalse);
  });

  test('§6 maintenance: a notice while on and before until; never otherwise', () {
    final now = DateTime.utc(2026, 10, 28, 12);
    expect(WfAppVersion.maintenance({'maintenance': {'on': true, 'message': 'Back at 2 PM'}}, now), 'Back at 2 PM');
    expect(WfAppVersion.maintenance({'maintenance': {'on': true, 'until': '2026-10-28T11:00:00Z'}}, now), isNull);
    expect(WfAppVersion.maintenance({'maintenance': {'on': false}}, now), isNull);
    expect(WfAppVersion.maintenance({'maintenance': {'on': true}}, now), contains('keeps working'));
  });

  test('§6 support: the seller\'s contacts as links', () {
    final l = supportLinks({'name': 'Metaxperts', 'phone': '+92 300 1234567', 'whatsapp': '+92-300-1234567', 'email': 'help@x.pk', 'url': 'https://x.pk'});
    expect(l.map((e) => e.$2), ['tel:+923001234567', 'https://wa.me/923001234567', 'mailto:help@x.pk', 'https://x.pk']);
    expect(supportLinks(null), isEmpty);
    expect(supportLinks({'url': 'javascript:alert(1)'}), isEmpty);
  });
}
