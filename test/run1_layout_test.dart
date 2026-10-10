// v10.10 — test run 1, area "layout" (G8): the brand auto-start screens the "Keep the app running"
// guide opens, and the AndroidManifest <queries> that let Android 11+ see those apps.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/ui/keep_running_guide.dart';

void main() {
  group('Keep the app running: auto-start screens (G8)', () {
    test('each brand gets its own screens, most likely first', () {
      expect(KeepRunningGuide.autoStartScreens('TECNO', 'TECNO').first,
          ('com.transsion.phonemaster', 'com.cyin.himgr.autostart.AutoStartActivity'));
      expect(KeepRunningGuide.autoStartScreens('INFINIX MOBILITY LIMITED', 'Infinix').first.$1, 'com.transsion.phonemaster');
      expect(KeepRunningGuide.autoStartScreens('Xiaomi', 'Redmi').first.$1, 'com.miui.securitycenter');
      expect(KeepRunningGuide.autoStartScreens('OPPO', 'OPPO').map((e) => e.$1), contains('com.coloros.safecenter'));
      expect(KeepRunningGuide.autoStartScreens('realme', 'realme').map((e) => e.$1), contains('com.oplus.safecenter'));
      expect(KeepRunningGuide.autoStartScreens('vivo', 'iQOO').first.$1, 'com.iqoo.secure');
      expect(KeepRunningGuide.autoStartScreens('samsung', 'samsung'), isEmpty);
      expect(KeepRunningGuide.autoStartScreen('samsung', 'samsung'), isNull);
    });

    test('every brand with steps but Samsung has an auto-start screen', () {
      for (final b in ['Xiaomi', 'OPPO', 'vivo', 'TECNO', 'Infinix', 'itel']) {
        expect(KeepRunningGuide.stepsFor(b, b), isNotNull, reason: b);
        expect(KeepRunningGuide.autoStartScreens(b, b), isNotEmpty, reason: b);
      }
    });

    test('every package the guide opens is declared under <queries> in the manifest', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      final queries = RegExp(r'<queries>([\s\S]*?)</queries>').firstMatch(manifest)!.group(1)!;
      final pkgs = <String>{
        for (final b in ['Xiaomi', 'OPPO', 'realme', 'OnePlus', 'vivo', 'iQOO', 'TECNO', 'Infinix'])
          ...KeepRunningGuide.autoStartScreens(b, b).map((e) => e.$1),
      };
      for (final p in pkgs) {
        expect(queries, contains('<package android:name="$p" />'), reason: p);
      }
      // A4: the battery optimisation dialog and list can be checked before opening
      expect(queries, contains('android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS'));
      expect(queries, contains('android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS'));
    });
  });
}
