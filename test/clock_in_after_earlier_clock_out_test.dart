import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';

void main() {
  test('only an earlier clock-out whose own clock-in is sent holds a later clock-in', () {
    expect(AttendanceOutRepository.earlierClockOutGoesFirst(clockInPosted: 1), isTrue);
    expect(AttendanceOutRepository.earlierClockOutGoesFirst(clockInPosted: 0), isFalse);
    expect(AttendanceOutRepository.earlierClockOutGoesFirst(clockInPosted: 2), isFalse);
    expect(AttendanceOutRepository.earlierClockOutGoesFirst(clockInPosted: 3), isFalse);
    expect(AttendanceOutRepository.earlierClockOutGoesFirst(clockInPosted: null), isFalse);
  });
}
