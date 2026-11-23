// Owner (28 Oct): a newer version on Google Play blocks the app until it is updated.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_play_update.dart';

void main() {
  test('Play has a newer version (or its update is under way) → update; otherwise nothing', () {
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.updateAvailable), 'update');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.developerTriggeredUpdateInProgress), 'update');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.updateNotAvailable), 'none');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.unknown), 'none');
  });

  test('owner 5 Nov: a stale "update available" for the installed (or an older) version never blocks', () {
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.updateAvailable, availableCode: 88, installedCode: 88), 'none');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.updateAvailable, availableCode: 87, installedCode: 88), 'none');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.updateAvailable, availableCode: 89, installedCode: 88), 'update');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.updateAvailable, availableCode: null, installedCode: 88), 'update');
    expect(WfPlayUpdate.decide(availability: UpdateAvailability.developerTriggeredUpdateInProgress, availableCode: 88, installedCode: 88), 'update');
  });

  testWidgets('blocked: only the update screen, over any screen, fits 320 dp at 1.3 text', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.3)), child: WfUpdateGate(child: child!)),
      home: const Scaffold(body: Text('Home screen')),
    ));
    expect(find.text('Update required'), findsNothing);
    WfPlayUpdate.blocked.value = true;
    await t.pump();
    expect(find.text('Update required'), findsOneWidget);
    expect(find.text('Update Now'), findsOneWidget);
    expect(t.takeException(), isNull);
    WfPlayUpdate.blocked.value = false;
    await t.pump();
    expect(find.text('Update required'), findsNothing);
  });
}
