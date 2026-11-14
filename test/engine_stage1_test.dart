// Engine Stage 1 (owner "go ahead", 14 Nov): one Fused loop; engine fixed at clock-in (MOBILE_API §37).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_engine.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_engine_fixes.dart';

void main() {
  group('which engine', () {
    test('server says android "new" → new; anything else or nothing → old', () {
      expect(WfEngine.wanted({'android': 'new', 'ios': 'old'}), 'new');
      expect(WfEngine.wanted({'android': 'old'}), 'old');
      expect(WfEngine.wanted({'android': 'legacy'}), 'old');
      expect(WfEngine.wanted(null), 'old');
    });
    test('iPhone stays on the old engine (iPhone engine parked)', () {
      expect(WfEngine.wanted({'android': 'new', 'ios': 'new'}, android: false), 'old');
    });
    test('labels: new engine sends "new" + its build, old sends "old"/"1"; none before the server knows', () {
      final cfg = {'engine': {'android': 'new'}};
      expect(WfEngine.fieldsFor(cfg, engine: 'new'), {'engine': 'new', 'engineVersion': '1.0.0'});
      expect(WfEngine.fieldsFor(cfg, engine: 'old'), {'engine': 'old', 'engineVersion': '1'});
      expect(WfEngine.fieldsFor({}, engine: 'new'), isEmpty);
    });
    test('clock-in reply is the truth for the session; clock-out returns to old', () async {
      SharedPreferences.setMockInitialValues({});
      await WfEngine.load();
      expect(WfEngine.current, 'old');
      // the reply changes it (Android test host)
      final changed = await WfEngine.fromClockInReply({'engine': {'android': 'new', 'ios': 'old'}}, android: true);
      expect(changed, isTrue);
      expect(WfEngine.isNew, isTrue);
      expect((await SharedPreferences.getInstance()).getString(WfEngine.kActive), 'new');
      expect(await WfEngine.fromClockInReply({'engine': {'android': 'new'}}, android: true), isFalse);   // same → no change
      expect(await WfEngine.fromClockInReply({}, android: true), isFalse);                              // no block → unchanged
      await WfEngine.clearAtClockOut();
      expect(WfEngine.current, 'old');
    });
  });

  group('hand-over from the native engine', () {
    const line = '{"lat":31.5,"lng":74.3,"acc":8.5,"speed":1.4,"bearing":90,"fixMs":1763100000000,'
        '"elapsedMs":736123389,"bootId":"b60","mock":false,"still":false,"activity":"WALKING","engine":"new","engineVersion":"1"}';
    test('a line becomes a fix with its own time, boot clock and engine', () {
      final f = EngineFix.parse(line)!;
      expect(f.position.latitude, 31.5);
      expect(f.position.accuracy, 8.5);
      expect(f.position.timestamp, DateTime.fromMillisecondsSinceEpoch(1763100000000, isUtc: true));
      expect(f.elapsedMs, 736123389);
      expect(f.bootId, 'b60');
      expect(f.engine, 'new');
      expect(f.activity, 'WALKING');
      expect(f.still, isFalse);
    });
    test('broken / partial lines are skipped (a write cut by a kill)', () {
      expect(EngineFix.parse('{"lat":31.5,"lng":'), isNull);
      expect(EngineFix.parse('{"lat":31.5}'), isNull);
      expect(EngineFix.parse(''), isNull);
    });
    test('the newest fresh fix wins; nothing fresh → the old GPS request stands in', () {
      final a = '{"lat":1,"lng":1,"acc":5,"fixMs":1000000}', b = '{"lat":2,"lng":2,"acc":5,"fixMs":1060000}';
      final now = DateTime.fromMillisecondsSinceEpoch(1070000);
      expect(EngineFix.newest([b, a, '{bad'], now, const Duration(seconds: 75))!.position.latitude, 2);
      expect(EngineFix.newest([a], now, const Duration(seconds: 30)), isNull);
    });
    test('only the current and previous 10-min files are kept', () {
      expect(EngineFix.stale([100, 101, 102, 103], 103), [100, 101]);
      expect(EngineFix.stale([103], 103), isEmpty);
    });
  });
}
