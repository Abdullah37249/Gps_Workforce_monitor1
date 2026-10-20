// owner (20 Oct): Send diagnostics, the unsent-records warning at sign-out, the battery guide.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_diagnostics.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_wipe.dart';
import 'package:GPS_Workforce_Monitor/ui/battery_guide.dart';
import 'package:GPS_Workforce_Monitor/ui/keep_running_guide.dart';

void main() {
  final now = DateTime.utc(2026, 10, 20, 12);

  group('diagnostics summary', () {
    test('nothing waiting: "All your attendance is sent"', () {
      final r = DiagReport(at: now, streams: const [DiagStream(WfDiagnostics.attendanceStream, 0)]);
      expect(WfDiagnostics.headline(r, now), 'All your attendance is sent');
    });

    test('punches waiting, with the oldest time', () {
      final r = DiagReport(at: now, streams: [
        DiagStream(WfDiagnostics.attendanceStream, 3, now.subtract(const Duration(hours: 2))),
        DiagStream('Location points', 40, now.subtract(const Duration(hours: 5))),
      ]);
      expect(WfDiagnostics.headline(r, now), '3 punches waiting to send (oldest 2 h ago)');
      expect(r.unsent, 43);
    });

    test('other records only: total with the oldest of all', () {
      final r = DiagReport(at: now, streams: [
        DiagStream('Location points', 1, now.subtract(const Duration(minutes: 5))),
        DiagStream('Travel', 2, now.subtract(const Duration(days: 2))),
      ]);
      expect(WfDiagnostics.headline(r, now), '3 records waiting to send (oldest 2 days ago)');
      expect(WfDiagnostics.streamLine(r.streams.first, now), 'Location points: 1 waiting (oldest 5 min ago)');
    });

    test('ago wording', () {
      expect(WfDiagnostics.ago(now.subtract(const Duration(seconds: 20)), now), 'just now');
      expect(WfDiagnostics.ago(now.subtract(const Duration(days: 1, hours: 1)), now), '1 day ago');
    });

    test('summary text and JSON hold counts and times only', () {
      final r = DiagReport(
        at: now,
        streams: [DiagStream(WfDiagnostics.attendanceStream, 1, now.subtract(const Duration(hours: 1)))],
        refused: 2,
        damaged: 1,
        version: '1.8.1',
        build: '81',
        lastSync: now.subtract(const Duration(minutes: 30)),
        batteryOptimised: true,
      );
      final t = WfDiagnostics.toText(r, now);
      expect(t, contains('1 punch waiting to send (oldest 1 h ago)'));
      expect(t, contains('Damaged on the phone: 1'));
      expect(t, contains('App: 1.8.1 (81) · prod'));
      expect(t, contains('Last sync: 30 min ago'));
      expect(t, contains('Battery: Battery optimisation is on'));
      final j = jsonEncode(r.toJson());
      for (final bad in ['lat', 'lng', 'token', 'password', 'photo']) {
        expect(j.toLowerCase(), isNot(contains(bad)));
      }
      expect(r.toJson()['unsent'], 1);
    });

    test('background restriction is named first', () {
      final r = DiagReport(at: now, streams: const [], batteryOptimised: false, backgroundRestricted: true);
      expect(WfDiagnostics.batteryText(r), 'Background use is restricted');
    });
  });

  group('sign-out warning', () {
    test('owner wording', () {
      expect(WfWipe.unsentText(2, 0),
          startsWith("2 records haven't been sent yet. Connect to the internet and wait for them to send before signing out."));
    });
  });

  group('battery guide', () {
    test('only while restricted, at most once a week', () {
      expect(BatteryGuide.shouldShow(restricted: false, now: now), isFalse);
      expect(BatteryGuide.shouldShow(restricted: true, now: now), isTrue);   // first clock-in
      expect(BatteryGuide.shouldShow(restricted: true, lastShown: now.subtract(const Duration(days: 6)), now: now), isFalse);
      expect(BatteryGuide.shouldShow(restricted: true, lastShown: now.subtract(const Duration(days: 7)), now: now), isTrue);
    });

    test('brand tips for the named phones', () {
      expect(brandFamily('INFINIX MOBILITY LIMITED', 'Infinix'), BrandFamily.transsion);
      expect(KeepRunningGuide.stepsForFamily(BrandFamily.transsion).$2.first.en, contains('Phone Master'));
      expect(KeepRunningGuide.stepsForFamily(BrandFamily.xiaomi).$2.first.en, contains('Autostart'));
      expect(KeepRunningGuide.stepsForFamily(BrandFamily.samsung).$2.map((s) => s.en).join(), contains('Never sleeping apps'));
      expect(brandFamily('realme', 'realme'), BrandFamily.oppo);
      expect(brandFamily('vivo', 'vivo'), BrandFamily.vivo);
    });

    testWidgets('guide fits 320 dp at 1.3× text', (tester) async {
      tester.view.physicalSize = const Size(320 * 3, 900 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(320, 900), textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: BatteryGuideBody(backgroundRestricted: false, close: () {}),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text(BatteryGuide.message), findsOneWidget);
      expect(find.text('Allow'), findsOneWidget);
    });
  });
}
