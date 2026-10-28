// Monitoring rebuild (owner 29 Oct; agreed with Work-Force): APP-1 network category, APP-3a report
// context, APP-3b "at least N" cap counts, stable fingerprints across builds.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_action.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_error_reporter.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_errors.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_perf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('APP-1 network category', () {
    test('gateway answers, handshake, timeout, host lookup, reset', () {
      expect(WfErrors.networkCode(status: 502), 'NET_GATEWAY_502');
      expect(WfErrors.networkCode(status: 525), 'NET_GATEWAY_525');
      expect(WfErrors.networkCode(status: 500), isNull);
      expect(WfErrors.networkCode(error: 'HTTP 502'), 'NET_GATEWAY_502');
      expect(WfErrors.networkCode(error: const HandshakeException('CERTIFICATE_VERIFY_FAILED')), 'NET_HANDSHAKE');
      expect(WfErrors.networkCode(error: const SocketException('ssl: HandshakeException')), 'NET_HANDSHAKE');
      expect(WfErrors.networkCode(error: TimeoutException('x'), fromApi: true), 'NET_TIMEOUT');
      expect(WfErrors.networkCode(error: const SocketException('timeout')), 'NET_TIMEOUT');
      expect(WfErrors.networkCode(error: const SocketException("Failed host lookup: 'gps.metaxperts.net'")), 'NET_DNS');
      expect(WfErrors.networkCode(error: const SocketException('Connection reset by peer')), 'NET_RESET');
      expect(WfErrors.networkCode(error: http.ClientException('Connection closed while receiving data')), 'NET_RESET');
    });

    test('not network: a server answer, a crash, a database / start-up timeout', () {
      expect(WfErrors.networkCode(error: const WfApiError(409, 'CLOCKIN_CLOSED', 'x')), isNull);
      expect(WfErrors.networkCode(error: StateError('Null check operator used on a null value')), isNull);
      expect(WfErrors.networkCode(error: TimeoutException('db open')), isNull);
    });

    test('a report of a connection failure goes as category network with the NET_ code', () {
      final i = WfErrorReporter.buildItem(const SocketException('Connection refused'), category: 'ui', apiPath: '/live');
      expect([i['category'], i['code']], ['network', 'NET_RESET']);
      final g = WfErrorReporter.buildItem('HTTP 502', category: 'api', apiPath: '/home', httpStatus: 502, code: 'HTTP_502');
      expect([g['category'], g['code']], ['network', 'NET_GATEWAY_502']);
      final c = WfErrorReporter.buildItem(StateError('boom'), category: 'crash');
      expect(c['category'], 'crash');
    });

    test('fingerprint has no line numbers: the same problem keeps its group across builds', () {
      String fp(int line) => WfErrors.fingerprint(category: 'ui', type: 'TypeError', message: 'Null check',
          stack: '#0      HomeScreen.build (package:${WfErrors.appPackage}/Screens/home_screen.dart:$line:12)\n'
              '#1      X.y (package:${WfErrors.appPackage}/Screens/x.dart:${line + 5}:3)');
      expect(fp(120), fp(388));
      expect(WfErrors.fingerprint(category: 'ui', type: 'TypeError', stack: '#0 A.b (package:${WfErrors.appPackage}/a.dart:1:1)'),
          isNot(WfErrors.fingerprint(category: 'ui', type: 'TypeError', stack: '#0 A.c (package:${WfErrors.appPackage}/a.dart:1:1)')));
    });
  });

  group('APP-3a report context', () {
    setUp(WfAction.reset);

    test('action vocabulary fits the agreed pattern', () {
      expect(WfAction.make('open', 'visit_form'), 'open:visit_form');
      expect(WfAction.make('tap', 'Bad Key'), isNull);
      expect(WfAction.make('click', 'home'), isNull);
      expect(WfAction.make('tap', null), isNull);
      expect(WfAction.userFeatures.every((f) => WfAction.make('submit', f) != null), isTrue);
    });

    test('the employee\'s last action in front; auto:<feature> in the background; background work never replaces it', () {
      WfAction.note('open', 'home');
      WfAction.feature('heartbeat');
      expect(WfAction.last, 'open:home');
      WfAction.feature('clock_in');
      expect(WfAction.last, 'submit:clock_in');
      expect(WfAction.actionFor(inFront: true, last: WfAction.last), 'submit:clock_in');
      expect(WfAction.actionFor(inFront: false, last: WfAction.last, feature: 'location_upload'), 'auto:location_upload');
      expect(WfAction.actionFor(inFront: false, last: null), 'auto:background');
    });

    test('fields: screenKey, action, online, network, occurredAtServer (phone − offset)', () {
      final c = WfErrorReporter.contextOf(screenKey: 'home', action: 'tap:home', network: 'mobile', offsetMs: 90000,
          now: DateTime.utc(2026, 10, 29, 9, 0, 0));
      expect(c, {'screenKey': 'home', 'action': 'tap:home', 'online': true, 'network': 'mobile',
          'occurredAtServer': '2026-10-29T08:58:30.000Z'});
      final off = WfErrorReporter.contextOf(action: 'auto:background', network: 'none', now: DateTime.utc(2026, 10, 29));
      expect([off['online'], off['occurredAtServer'], off['screenKey']], [false, null, null]);
    });

    test('a server before 1.18 refuses "network": the report is sent once more in the old shape', () async {
      final dir = await Directory.systemTemp.createTemp('wf_errors_1029');
      SharedPreferences.setMockInitialValues({});
      WfErrorReporter.debugDir = dir;
      WfErrorReporter.debugNoSend = true;
      WfErrorReporter.resetForTest();
      final item = WfErrorReporter.buildItem(const SocketException('Connection refused'), apiPath: '/live',
          context: WfErrorReporter.contextOf(screenKey: 'home', action: 'tap:home', network: 'wifi', now: DateTime.utc(2026, 10, 29)));
      await WfErrorReporter.enqueue(item);
      final sent = <Map>[];
      WfErrorReporter.debugPost = (path, body) async {
        final one = ((body as Map)['errors'] as List).single as Map;
        sent.add(one);
        if (one['category'] == 'network') return http.Response('{"code":"VALIDATION_FAILED"}', 400);
        return http.Response(jsonEncode({'accepted': [one['clientRef']]}), 201);
      };
      await WfErrorReporter.flush();
      expect(sent.map((e) => e['category']), ['network', 'api']);
      expect(sent.last.containsKey('screenKey'), isFalse);
      expect(sent.last['code'], 'NET_RESET');
      expect(dir.listSync(), isEmpty);
      WfErrorReporter.debugPost = null;
      await dir.delete(recursive: true);
    });
  });

  group('APP-3b cap counts ("at least N")', () {
    test('dropped events counted per build / hour / kind and sent once the hour is over', () {
      Map<String, dynamic> ev(int m, String kind) => {'clientRef': '$kind$m', 'kind': kind,
          'at': DateTime.utc(2026, 10, 29, 8, m).toIso8601String(), 'durationMs': 6000, 'v': '8.7.0', 'b': 83};
      final all = [for (var m = 0; m < 5; m++) ev(m, 'frozen'), ev(10, 'slow_call')];
      // the cap is per hour over all kinds: the newest 3 (slow_call 08:10, frozen 08:04, 08:03) stay
      expect(WfPerf.droppedBy(all, 3), {'8.7.0|83|2026-10-29T08:00:00.000Z|frozen': 3});
      final now = DateTime.utc(2026, 10, 29, 9, 10);
      final p = WfPerf.pack({}, WfPerf.capEvents(all, 3), now, capped: WfPerf.droppedBy(all, 3));
      final b = p.batches.single;
      expect(b['capped'], [{'from': '2026-10-29T08:00:00.000Z', 'kind': 'frozen', 'dropped': 3}]);
      expect((b['events'] as List).length, 3);
      // this hour: events and cap counts wait
      final p2 = WfPerf.pack({}, [ev(1, 'frozen')..['at'] = '2026-10-29T09:05:00.000Z'], now,
          capped: {'8.7.0|83|2026-10-29T09:00:00.000Z|frozen': 4});
      expect(p2.batches, isEmpty);
      expect(p2.openEvents.length, 1);
      expect(p2.openCapped.values.single, 4);
    });
  });
}
