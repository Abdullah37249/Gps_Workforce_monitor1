// owner (18 Nov): company setting "Allow screenshots in app" — default yes.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/ui/secure_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <Object?>[];
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    calls.clear();
    SecureScreen.resetForTest();
    messenger.setMockMethodCallHandler(SecureScreen.channel, (c) async { calls.add(c.arguments); return null; });
  });
  tearDown(() => messenger.setMockMethodCallHandler(SecureScreen.channel, null));

  test('nothing saved → allowed (default yes)', () async {
    SharedPreferences.setMockInitialValues({});
    SecureScreen.load(await SharedPreferences.getInstance());
    expect(SecureScreen.companyAllows, isTrue);
    SecureScreen.on();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
    SecureScreen.off();
  });
  test('field missing or not a bool → allowed', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await SecureScreen.applyConfig(p, {'name': 'X'});
    expect(SecureScreen.companyAllows, isTrue);
    await SecureScreen.applyConfig(p, {'allowScreenshots': 'no'});
    expect(SecureScreen.companyAllows, isTrue);
    expect(p.getBool(SecureScreen.prefKey), isTrue);
  });
  test('company says no → secure screens block; saved for next start', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await SecureScreen.applyConfig(p, {'allowScreenshots': true});
    await SecureScreen.applyConfig(p, {'allowScreenshots': false});
    expect(p.getBool(SecureScreen.prefKey), isFalse);
    SecureScreen.on();
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true]);
    SecureScreen.off();
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true, false]);
  });
  test('changed while a secure screen is open → follows at once', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await SecureScreen.applyConfig(p, {'allowScreenshots': false});
    SecureScreen.on();
    await Future<void>.delayed(Duration.zero);
    await SecureScreen.applyConfig(p, {'allowScreenshots': true});
    expect(calls, [true, false]);
    await SecureScreen.applyConfig(p, {'allowScreenshots': false});
    expect(calls, [true, false, true]);
    SecureScreen.off();
  });
}
