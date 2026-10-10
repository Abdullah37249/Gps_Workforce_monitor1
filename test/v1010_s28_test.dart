import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_evidence.dart';
import 'package:GPS_Workforce_Monitor/ui/app_busy.dart';

// MOBILE_API §28: trusted time placement, UI_STUCK per-event codes, spinner trigger.
void main() {
  test('anchor carries its bootId', () {
    final e = WfEvidence.build({'bootId': '7', 'elapsedMs': 5000},
        {'bootId': '7', 'elapsedMs': 1000, 'serverTime': '2026-10-09T12:00:00.000Z'});
    expect(e['anchor'], {'serverTime': '2026-10-09T12:00:00.000Z', 'elapsedMs': 1000, 'bootId': '7'});
  });

  test('anchor from another boot is not used', () {
    final e = WfEvidence.build({'bootId': '8', 'elapsedMs': 5000},
        {'bootId': '7', 'elapsedMs': 1000, 'serverTime': '2026-10-09T12:00:00.000Z'});
    expect(e.containsKey('anchor'), isFalse);
  });

  test('evidence moves from data to the event item (a break is a punch: timeEvidence)', () {
    final out = WfEvidence.liftToItem({
      'type': 'BREAK_START',
      'data': {'breakType': 'lunch', 'evidence': {'bootId': '1', 'elapsedMs': 9}},
    });
    // run 1 (Work-Force #5): `evidence` of a punch is the signed text, the trusted time moves to timeEvidence
    expect(out['timeEvidence'], {'bootId': '1', 'elapsedMs': 9});
    expect(out.containsKey('evidence'), isFalse);
    expect((out['data'] as Map).containsKey('evidence'), isFalse);
    expect((out['data'] as Map)['breakType'], 'lunch');
  });

  test('an item without evidence is unchanged', () {
    final item = {'type': 'X', 'data': {'a': 1}};
    expect(WfEvidence.liftToItem(item), same(item));
  });

  test('UI_STUCK per-event codes', () {
    expect(WfApi.uiStuckResultCode('{"results":[{"ok":true}]}'), '');
    expect(WfApi.uiStuckResultCode('{"results":[{"ok":false,"code":"TOO_SOON"}]}'), 'TOO_SOON');
    expect(WfApi.uiStuckResultCode('{"results":[{"ok":false,"error":{"code":"UI_STUCK_OFF"}}]}'), 'UI_STUCK_OFF');
    expect(WfApi.uiStuckResultCode('not json'), '');
  });

  test('a spinner counts as stuck only after spinnerSec', () {
    final t0 = DateTime(2026, 10, 9, 12);
    expect(AppBusy.stuckFor(null, const Duration(seconds: 8), t0), isFalse);
    expect(AppBusy.stuckFor(t0, const Duration(seconds: 8), t0.add(const Duration(seconds: 7))), isFalse);
    expect(AppBusy.stuckFor(t0, const Duration(seconds: 8), t0.add(const Duration(seconds: 8))), isTrue);
  });

  test('busy registry tracks the longest-running indicator', () {
    AppBusy.clear();
    final a = Object(), b = Object();
    AppBusy.start(a);
    final first = AppBusy.longestSince();
    AppBusy.start(b);
    expect(AppBusy.longestSince(), first);
    AppBusy.stop(a);
    AppBusy.stop(b);
    expect(AppBusy.longestSince(), isNull);
  });

  test('empty event batch is not posted (no network call, 200 with no results)', () async {
    final r = await WfApi.sendEvents(const []);
    expect(r.statusCode, 200);
    expect(r.body, contains('results'));
  });

  test('an event without evidence keeps all its fields (was sent as {})', () async {
    final m = <String, dynamic>{'clientRef': 'r', 'type': 'BATTERY_MODE', 'at': 'x', 'data': {'mode': 'on'}};
    final lifted = Map<String, dynamic>.of(WfEvidence.liftToItem(m));
    m..clear()..addAll(lifted);
    expect(m['type'], 'BATTERY_MODE');
    expect(m['clientRef'], 'r');
  });
}
