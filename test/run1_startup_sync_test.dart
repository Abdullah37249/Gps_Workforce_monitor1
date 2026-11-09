import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_sync_scheduler.dart';
import 'package:GPS_Workforce_Monitor/main.dart' show bootLine;
import 'package:GPS_Workforce_Monitor/ui/sync_streams.dart';

// Test run 1: G12 (start-up timing), S7 (every counted queue is sent), Work-Force #21
// (a queued clock-in goes before the location points).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Work-Force #21: attendance before points', () {
    setUp(WfSyncScheduler.resetForTest);
    tearDown(WfSyncScheduler.resetForTest);

    void registerAll(List<String> log) {
      WfSyncScheduler.register('attendance-in', WfSyncOrder.clockIn, () async => log.add('in'));
      WfSyncScheduler.register('attendance-out', WfSyncOrder.clockOut, () async => log.add('out'));
      WfSyncScheduler.register('home-card', WfSyncOrder.homeCard, () async => log.add('home'));
      WfSyncScheduler.register('queues', WfSyncOrder.queues, () async => log.add('queues'));
      WfSyncScheduler.register('outbox', WfSyncOrder.outbox, () async => log.add('outbox'));
    }

    test('clock-in waiting: points held during attendance, sent right after it', () async {
      final log = <String>[];
      WfSyncScheduler.clockInWaiting = () async => true;
      WfSyncScheduler.holdPoints = (hold) async => log.add(hold ? 'hold' : 'release');
      WfSyncScheduler.sendPoints = () async => log.add('points');
      registerAll(log);
      await WfSyncScheduler.runNow('online');
      await Future<void>.delayed(Duration.zero);
      expect(log.indexOf('hold'), 0);
      expect(log.indexOf('in'), lessThan(log.indexOf('release')));
      expect(log.indexOf('out'), lessThan(log.indexOf('release')));
      expect(log.indexOf('release'), lessThan(log.indexOf('home')));
      expect(log, contains('points'));
      expect(log.where((e) => e == 'release').length, 1);
    });

    test('no clock-in waiting: the hold is let go before attendance runs', () async {
      final log = <String>[];
      WfSyncScheduler.clockInWaiting = () async => false;
      WfSyncScheduler.holdPoints = (hold) async => log.add(hold ? 'hold' : 'release');
      WfSyncScheduler.sendPoints = () async => log.add('points');
      registerAll(log);
      await WfSyncScheduler.runNow('periodic');
      await Future<void>.delayed(Duration.zero);
      expect(log.take(2), ['hold', 'release']);
      expect(log, isNot(contains('points')));   // periodic: the home card drains the points
      expect(log.sublist(2), ['in', 'out', 'home', 'queues', 'outbox']);
    });

    test('a failing attendance task still lets the points go', () async {
      final log = <String>[];
      WfSyncScheduler.clockInWaiting = () async => true;
      WfSyncScheduler.holdPoints = (hold) async => log.add(hold ? 'hold' : 'release');
      WfSyncScheduler.register('attendance-in', WfSyncOrder.clockIn, () async => throw StateError('x'));
      await WfSyncScheduler.runNow('online');
      expect(log, ['hold', 'release']);
    });

    test('a task that never finishes does not stop the tasks after it', () async {
      final log = <String>[];
      WfSyncScheduler.clockInWaiting = () async => false;
      WfSyncScheduler.holdPoints = (hold) async {};
      WfSyncScheduler.taskLimit = const Duration(milliseconds: 20);
      addTearDown(() => WfSyncScheduler.taskLimit = const Duration(minutes: 5));
      WfSyncScheduler.register('attendance-in', WfSyncOrder.clockIn, () => Completer<void>().future);
      WfSyncScheduler.register('outbox', WfSyncOrder.outbox, () async => log.add('outbox'));
      await WfSyncScheduler.runNow('online');
      expect(log, ['outbox']);
      await WfSyncScheduler.runNow('online');   // not stuck: a later run still works
      expect(log, ['outbox', 'outbox']);
    });

    test('no attendance task registered: no hold at all', () async {
      final log = <String>[];
      WfSyncScheduler.holdPoints = (hold) async => log.add(hold ? 'hold' : 'release');
      WfSyncScheduler.register('outbox', WfSyncOrder.outbox, () async => log.add('outbox'));
      await WfSyncScheduler.runNow('online');
      expect(log, ['outbox']);
    });

    test('lease text names its owner and the end time the tracker reads', () {
      final until = DateTime.fromMillisecondsSinceEpoch(1760000000000);
      final m = jsonDecode(WfSyncScheduler.leaseValue(until)) as Map;
      expect(m['owner'], WfSyncScheduler.leaseOwner);
      expect(m['until'], 1760000000000);
      expect(WfSyncScheduler.isAttendance(WfSyncOrder.clockIn), isTrue);
      expect(WfSyncScheduler.isAttendance(WfSyncOrder.clockOut), isTrue);
      expect(WfSyncScheduler.isAttendance(WfSyncOrder.homeCard), isFalse);
    });

    test('order: the other queues after the home card, before the signed-out stores', () {
      expect(
        WfSyncScheduler.orderOf({'outbox': WfSyncOrder.outbox, 'queues': WfSyncOrder.queues,
          'home-card': WfSyncOrder.homeCard, 'attendance-in': WfSyncOrder.clockIn}),
        ['attendance-in', 'home-card', 'queues', 'outbox'],
      );
    });
  });

  group('S7: queue length of either stored form', () {
    test('string list, JSON text, empty and other values', () {
      expect(SyncStreams.queueLength(['a', 'b']), 2);
      expect(SyncStreams.queueLength('[{"x":1},{"x":2},{"x":3}]'), 3);   // clockin_validation_queue_v1
      expect(SyncStreams.queueLength('[]'), 0);
      expect(SyncStreams.queueLength(null), 0);
      expect(SyncStreams.queueLength('not json'), 0);
      expect(SyncStreams.queueLength('[broken'), 0);
      expect(SyncStreams.queueLength(true), 0);
    });
  });

  group('G12: start-up timing lines', () {
    test('time since launch and step time', () {
      expect(bootLine('Firebase', 1234, 812), '[BOOT] +1234 ms Firebase (812 ms)');
      expect(bootLine('first Home frame', 2100), '[BOOT] +2100 ms first Home frame');
    });
  });
}
