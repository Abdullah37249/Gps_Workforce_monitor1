// Sync audit (20 Oct): the four risks left open by 823dfc7 — shared queue lock, a stuck record
// in a signed-out store, damaged travel / visit items.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_queue_lock.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_refused.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_travel.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_visit_actions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('wfq');
    WfQueueLock.dirOverride = dir.path;
    WfQueueLock.resetForTest();
  });
  tearDown(() {
    WfQueueLock.dirOverride = null;
    WfQueueLock.resetForTest();
    try { dir.deleteSync(recursive: true); } catch (_) {}
  });

  group('WfQueueLock (risk 1: no add lost between the screen and the shift service)', () {
    test('many adds at once: every one is kept, in order', () async {
      await Future.wait([for (var i = 0; i < 30; i++) WfQueueLock.append('q', '$i')]);
      expect(await WfQueueLock.read('q'), [for (var i = 0; i < 30; i++) '$i']);
    });

    test('a remove and an add at once: the add stays', () async {
      SharedPreferences.setMockInitialValues({'q': ['a', 'b']});
      await Future.wait([
        WfQueueLock.edit('q', (l) => l..remove('a')),
        WfQueueLock.append('q', 'c'),
      ]);
      expect(await WfQueueLock.read('q'), ['b', 'c']);
    });

    test('the cap keeps the newest', () async {
      SharedPreferences.setMockInitialValues({'q': ['a', 'b', 'c']});
      expect(await WfQueueLock.append('q', 'd', cap: 3), ['b', 'c', 'd']);
    });

    test('existing queued data is read as it is (format unchanged)', () async {
      SharedPreferences.setMockInitialValues({'q': [jsonEncode({'type': 'X', 'body': {}})]});
      final l = await WfQueueLock.append('q', 'y');
      expect(l.length, 2);
      expect(jsonDecode(l.first), {'type': 'X', 'body': {}});
    });

    test('the other isolate holds the lock: the change waits for it', () async {
      final lock = File('${dir.path}/wf_queue.lock')..createSync();
      var done = false;
      final f = WfQueueLock.append('q', 'x').then((_) => done = true);
      await Future.delayed(const Duration(milliseconds: 150));
      expect(done, isFalse);
      lock.deleteSync();
      await f;
      expect(await WfQueueLock.read('q'), ['x']);
      expect(lock.existsSync(), isFalse);   // released after the change
    });

    test('a stale lock (an isolate killed while holding it) is taken over', () async {
      final lock = File('${dir.path}/wf_queue.lock')..createSync();
      lock.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 1)));
      await WfQueueLock.append('q', 'x').timeout(const Duration(seconds: 2));
      expect(await WfQueueLock.read('q'), ['x']);
    });

    test('a failing change releases the lock', () async {
      await expectLater(WfQueueLock.edit('q', (_) => throw StateError('x')), throwsStateError);
      await WfQueueLock.append('q', 'ok').timeout(const Duration(seconds: 2));
      expect(await WfQueueLock.read('q'), ['ok']);
    });
  });

  group('WfOutbox.waitsBehind (risk 2: a stuck record lets independent ones go)', () {
    Map<String, dynamic> rec(String path, [Map<String, dynamic>? body]) => {'path': path, 'body': body ?? {}};

    test('a clock-out never goes before its stuck clock-in', () {
      expect(WfOutbox.waitsBehind(rec('/attendance/clock-out'), [rec('/attendance/clock-in')]), isTrue);
    });
    test('nothing but a photo upload goes ahead of a stuck clock record', () {
      final stuck = [rec('/attendance/clock-in')];
      expect(WfOutbox.waitsBehind(rec('/events'), stuck), isTrue);
      expect(WfOutbox.waitsBehind(rec('/locations'), stuck), isTrue);
      expect(WfOutbox.waitsBehind({'path': '/files', 'placeholder': 'outbox-file-9-1'}, stuck), isFalse);
    });
    test('the same kind keeps its order', () {
      expect(WfOutbox.waitsBehind(rec('/events'), [rec('/events')]), isTrue);
    });
    test('a record of another kind goes ahead of a stuck one', () {
      expect(WfOutbox.waitsBehind(rec('/attendance/clock-in'), [rec('/events')]), isFalse);
      expect(WfOutbox.waitsBehind(rec('/locations'), [rec('/events')]), isFalse);
    });
    test('a record naming a stuck photo waits', () {
      final photo = {'path': '/files', 'placeholder': 'outbox-file-0-123'};
      expect(WfOutbox.waitsBehind(rec('/attendance/clock-in', {'selfieFileId': 'outbox-file-0-123'}), [photo]), isTrue);
      expect(WfOutbox.waitsBehind(rec('/attendance/clock-in', {'selfieFileId': null}), [photo]), isFalse);
    });
    test('a record naming a stuck record by {ref:} waits', () {
      final checkIn = rec('/crm/check-in', {'clientRef': 'abc'});
      expect(WfOutbox.waitsBehind(rec('/crm/visits/{ref:abc}/check-out'), [checkIn]), isTrue);
    });
    test('the bound is small and positive', () {
      expect(WfOutbox.stuckAfter, inInclusiveRange(2, 10));
    });
  });

  group('damaged travel / visit items (risk 4: listed, removed, never block)', () {
    test('travel: a damaged item is listed as "Damaged on the phone" and removed', () async {
      SharedPreferences.setMockInitialValues({WfTravel.kQueue: ['{not json', jsonEncode({'path': 1})]});
      await WfTravel.syncQueue();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(WfTravel.kQueue), isEmpty);
      final refused = prefs.getStringList(WfRefused.kList) ?? [];
      expect(refused.where((e) => e.contains('Damaged on the phone') && e.contains('Travel')).length, 2);
    });

    test('visits: a damaged item is listed as "Damaged on the phone" and removed', () async {
      SharedPreferences.setMockInitialValues({WfVisitActions.kQueue: ['[1,2', '42']});
      await WfVisitActions.syncQueue();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(WfVisitActions.kQueue), isEmpty);
      final refused = prefs.getStringList(WfRefused.kList) ?? [];
      expect(refused.where((e) => e.contains('Damaged on the phone') && e.contains('Visits')).length, 2);
    });
  });
}
