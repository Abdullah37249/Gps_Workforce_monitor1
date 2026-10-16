import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:GPS_Workforce_Monitor/Screens/SelfService/self_service_ui.dart';
import 'package:GPS_Workforce_Monitor/Screens/code_screen.dart' show CompanyCodeError;

void main() {
  const net = 'Can\'t reach the server. Check your internet and try again.';
  test('network errors in plain words', () {
    expect(errorText(const SocketException('x')), net);
    expect(errorText(TimeoutException('t')), net);
    expect(errorText(http.ClientException('Connection closed')), net);
  });
  test('GPS errors in plain words', () {
    expect(errorText(const LocationServiceDisabledException()), contains('turn on GPS'));
    expect(errorText(const PermissionDeniedException('denied')), contains('allow location'));
  });
  test('unknown errors never show raw text', () {
    expect(errorText(const FormatException('Unexpected character <html>')), isNot(contains('html')));
    expect(errorText(Exception('DatabaseException(no such table)')), isNot(contains('Database')));
  });
  test('company code message kept as written', () {
    expect(const CompanyCodeError('Please enter a valid company code').toString(), 'Please enter a valid company code');
  });
}
