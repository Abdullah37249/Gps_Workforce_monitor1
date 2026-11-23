// Build 96 (LABLI1, owner 22 Nov): save first, one keep-alive connection, back-online sends,
// failure stage / IP family, no reports from a signed-out phone, My shops / My visits.
import 'dart:async';
import 'dart:io';

import 'package:GPS_Workforce_Monitor/Screens/FieldOps/fo_widgets.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_field_ops.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_http.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_state.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_perf.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Docs extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String dir;
  _Docs(this.dir);
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('A: save first, send in the background', () {
    late Directory tmp;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tmp = await Directory.systemTemp.createTemp('wf96');
      PathProviderPlatform.instance = _Docs(tmp.path);
      WfFieldOps.debugNoQueueSync = true;
      WfFieldOps.liveWait = const Duration(milliseconds: 200);
    });
    tearDown(() async {
      WfFieldOps.debugSendNow = null;
      WfFieldOps.liveWait = const Duration(seconds: 8);
      try { await tmp.delete(recursive: true); } catch (_) {}
    });

    Future<int> queued() => WfFieldOps.count();

    test('a quick answer: shown as sent, nothing left on the phone', () async {
      WfFieldOps.debugSendNow = (k, p, b) async => const FoResult.sent({'id': 's1', 'status': 'pending'});
      final r = await WfFieldOps.localFirstForTest('shop', '/field-ops/shops', {'clientRef': 'c1', 'name': 'A'});
      expect(r.queued, isFalse);
      expect(r.answer?['id'], 's1');
      expect(await queued(), 0);
    });

    test('the item is on the phone BEFORE the send starts (never lost if the app is killed)', () async {
      var seen = -1;
      WfFieldOps.debugSendNow = (k, p, b) async {
        seen = await queued();
        return const FoResult.sent({'id': 'v1'});
      };
      await WfFieldOps.localFirstForTest('visit', '/field-ops/visits', {'clientRef': 'c2'});
      expect(seen, 1);
    });

    test('a slow link: the form gets "saved" after liveWait; the late success removes the item', () async {
      final gate = Completer<void>();
      WfFieldOps.debugSendNow = (k, p, b) async {
        await gate.future;
        return const FoResult.sent({'id': 'v2'});
      };
      final r = await WfFieldOps.localFirstForTest('visit', '/field-ops/visits', {'clientRef': 'c3'});
      expect(r.queued, isTrue);
      expect(await queued(), 1);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await queued(), 0);
    });

    test('no network: kept, marked tried, so the queue sends it as offline', () async {
      WfFieldOps.debugSendNow = (k, p, b) async => throw const SocketException('down');
      final r = await WfFieldOps.localFirstForTest('visit', '/field-ops/visits', {'clientRef': 'c4'});
      expect(r.queued, isTrue);
      final items = await WfFieldOps.queuedItems();
      expect(items.single['tried'], isTrue);
      expect(WfFieldOps.sendsLate(items.single, DateTime.now()), isTrue);
    });

    test('a refusal while the form waits: shown in the form, item removed (as before)', () async {
      WfFieldOps.debugSendNow = (k, p, b) async => throw const WfApiError(409, 'OUTSIDE_SHOP_RADIUS', 'Too far');
      await expectLater(WfFieldOps.localFirstForTest('visit', '/field-ops/visits', {'clientRef': 'c5'}),
          throwsA(isA<WfApiError>()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await queued(), 0);
    });

    test('a refusal after the form closed: removed and listed as not accepted', () async {
      final gate = Completer<void>();
      WfFieldOps.debugSendNow = (k, p, b) async {
        await gate.future;
        throw const WfApiError(400, 'VALIDATION_FAILED', 'Name missing');
      };
      final r = await WfFieldOps.localFirstForTest('shop', '/field-ops/shops', {'clientRef': 'c6', 'name': 'B'});
      expect(r.queued, isTrue);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(await queued(), 0);
      expect(await WfFieldOps.takeRefused(), ['Shop "B": Name missing']);
    });

    test('server busy (5xx) / storage full: kept for the queue, never dropped', () async {
      WfFieldOps.debugSendNow = (k, p, b) async => throw const WfApiError(503, 'HTTP_503', 'Busy');
      final r = await WfFieldOps.localFirstForTest('fo_order', '/field-ops/orders', {'clientRef': 'c7'});
      expect(r.queued, isTrue);
      expect(await queued(), 1);
    });
  });

  group('offline flag of a queued record (the breaks rule)', () {
    final now = DateTime.utc(2026, 11, 22, 10);
    test('saved first and sent within 2 min: online', () {
      expect(WfFieldOps.sendsLate({'tried': false, 'createdAt': now.subtract(const Duration(seconds: 50)).toIso8601String()}, now), isFalse);
    });
    test('sent more than 2 min after it was made, or after a failed try: offline', () {
      expect(WfFieldOps.sendsLate({'tried': false, 'createdAt': now.subtract(const Duration(minutes: 3)).toIso8601String()}, now), isTrue);
      expect(WfFieldOps.sendsLate({'tried': true, 'createdAt': now.toIso8601String()}, now), isTrue);
    });
    test('items queued by older builds (no "tried") were all queued after a failure', () {
      expect(WfFieldOps.sendsLate({'createdAt': now.toIso8601String()}, now), isTrue);
    });
    test('scope: Add shop, visit, order', () {
      expect(WfFieldOps.localFirstKinds, {'shop', 'visit', 'fo_order'});
    });
    test('final refusal vs try again later', () {
      expect(WfFieldOps.isFinalRefusal(const WfApiError(409, 'OUTSIDE_SHOP_RADIUS', '')), isTrue);
      expect(WfFieldOps.isFinalRefusal(const WfApiError(500, 'HTTP_500', '')), isFalse);
      expect(WfFieldOps.isFinalRefusal(const WfApiError(409, 'STORAGE_FULL', '')), isFalse);
    });
  });

  group('B: one keep-alive connection, retry on a new one', () {
    test('safe to send again at once: GETs and bodies with a clientRef', () {
      expect(WfHttp.repeatable('GET', null), isTrue);
      expect(WfHttp.repeatable('POST', {'clientRef': 'x'}), isTrue);
      expect(WfHttp.repeatable('POST', {'name': 'x'}), isFalse);
      expect(WfHttp.repeatable('POST', {'clientRef': ''}), isFalse);
      expect(WfHttp.repeatable('PUT', null), isFalse);
    });
    test('limits: 10 s to connect, 25 s for the reply, idle 15 s', () {
      expect(WfHttp.connectTimeout, const Duration(seconds: 10));
      expect(WfHttp.replyTimeout, const Duration(seconds: 25));
      expect(WfHttp.idleTimeout, const Duration(seconds: 15));
    });
    test('one shared client; a reset gives a new one', () {
      final a = WfHttp.client;
      expect(identical(a, WfHttp.client), isTrue);
      WfHttp.reset();
      expect(identical(a, WfHttp.client), isFalse);
    });
  });

  group('C: where a call broke, v4 / v6', () {
    test('stages', () {
      expect(WfHttp.stageOf(const SocketException('Failed host lookup: \'gps.metaxperts.net\'')), 'dns');
      expect(WfHttp.stageOf(SocketException('Connection timed out', address: InternetAddress('2606:4700::1'))), 'connect');
      expect(WfHttp.stageOf(const SocketException('Connection refused')), 'connect');
      expect(WfHttp.stageOf(const HandshakeException('Handshake error in client')), 'tls');
      expect(WfHttp.stageOf(TimeoutException('x')), 'response');
      expect(WfHttp.stageOf(http.ClientException('Connection closed while receiving data')), 'response');
    });
    test('family of the address that failed', () {
      expect(WfHttp.familyOf(SocketException('t', address: InternetAddress('2606:4700::1'))), 'v6');
      expect(WfHttp.familyOf(SocketException('t', address: InternetAddress('104.21.1.1'))), 'v4');
      expect(WfHttp.familyOf(TimeoutException('x')), isNull);
    });
    test('detail sent only while the server takes it (perf.callDetail)', () {
      expect(PerfRules.of({'perf': {'enabled': true}}).callDetail, isFalse);
      expect(PerfRules.of({'perf': {'enabled': true, 'callDetail': true}}).callDetail, isTrue);
      expect(WfPerf.callDetail(stage: 'connect', family: 'v6', carrier: ' Zong ', ipv6: true),
          {'failStage': 'connect', 'ipFamily': 'v6', 'carrier': 'Zong', 'ipv6': true});
      expect(WfPerf.callDetail(stage: 'dns'), {'failStage': 'dns'});
      expect((WfPerf.callDetail(stage: 'tls', carrier: 'x' * 80)['carrier'] as String).length, 60);
      expect(WfPerf.kinds, contains('failed_call'));
    });
    test('carrier / IPv6 are read from the native facts but not put in NET_STATE', () {
      final f = NetFacts.fromMap({'transport': 'cellular', 'carrier': 'Jazz', 'ipv6': true});
      expect(f.carrier, 'Jazz');
      expect(f.ipv6, isTrue);
      expect(f.toObserved().containsKey('carrier'), isFalse);
      expect(f.toObserved().containsKey('ipv6'), isFalse);
    });
  });

  group('B: back online = send what waits', () {
    var runs = 0;
    setUp(() {
      WfNetMonitor.resetForTest();
      runs = 0;
      WfNetMonitor.onBackOnline = () => runs++;
    });
    tearDown(() => WfNetMonitor.onBackOnline = null);

    test('Work-Force answers again after failures', () {
      WfNetMonitor.noteRequest(error: TimeoutException('x'));
      WfNetMonitor.noteRequest(status: 200);
      expect(runs, 1);
      WfNetMonitor.noteRequest(status: 200);   // no failure before: nothing new
      expect(runs, 1);
    });
    test('a new usable network', () {
      WfNetMonitor.feedForTest({'transport': 'cellular', 'validated': true, 'at': '2026-11-22T10:00:00Z'});
      expect(runs, 1);
    });
    test('at most every 30 s', () {
      final t = DateTime(2026, 11, 22, 10);
      expect(WfNetMonitor.backOnlineDue(null, t), isTrue);
      expect(WfNetMonitor.backOnlineDue(t, t.add(const Duration(seconds: 10))), isFalse);
      expect(WfNetMonitor.backOnlineDue(t, t.add(const Duration(seconds: 30))), isTrue);
    });
  });

  test('E: speed / usage reports only while signed in', () {
    expect(WfApi.reportsAllowed(hasToken: true, authExpired: false, pendingSignOut: false), isTrue);
    expect(WfApi.reportsAllowed(hasToken: false, authExpired: false, pendingSignOut: false), isFalse);
    expect(WfApi.reportsAllowed(hasToken: true, authExpired: true, pendingSignOut: false), isFalse);
    expect(WfApi.reportsAllowed(hasToken: true, authExpired: false, pendingSignOut: true), isFalse);
  });

  group('D: My visits quick ranges', () {
    final today = DateTime(2026, 11, 22);
    test('today, yesterday, the last 7 days', () {
      expect(foQuickRange(0, today), (today, today));
      expect(foQuickRange(1, today), (DateTime(2026, 11, 21), DateTime(2026, 11, 21)));
      expect(foQuickRange(2, today), (DateTime(2026, 11, 16), today));
    });
    test('the chip for a range; -1 for one picked in the boxes', () {
      expect(foQuickIndex(today, today, today), 0);
      expect(foQuickIndex(DateTime(2026, 11, 21), DateTime(2026, 11, 21), today), 1);
      expect(foQuickIndex(DateTime(2026, 11, 16), today, today), 2);
      expect(foQuickIndex(DateTime(2026, 11, 19), DateTime(2026, 11, 19), today), -1);
    });
  });
}
