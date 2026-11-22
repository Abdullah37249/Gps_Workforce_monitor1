// owner (19 Oct, MASVS): sensitive screens are counted; a missing channel never throws.
// Build 97 (owner 23 Nov): the protection is app-wide (company switch, allow_screenshots_setting_test):
// opening / closing a sensitive screen sends nothing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/secure_screen.dart';

class _Secure extends StatefulWidget {
  const _Secure();
  @override
  State<_Secure> createState() => _SecureState();
}

class _SecureState extends State<_Secure> with SecureScreenMixin<_Secure> {
  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <Object?>[];
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    SecureScreen.resetForTest();
    messenger.setMockMethodCallHandler(SecureScreen.channel, (c) async {
      expect(c.method, 'secure');
      calls.add(c.arguments);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(SecureScreen.channel, null));

  test('counted; build 97: nothing sent per screen', () async {
    SecureScreen.on();
    SecureScreen.on();
    SecureScreen.off();
    expect(SecureScreen.count, 1);
    SecureScreen.off();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
    expect(SecureScreen.count, 0);
  });

  test('extra off is ignored', () async {
    SecureScreen.off();
    SecureScreen.on();
    SecureScreen.off();
    SecureScreen.off();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
    expect(SecureScreen.count, 0);
  });

  test('missing channel is silent', () async {
    messenger.setMockMethodCallHandler(SecureScreen.channel, null);
    SecureScreen.on();
    SecureScreen.off();
    await Future<void>.delayed(Duration.zero);
    expect(SecureScreen.count, 0);
  });

  testWidgets('mixin: two stacked secure screens keep the flag until both close', (t) async {
    await t.pumpWidget(const MaterialApp(home: Column(children: [_Secure(), _Secure()])));
    expect(SecureScreen.count, 2);
    await t.pumpWidget(const MaterialApp(home: Column(children: [_Secure()])));
    expect(SecureScreen.count, 1);
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(SecureScreen.count, 0);
    expect(calls, isEmpty);
  });
}
