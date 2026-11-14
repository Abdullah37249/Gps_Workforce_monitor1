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
    test('a file is deleted only once all its fixes are used (a gap keeps its files), or after a day', () {
      const m = 600000;
      expect(EngineFix.stale([100, 101, 102, 103], 103, usedUpToMs: 102 * m), [100, 101]);
      expect(EngineFix.stale([100, 101, 102, 103], 103, usedUpToMs: 100 * m + 5), isEmpty);   // gap not filled yet
      expect(EngineFix.stale([100, 103], 103), isEmpty);
      expect(EngineFix.stale([1, 300], 300), [1]);   // over a day old
    });
  });

  group('gap backfill (tracker stopped by Android, engine kept recording)', () {
    EngineFix fx(int sec, double lat, {double acc = 8, bool still = false, bool mock = false}) =>
        EngineFix.parse('{"lat":$lat,"lng":74.3,"acc":$acc,"fixMs":${1000000000 + sec * 1000},"still":$still,"mock":$mock}')!;
    const deg100m = 100 / 111320;   // ~100 m north
    test('driving 10 min, a fix every 5 s → a point every 30 m+ (min distance), oldest first', () {
      final fixes = [for (var i = 1; i < 120; i++) fx(i * 5, 31.5 + i * deg100m * 0.5)];   // 50 m per fix
      final out = EngineFix.backfill(fixes, afterMs: 1000000000, upToMs: 1000000000 + 600000,
          lastLat: 31.5, lastLng: 74.3, minDistM: 30, heartbeatS: 300, maxAccM: 100);
      expect(out.length, 119);
      expect(out.first.position.timestamp.isBefore(out.last.position.timestamp), isTrue);
    });
    test('standing still 20 min → one heartbeat per heartbeat period, no movement', () {
      final fixes = [for (var i = 1; i < 40; i++) fx(i * 30, 31.5, still: true)];
      final out = EngineFix.backfill(fixes, afterMs: 1000000000, upToMs: 1000000000 + 1200000,
          lastLat: 31.5, lastLng: 74.3, minDistM: 30, heartbeatS: 300, maxAccM: 100);
      expect(out.length, 3);   // at 5, 10, 15 min (19.5 min is the tick's own fix window)
    });
    test('drift inside the anchor (still) is never movement', () {
      final fixes = [for (var i = 1; i < 10; i++) fx(i * 30, 31.5 + (i.isEven ? deg100m : 0), still: true)];
      final out = EngineFix.backfill(fixes, afterMs: 1000000000, upToMs: 1000000000 + 300000,
          lastLat: 31.5, lastLng: 74.3, minDistM: 30, heartbeatS: 300, maxAccM: 100);
      expect(out, isEmpty);
    });
    test('mocked, weak and already-saved fixes are left out; the tick\'s own newest fix too', () {
      final fixes = [fx(-5, 31.6), fx(10, 31.6, mock: true), fx(20, 31.7, acc: 250), fx(30, 31.8), fx(40, 31.9)];
      final out = EngineFix.backfill(fixes, afterMs: 1000000000, upToMs: 1000000000 + 40000,
          lastLat: 31.5, lastLng: 74.3, minDistM: 30, heartbeatS: 300, maxAccM: 100);
      expect(out.map((f) => f.position.latitude), [31.8]);
    });
  });
}
