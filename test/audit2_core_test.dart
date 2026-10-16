import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_company_logo.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_device_logs.dart';

void main() {
  group('clock-out reason is always the server enum', () {
    test('canonical values pass through', () {
      for (final r in WfApi.clockOutReasons) {
        expect(WfApi.mapReason(r), r);
      }
    });
    test('old reason texts map', () {
      expect(WfApi.mapReason('Shift ended'), 'shift_end');
      expect(WfApi.mapReason('Closed by server - shift end'), 'shift_end');
      expect(WfApi.mapReason('Overtime limit reached'), 'overtime_end');
      expect(WfApi.mapReason('Location turned off'), 'location_off');
      expect(WfApi.mapReason('Auto clock-out at 11:58 PM'), 'midnight');
      expect(WfApi.mapReason('auto-time-off'), 'auto_time_off');
      expect(WfApi.mapReason('Auto time disabled'), 'auto_time_off');
      expect(WfApi.mapReason('App data cleared'), 'app_data_cleared');
      expect(WfApi.mapReason('Permission revoked'), 'permission_revoked');
      expect(WfApi.mapReason('Admin sign-out'), 'admin_signout');
      expect(WfApi.mapReason('Stale session'), 'stale_session');
    });
    test('unknown, empty and null default to user', () {
      expect(WfApi.mapReason(null), 'user');
      expect(WfApi.mapReason(''), 'user');
      expect(WfApi.mapReason('Manual (no photo)'), 'user');
      expect(WfApi.mapReason('something new'), 'user');
    });
    test('every answer is in the enum', () {
      for (final s in ['x', 'SHIFT_END', 'Overtime', 'data_cleared', 'permission', '11:58']) {
        expect(WfApi.clockOutReasons, contains(WfApi.mapReason(s)));
      }
    });
  });

  group('ALREADY_CLOCKED_OUT (200 refused)', () {
    test('top level, error and receipt shapes', () {
      expect(WfApi.alreadyClockedOut('{"refused":true,"code":"ALREADY_CLOCKED_OUT"}'), isTrue);
      expect(WfApi.alreadyClockedOut('{"error":{"code":"ALREADY_CLOCKED_OUT"}}'), isTrue);
      expect(WfApi.alreadyClockedOut('{"receipt":{"status":"refused","code":"ALREADY_CLOCKED_OUT"}}'), isTrue);
    });
    test('other replies are not', () {
      expect(WfApi.alreadyClockedOut('{"refused":true,"code":"NOT_CLOCKED_IN"}'), isFalse);
      expect(WfApi.alreadyClockedOut(''), isFalse);
      expect(WfApi.alreadyClockedOut('not json'), isFalse);
      expect(WfApi.alreadyClockedOut('[1]'), isFalse);
    });
  });

  test('/device/logs {ok, duplicate} (any 2xx) is done', () {
    expect(WfDeviceLogs.outcome(200), 'done');
    expect(WfDeviceLogs.outcome(204), 'done');
    expect(WfDeviceLogs.outcome(503), 'retry');
  });

  test('company logo: only an https address is used as given', () {
    expect(WfCompanyLogo.logoIsAbsolute('https://cdn.example.com/l.png'), isTrue);
    expect(WfCompanyLogo.logoIsAbsolute('http://cdn.example.com/l.png'), isFalse);
    expect(WfCompanyLogo.logoIsAbsolute('/company/abc/logo'), isFalse);
    expect(WfCompanyLogo.logoIsAbsolute(''), isFalse);
  });
}
