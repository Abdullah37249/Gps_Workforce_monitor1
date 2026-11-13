// 13 Nov (iPhone 92 test): a session closed after signing in again (reinstall / another phone)
// showed "Clocked out automatically at 11:30 (app data cleared)".
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_today.dart';

void main() {
  String hm(DateTime d) => '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  test('closed after signing in again → plain words, not "automatically", not "app data cleared"', () {
    final line = WfToday.autoOutFromDay({
      'clockSessions': [
        {'out': {'reason': 'app_data_cleared', 'local': '2026-11-13T11:30:00'}}
      ]
    }, hm);
    expect(line, 'Clocked out at 11:30 (closed when you signed in again)');
  });
  test('other automatic reasons unchanged', () {
    final line = WfToday.autoOutFromDay({
      'clockSessions': [
        {'out': {'reason': 'location_off', 'local': '2026-11-13T11:30:00'}}
      ]
    }, hm);
    expect(line, 'Clocked out automatically at 11:30 (user turned location off)');
  });
  test('closed by signing in on another phone → says so', () {
    final line = WfToday.autoOutFromDay({
      'clockSessions': [
        {'out': {'reason': 'signed_in_elsewhere', 'local': '2026-11-13T11:36:50'}}
      ]
    }, hm);
    expect(line, 'Clocked out at 11:36 (you signed in on another phone)');
  });
}
