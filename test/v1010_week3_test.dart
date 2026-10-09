import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/location_accuracy_indicator_service.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_sync_scheduler.dart';

// v10.10 (audit week 3): one sync scheduler; the accuracy badge reads the tracker's last fix.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('accuracy badge', () {
    test('never opens a GPS request of its own', () {
      final src = File('lib/Services/location_accuracy_indicator_service.dart').readAsStringSync();
      expect(src.contains('getPositionStream'), isFalse);
      expect(src.contains('getCurrentPosition'), isFalse);
      expect(src.contains('getLastKnownPosition'), isFalse);
    });

    test('reads the accuracy of a fresh stored fix', () {
      final now = DateTime(2026, 10, 9, 12);
      final raw = jsonEncode({'lat': 31.5, 'lng': 74.3, 'acc': 12.5, 'mock': false,
        'atMs': now.subtract(const Duration(seconds: 30)).millisecondsSinceEpoch});
      expect(LocationAccuracyIndicator.accuracyOf(raw, now), 12.5);
    });

    test('a stale, missing or broken fix shows as waiting', () {
      final now = DateTime(2026, 10, 9, 12);
      final old = jsonEncode({'acc': 8, 'atMs': now.subtract(const Duration(minutes: 3)).millisecondsSinceEpoch});
      expect(LocationAccuracyIndicator.accuracyOf(old, now), isNull);
      expect(LocationAccuracyIndicator.accuracyOf(null, now), isNull);
      expect(LocationAccuracyIndicator.accuracyOf('x', now), isNull);
      expect(LocationAccuracyIndicator.accuracyOf(jsonEncode({'acc': 0, 'atMs': now.millisecondsSinceEpoch}), now), isNull);
    });
  });

  group('sync scheduler', () {
    setUp(WfSyncScheduler.resetForTest);
    tearDown(WfSyncScheduler.resetForTest);

    test('order: clock-ins, clock-outs, home card, outbox', () {
      expect(
        WfSyncScheduler.orderOf({'outbox': WfSyncOrder.outbox, 'home-card': WfSyncOrder.homeCard,
          'attendance-out': WfSyncOrder.clockOut, 'attendance-in': WfSyncOrder.clockIn}),
        ['attendance-in', 'attendance-out', 'home-card', 'outbox'],
      );
    });

    test('runs every task once in order; a failing task does not stop the rest', () async {
      final log = <String>[];
      WfSyncScheduler.register('b', 20, () async => log.add('b'));
      WfSyncScheduler.register('a', 10, () async { log.add('a'); throw StateError('x'); });
      WfSyncScheduler.register('c', 30, () async => log.add('c'));
      await WfSyncScheduler.runNow('test');
      expect(log, ['a', 'b', 'c']);
    });

    test('a call during a run never overlaps it; it queues exactly one more run', () async {
      var active = 0, maxActive = 0, runs = 0;
      WfSyncScheduler.register('t', 1, () async {
        active++; runs++;
        if (active > maxActive) maxActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        active--;
      });
      final first = WfSyncScheduler.runNow('a');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await WfSyncScheduler.runNow('b');
      await WfSyncScheduler.runNow('c');
      await first;
      expect(maxActive, 1);
      expect(runs, 2);
    });
  });
}
