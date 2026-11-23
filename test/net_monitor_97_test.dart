// Build 97 (23 Nov phone test, DCODE): Wi-Fi and data switched off right after Wi-Fi came up left the
// home banner on "Wi-Fi sign-in needed" with no network at all. The native side appends a facts line
// and pokes; a poke while a drain was running was dropped, and the last line ("no network") stayed
// unread. A poke during a drain now runs the drain once more.
import 'dart:async';
import 'dart:convert';

import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    WfNetMonitor.resetForTest();
  });
  tearDown(() => WfNetMonitor.debugDrain = null);

  String line(String transport, {bool? captive, bool? validated}) => jsonEncode({
        'transport': transport, 'captive': captive, 'validated': validated, 'wifiEnabled': transport == 'wifi',
        'at': DateTime.now().toUtc().toIso8601String(),
      });

  test('a poke while a drain runs: drained again, the newest facts win', () async {
    final first = Completer<List<String>>();
    final batches = <Future<List<String>>>[first.future, Future.value([line('none')])];
    var calls = 0;
    WfNetMonitor.debugDrain = () => batches[calls++];

    final a = WfNetMonitor.pokeForTest();          // Wi-Fi coming up (captive check running)
    await Future<void>.delayed(Duration.zero);
    final b = WfNetMonitor.pokeForTest();          // Wi-Fi and data off — arrives during the drain
    first.complete([line('wifi', captive: true, validated: false)]);
    await Future.wait([a, b]);

    expect(calls, 2);
    expect(WfNetMonitor.factsForTest.transport, 'none');
  });

  test('no poke during a drain: one drain', () async {
    var calls = 0;
    WfNetMonitor.debugDrain = () async {
      calls++;
      return [line('wifi', validated: true)];
    };
    await WfNetMonitor.pokeForTest();
    expect(calls, 1);
    expect(WfNetMonitor.factsForTest.transport, 'wifi');
  });
}
