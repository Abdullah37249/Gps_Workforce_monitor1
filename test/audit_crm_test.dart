import 'dart:async';
import 'dart:io';

import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_crm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  test('isOffline covers socket, timeout and client errors', () {
    expect(WfCrm.isOffline(const SocketException('x')), isTrue);
    expect(WfCrm.isOffline(TimeoutException('x')), isTrue);
    expect(WfCrm.isOffline(http.ClientException('x')), isTrue);
    expect(WfCrm.isOffline(const WfApiError(500, 'X', 'boom')), isFalse);
    expect(WfCrm.isOffline(Exception('x')), isFalse);
  });
  test('location error is plain words', () {
    expect(WfCrm.locationError, isNot(contains('Exception')));
    expect(WfCrm.locationError, contains('GPS'));
  });
}
