import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/exit_reason_service.dart';

void main() {
  test('an app update is named, not CODE_16', () {
    final r = classifyExitReason(16)!;
    expect(r.classification, 'PACKAGE_UPDATED');
    expect(r.reason, 'App updated');
  });

  test('every Android exit reason 0–16 has a classification and a plain reason', () {
    for (var c = 0; c <= 16; c++) {
      final r = classifyExitReason(c);
      expect(r, isNotNull, reason: 'code $c');
      expect(r!.classification, isNotEmpty);
      expect(r.reason, isNotEmpty);
    }
  });

  test('force stop, freezer and permission change', () {
    expect(classifyExitReason(10)!.classification, 'FORCE_STOP');
    expect(classifyExitReason(14)!.reason, 'Frozen by the system');
    expect(classifyExitReason(8)!.classification, 'PERMISSION_CHANGE');
    expect(classifyExitReason(15)!.reason, 'App disabled or enabled');
  });

  test('an unknown code keeps the caller fallback', () {
    expect(classifyExitReason(99), isNull);
    expect(classifyExitReason(null), isNull);
  });
}
