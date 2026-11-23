// Build 99 (iPhone test 23 Nov, owner approved):
// - "Face ID login" opened a sheet offering "Fingerprint" (and choosing it renamed the menu item).
// - A new task's default due was now + 4 h: a task made at 8:14 PM was due at 12:14 AM.
import 'package:GPS_Workforce_Monitor/Screens/Tasks/task_form_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/biometric_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sign-in option', () {
    test('an iPhone with Face ID is offered Face ID', () {
      final o = BiometricService.signInOption(ios: true, device: BiometricModality.face);
      expect((o.modality, o.title, o.face), (BiometricModality.face, 'Face ID', true));
    });
    test('an iPhone with Touch ID is offered Touch ID', () {
      final o = BiometricService.signInOption(ios: true, device: BiometricModality.fingerprint);
      expect((o.modality, o.title, o.face), (BiometricModality.fingerprint, 'Touch ID', false));
    });
    test('Android stays fingerprint, whatever the phone reports', () {
      for (final d in BiometricModality.values) {
        final o = BiometricService.signInOption(ios: false, device: d);
        expect((o.modality, o.title), (BiometricModality.fingerprint, 'Fingerprint'));
      }
    });
  });

  group('task default due', () {
    test('a task made during the day is due at 6 PM the same day', () {
      expect(TaskFormScreen.defaultDue(DateTime(2026, 11, 23, 9, 30)), DateTime(2026, 11, 23, 18));
      expect(TaskFormScreen.defaultDue(DateTime(2026, 11, 23, 16, 59)), DateTime(2026, 11, 23, 18));
    });
    test('from 5 PM on it is due at 6 PM the next day — never at midnight', () {
      expect(TaskFormScreen.defaultDue(DateTime(2026, 11, 23, 17, 0)), DateTime(2026, 11, 24, 18));
      expect(TaskFormScreen.defaultDue(DateTime(2026, 11, 23, 20, 14)), DateTime(2026, 11, 24, 18));
      expect(TaskFormScreen.defaultDue(DateTime(2026, 11, 30, 23, 50)), DateTime(2026, 12, 1, 18));   // month end
    });
  });
}
