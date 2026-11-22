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
    SecureScreen.companyAllows = true;   // build 97: a phone starts allowed (default yes)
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
  test('build 97: company says no → the whole app is protected at once; saved for next start', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await SecureScreen.applyConfig(p, {'allowScreenshots': true});
    expect(calls, isEmpty);
    await SecureScreen.applyConfig(p, {'allowScreenshots': false});
    expect(p.getBool(SecureScreen.prefKey), isFalse);
    expect(calls, [true], reason: 'every screen, not only sensitive ones');
    SecureScreen.on();
    SecureScreen.off();
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true], reason: 'closing a sensitive screen keeps the protection');
  });
  test('build 97: switched back on → allowed again, without a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await SecureScreen.applyConfig(p, {'allowScreenshots': false});
    await SecureScreen.applyConfig(p, {'allowScreenshots': true});
    expect(calls, [true, false]);
    await SecureScreen.applyConfig(p, {'allowScreenshots': true});
    expect(calls, [true, false], reason: 'unchanged → nothing sent');
  });
  test('build 97: saved "no" protects from the start', () async {
    SharedPreferences.setMockInitialValues({SecureScreen.prefKey: false});
    SecureScreen.load(await SharedPreferences.getInstance());
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true]);
  });
  test('build 97: top-level /config.allowScreenshots (1.36) wins; company field for older servers; else yes', () {
    expect(SecureScreen.allowsFrom({'allowScreenshots': false, 'company': {'allowScreenshots': true}}), isFalse);
    expect(SecureScreen.allowsFrom({'company': {'allowScreenshots': false}}), isFalse);
    expect(SecureScreen.allowsFrom({'company': {'name': 'X'}}), isTrue);
    expect(SecureScreen.allowsFrom({'allowScreenshots': 'no'}), isTrue);
    expect(SecureScreen.allowsFrom(null), isTrue);
  });
  test('debug build (test phones) never blocks', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    SecureScreen.allowScreenshots = true;
    await SecureScreen.applyConfig(p, {'allowScreenshots': false});
    expect(calls, isEmpty);
    expect(SecureScreen.blocksAll, isFalse);
  });
}
