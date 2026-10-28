// Owner (28 Oct): a newer version in the App Store blocks the iPhone app until it is updated.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_store_update.dart';

void main() {
  test('App Store version newer than this one', () {
    expect(WfStoreUpdate.isNewer('8.7.0', '8.6.0'), isTrue);
    expect(WfStoreUpdate.isNewer('8.6.1', '8.6.0'), isTrue);
    expect(WfStoreUpdate.isNewer('8.10.0', '8.9.9'), isTrue);
    expect(WfStoreUpdate.isNewer('8.6.0', '8.6.0'), isFalse);
    expect(WfStoreUpdate.isNewer('8.5.9', '8.6.0'), isFalse);
    expect(WfStoreUpdate.isNewer('8.6', '8.6.0'), isFalse);
    expect(WfStoreUpdate.isNewer('', '8.6.0'), isFalse);
  });

  testWidgets('blocked: only the update screen, fits 320 dp at 1.3 text', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.3)), child: WfUpdateGate(child: child!)),
      home: const Scaffold(body: Text('Home screen')),
    ));
    expect(find.text('Update required'), findsNothing);
    WfStoreUpdate.blocked.value = true;
    await t.pump();
    expect(find.text('Update required'), findsOneWidget);
    expect(t.takeException(), isNull);
    WfStoreUpdate.blocked.value = false;
    await t.pump();
  });
}
