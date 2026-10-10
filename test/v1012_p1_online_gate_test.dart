// v10.12 (P1 feedback): online-only gate, wait popup text, busy guard.
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/online_gate.dart';

void main() {
  tearDown(() => OnlineGate.check = () async => true);

  test('connectivity answer → online', () {
    expect(OnlineGate.isOnline(const []), isFalse);
    expect(OnlineGate.isOnline(const [ConnectivityResult.none]), isFalse);
    expect(OnlineGate.isOnline(const [ConnectivityResult.wifi]), isTrue);
    expect(OnlineGate.isOnline(const [ConnectivityResult.none, ConnectivityResult.mobile]), isTrue);
  });

  test('the popup text is exactly the owner\'s wording', () {
    expect(OnlineGate.message,
        'This feature is only available in online mode. Please connect to the internet to continue.');
  });

  test('wait text changes after 2 s to what it waits for', () {
    expect(WfWait.textAt(WfWait.saving, const Duration(milliseconds: 1999)), 'Saving…');
    expect(WfWait.textAt(WfWait.saving, const Duration(seconds: 2)), startsWith('Waiting for Work-Force'));
    expect(WfWait.connecting.now, 'Connecting to Work-Force…');
    expect(WfWait.fetching.now, 'Fetching…');
  });

  test('busy guard lets one caller in', () {
    final g = WfBusyGuard();
    expect(g.enter(), isTrue);
    expect(g.enter(), isFalse);
    g.exit();
    expect(g.enter(), isTrue);
  });

  Future<BuildContext> pump(WidgetTester t) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) { ctx = c; return const SizedBox(); })));
    return ctx;
  }

  testWidgets('offline: popup shown, action stopped, busy cleared', (t) async {
    OnlineGate.check = () async => false;
    final ctx = await pump(t);
    var busy = false;
    bool? result;
    unawaited(OnlineGate.begin(ctx, busy, (v) => busy = v).then((r) => result = r));
    await t.pumpAndSettle();
    expect(busy, isTrue);   // set before the await
    expect(find.text(OnlineGate.message), findsOneWidget);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(result, isFalse);
    expect(busy, isFalse);
  });

  testWidgets('online: goes on with busy set; a 2nd tap is refused', (t) async {
    OnlineGate.check = () async => true;
    final ctx = await pump(t);
    var busy = false;
    expect(await OnlineGate.begin(ctx, busy, (v) => busy = v), isTrue);
    expect(busy, isTrue);
    expect(await OnlineGate.begin(ctx, busy, (v) => busy = v), isFalse);
    expect(find.text(OnlineGate.message), findsNothing);
  });

  testWidgets('wait popup: shown at once, text changes after 2 s, closed after', (t) async {
    final ctx = await pump(t);
    final done = Completer<int>();
    int? got;
    unawaited(WfWait.run(ctx, () => done.future, what: WfWait.saving).then((v) => got = v));
    await t.pump();
    expect(find.text('Saving…'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(WfWait.saving.later), findsOneWidget);
    done.complete(7);
    await t.pumpAndSettle();
    expect(got, 7);
    expect(find.text(WfWait.saving.later), findsNothing);
  });
}
