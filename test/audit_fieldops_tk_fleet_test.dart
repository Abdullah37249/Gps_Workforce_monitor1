import 'dart:async';
import 'dart:io';

import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_widgets.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  test('isOffline: socket, timeout and client errors only', () {
    expect(WfFieldOps.isOffline(const SocketException('x')), isTrue);
    expect(WfFieldOps.isOffline(TimeoutException('x')), isTrue);
    expect(WfFieldOps.isOffline(http.ClientException('x')), isTrue);
    expect(WfFieldOps.isOffline(const WfApiError(500, 'X', 'y')), isFalse);
    expect(WfFieldOps.isOffline(const WfApiError(403, 'MODULE_DISABLED', 'y')), isFalse);
  });

  test('sendsAsOffline: visits, orders and fleet records', () {
    for (final k in ['visit', 'crm_visit', 'fo_order', 'fleet_checkout', 'fleet_checkin', 'fleet_fuel', 'fleet_defect']) {
      expect(WfFieldOps.sendsAsOffline(k), isTrue, reason: k);
    }
    for (final k in ['shop', 'tk_marks', 'tk_leave', 'hd_job']) {
      expect(WfFieldOps.sendsAsOffline(k), isFalse, reason: k);
    }
  });

  test('fixErrorText: plain words, never a raw platform message', () {
    expect(fixErrorText(const FoFixError('Turn on location (GPS) and try again.')), 'Turn on location (GPS) and try again.');
    final t = fixErrorText(Exception('PlatformException(ERROR_X, raw driver text)'));
    expect(t, 'Location not available — turn on GPS and try again.');
    expect(t.contains('PlatformException'), isFalse);
  });
}
