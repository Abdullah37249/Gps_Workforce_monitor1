import 'package:GPS_Workforce_Monitor/Services/wf_consent.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Owner (19 Oct, MASVS privacy): an unknown consent state stops recording (fail-closed), but a
// phone that accepted before keeps recording and records already made are never held.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('allowedFrom (pure)', () {
    test('unknown state = not allowed', () {
      expect(WfConsent.allowedFrom(), isFalse);
      expect(WfConsent.allowedFrom(acceptedAt: ''), isFalse);
      expect(WfConsent.allowedFrom(given: false), isFalse);
    });
    test('unknown state but accepted before on this phone = allowed', () {
      expect(WfConsent.allowedFrom(acceptedAt: '2026-10-09T05:44:57Z'), isTrue);
      expect(WfConsent.allowedFrom(given: true), isTrue);
    });
    test('known state', () {
      expect(WfConsent.allowedFrom(required: false), isTrue);
      expect(WfConsent.allowedFrom(required: true), isFalse);
      expect(WfConsent.allowedFrom(required: true, reconsent: true), isTrue);   // F7
      expect(WfConsent.allowedFrom(required: true, given: true), isFalse);     // the flag wins
    });
  });

  test('prefs: unknown → not recorded, not held; sign-in answer → recorded', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(WfConsent.allowed(prefs), isFalse);
    expect(WfConsent.sendHeld(prefs), isFalse);
    expect(await WfConsent.recordingAllowed(), isFalse);
    await prefs.setBool(WfConsent.kRequired, false);   // what sign-in writes
    expect(WfConsent.allowed(prefs), isTrue);
    expect(await WfConsent.recordingAllowed(), isTrue);
  });

  test('declined → not recorded and sending held', () async {
    SharedPreferences.setMockInitialValues({WfConsent.kRequired: false, WfConsent.kGiven: true});
    final prefs = await SharedPreferences.getInstance();
    await WfConsent.markRequired(prefs, true);
    expect(WfConsent.allowed(prefs), isFalse);
    expect(WfConsent.sendHeld(prefs), isTrue);
  });

  test('resolveUnknown leaves a signed-out phone alone', () async {
    SharedPreferences.setMockInitialValues({});
    await WfConsent.resolveUnknown();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(WfConsent.kRequired), isFalse);
  });

  test('applyCrashReporting never throws without Firebase', () async {
    SharedPreferences.setMockInitialValues({});
    await WfConsent.applyCrashReporting();
  });
}
