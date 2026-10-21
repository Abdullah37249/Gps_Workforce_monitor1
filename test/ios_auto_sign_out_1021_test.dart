// 21 Oct (iPhone 12, prod): no sign-out from a stale pending flag after an app update; /events
// sources are always mapped to the server's enum (also in bodies replayed from a kept store).
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_outbox.dart';

void main() {
  group('pending sign-out flag', () {
    test('valid only with a reason, set by this build', () {
      expect(WfApi.pendingSignOutValid(why: 'command SIGN_OUT (push)', build: '42', currentBuild: '42'), isTrue);
    });
    test('flag from before an app update is stale', () {
      expect(WfApi.pendingSignOutValid(why: 'command SIGN_OUT (push)', build: '41', currentBuild: '42'), isFalse);
    });
    test('flag without reason / build (older build) is stale', () {
      expect(WfApi.pendingSignOutValid(why: null, build: null, currentBuild: '42'), isFalse);
      expect(WfApi.pendingSignOutValid(why: '', build: '42', currentBuild: '42'), isFalse);
      expect(WfApi.pendingSignOutValid(why: 'x', build: '42', currentBuild: null), isFalse);
    });
  });

  group('event source', () {
    test('unknown source is mapped, never sent as is', () {
      for (final bad in ['push', 'ios', 'app_measured_x', 'heartbeat', '']) {
        final e = WfApi.wireSafeEvent({'type': 'NET_STATE', 'source': bad});
        expect(WfApi.wireSources, contains(e['source']), reason: bad);
      }
    });
    test('valid / alias sources kept', () {
      expect(WfApi.wireSafeEvent({'type': 'X1', 'source': 'OS_CALLBACK'})['source'], 'os_callback');
      expect(WfApi.wireSafeEvent({'type': 'X1', 'source': 'os'})['source'], 'os_callback');
      expect(WfApi.wireSafeEvent({'type': 'X1', 'source': 'inferred'})['source'], 'inferred');
    });
    test('a kept store body is made wire-safe on replay', () {
      final b = WfOutbox.wireSafeEventsBody({
        'events': [
          {'type': 'net_weak', 'source': 'app_measured', 'data': null},
          {'type': 'ROOT', 'source': 'native'},
        ]
      }) as Map;
      final ev = b['events'] as List;
      expect(ev[0]['source'], 'poll');
      expect(WfApi.wireSources, contains(ev[1]['source']));
      expect(ev[0]['type'], 'NET_WEAK');
    });
    test('non-events bodies untouched', () {
      expect(WfOutbox.wireSafeEventsBody({'points': []}), {'points': []});
    });
  });
}
