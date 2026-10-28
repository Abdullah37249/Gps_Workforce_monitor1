// owner (19 Oct, errors): encrypted offline queue, dedupe, cap, batches ≤ 50, reply references,
// the calm error panel in release builds.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_error_reporter.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  var now = DateTime.utc(2026, 10, 19, 9);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'userName': 'Ali Khan'});
    WfVault.debugKey = List<int>.generate(32, (i) => i);
    dir = await Directory.systemTemp.createTemp('wf_errors_test');
    WfErrorReporter.debugDir = dir;
    WfErrorReporter.debugNoSend = true;
    WfErrorReporter.debugPost = null;
    WfErrorReporter.resetForTest();
    now = DateTime.utc(2026, 10, 19, 9);
    WfErrorReporter.clock = () => now;
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('kept encrypted on disk, sanitized', () async {
    await WfErrorReporter.report(StateError('Ali Khan at 31.520370 password=hunter2'), category: 'crash');
    final files = dir.listSync().whereType<File>().toList();
    expect(files.length, 1);
    final raw = files.single.readAsBytesSync();
    expect(WfVault.isSealed(raw), isTrue);
    expect(latin1.decode(raw).contains('StateError'), isFalse);
    final items = await WfErrorReporter.pending();
    final msg = items.single['message'] as String;
    expect(msg.contains('Ali'), isFalse);
    expect(msg.contains('31.520370'), isFalse);
    expect(msg.contains('hunter2'), isFalse);
    expect(items.single['category'], 'crash');
  });

  test('same fingerprint at most once a minute; repeats counted', () async {
    for (var i = 0; i < 5; i++) {
      await WfErrorReporter.report(StateError('boom'));
    }
    expect((await WfErrorReporter.pending()).length, 1);
    now = now.add(const Duration(minutes: 2));
    await WfErrorReporter.report(StateError('boom'));
    final items = await WfErrorReporter.pending();
    expect(items.length, 2);
    expect(items.last['message'], startsWith('(repeated 4× before)'));
  });

  test('cap: oldest dropped and counted', () async {
    for (var i = 0; i < WfErrorReporter.cap + 5; i++) {
      now = now.add(const Duration(seconds: 1));
      await WfErrorReporter.enqueue(WfErrorReporter.buildItem('e$i'));
    }
    expect(dir.listSync().length, WfErrorReporter.cap);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(WfErrorReporter.kDropped), 5);
  });

  test('batches of ≤ 50; accepted removed; reference ids kept', () async {
    for (var i = 0; i < 120; i++) {
      now = now.add(const Duration(seconds: 1));
      await WfErrorReporter.enqueue(WfErrorReporter.buildItem('e$i'));
    }
    final sizes = <int>[];
    String? firstRef;
    WfErrorReporter.debugPost = (path, body) async {
      expect(path, '/errors');
      final list = (body as Map)['errors'] as List;
      sizes.add(list.length);
      final refs = list.map((e) => (e as Map)['clientRef'] as String).toList();
      firstRef = refs.last;
      return http.Response(jsonEncode({'accepted': refs, 'referenceIds': {for (final r in refs) r: 'ERR-AAAAA2'}}), 201);
    };
    await WfErrorReporter.flush();
    expect(sizes, [50, 50, 20]);
    expect(dir.listSync(), isEmpty);
    expect(await WfErrorReporter.referenceFor(firstRef!), 'ERR-AAAAA2');
  });

  test('28 Oct: a refused batch is sent one by one — only the bad report is dropped', () async {
    for (var i = 0; i < 3; i++) {
      now = now.add(const Duration(seconds: 1));
      await WfErrorReporter.enqueue(WfErrorReporter.buildItem('e$i'));
    }
    final sizes = <int>[];
    WfErrorReporter.debugPost = (path, body) async {
      final list = (body as Map)['errors'] as List;
      sizes.add(list.length);
      if (list.any((e) => '${(e as Map)['message']}'.contains('e1'))) return http.Response('{"code":"VALIDATION_FAILED"}', 400);
      return http.Response(jsonEncode({'accepted': [for (final e in list) (e as Map)['clientRef']]}), 201);
    };
    await WfErrorReporter.flush();
    expect(sizes, [3, 1, 1, 1]);
    expect(dir.listSync(), isEmpty);   // two accepted, the bad one dropped
  });

  test('server down: kept for later', () async {
    await WfErrorReporter.enqueue(WfErrorReporter.buildItem('x'));
    WfErrorReporter.debugPost = (p, b) async => http.Response('{"code":"INTERNAL_ERROR"}', 503);
    await WfErrorReporter.flush();
    expect(dir.listSync().length, 1);
  });

  test('reply mapping', () {
    expect(WfErrorReporter.referenceIds({'accepted': ['a'], 'referenceIds': {'a': 'ERR-ABC234'}}), {'a': 'ERR-ABC234'});
    expect(WfErrorReporter.accepted({'accepted': ['a', 'b']}), {'a', 'b'});
    expect(WfErrorReporter.referenceIds('nope'), isEmpty);
  });

  testWidgets('release: a failing widget shows the calm panel, never the error box', (t) async {
    final old = ErrorWidget.builder;
    WfErrorReporter.installErrorWidget(release: true);
    final oldOnError = FlutterError.onError;
    FlutterError.onError = (_) {};
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (_) => throw StateError('secret /srv/x.js')))));
    FlutterError.onError = oldOnError;
    expect(find.textContaining('Something went wrong on this screen. Please go back and try again. Reference ID: ERR-'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    ErrorWidget.builder = old;
  });
}
