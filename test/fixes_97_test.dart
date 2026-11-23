// Build 97 (owner 23 Nov: "remove all the bugs and errors"): the three fixes agreed with the
// Production Server —
//   1. the screen-open "setState() or markNeedsBuild() called during build" report (METAX1),
//   2. the same queued clock-out sent twice by the screen and the shift service (prod, b92),
//   3. automatic clock-outs reaching the server without a location (prod: 42% of offline shift ends).
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_native_clockout.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_network.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_queue_lock.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_read_cache.dart';
import 'package:GPS_Workforce_Monitor/ui/app_ui.dart';
import 'dart:async';

import 'package:GPS_Workforce_Monitor/Services/wf_prefs_guard.dart';
import 'package:GPS_Workforce_Monitor/ViewModels/attendance_view_model.dart' show clockInStampFor;
import 'package:GPS_Workforce_Monitor/ui/app_busy.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// The phone's store, with a read that can be held on its way (the plugin answers in order).
class _SlowStore extends SharedPreferencesStorePlatform {
  final Map<String, Object> data = {};
  Completer<void>? hold;
  int reads = 0;

  @override
  Future<Map<String, Object>> getAll() async {
    reads++;
    final snap = Map<String, Object>.from(data);   // what the store holds when the read is handled
    final h = hold;
    hold = null;
    if (h != null) await h.future;
    return snap;
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) => getAll();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    data[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async => data.remove(key) != null;

  @override
  Future<bool> clear() async {
    data.clear();
    return true;
  }
}

/// One isolate's try at a lock file (a tear-off of this is sent to the isolate).
class _TakeJob {
  final String path;
  final int startAtUs;
  _TakeJob(this.path, this.startAtUs);

  Future<String?> call() async {
    while (DateTime.now().microsecondsSinceEpoch < startAtUs) {}   // both start together
    return WfQueueLock.takeForTest(File(path), WfQueueLock.leaseStale);
  }
}

void main() {
  group('1. "Last updated" note: no markNeedsBuild during a build', () {
    tearDown(() => WfReadCache.routeNow = () => '');

    testWidgets('opening a screen that showed a saved copy before: no error; its ages go; the screen '
        'underneath hears it after the frame', (tester) async {
      var current = '/home';
      WfReadCache.routeNow = () => current;
      WfReadCache.resetRoute('/home');
      WfReadCache.resetRoute('/shops');
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: LastUpdatedNote())));
      // My shops fell back to its saved copy earlier (22 Nov) — its age is still kept
      WfReadCache.markForTest('/shops', '/field/shops', DateTime(2026, 11, 22, 10));
      var heard = 0;
      void l() => heard++;
      WfReadCache.staleChanged.addListener(l);
      current = '/shops';
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: LastUpdatedNote())));
      await tester.pumpAndSettle();
      WfReadCache.staleChanged.removeListener(l);
      expect(tester.takeException(), isNull);
      expect(WfReadCache.staleFor('/shops'), isNull);
      expect(heard, 1);
    });

    test('a screen with no ages kept: nothing to tell', () {
      WfReadCache.resetRoute('/x');
      var heard = 0;
      void l() => heard++;
      WfReadCache.staleChanged.addListener(l);
      expect(WfReadCache.resetRoute('/x', notify: false), isFalse);
      WfReadCache.markForTest('/x', '/p', DateTime(2026, 11, 22));
      expect(heard, 1);
      expect(WfReadCache.resetRoute('/x', notify: false), isTrue);
      expect(heard, 1);   // the caller tells the notes itself
      WfReadCache.staleChanged.removeListener(l);
    });
  });

  group('2. one holder per lock file, also when one left behind is taken over', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('wf97lock');
      WfQueueLock.dirOverride = dir.path;
      WfQueueLock.resetForTest();
    });
    tearDown(() {
      WfQueueLock.dirOverride = null;
      WfQueueLock.resetForTest();
      try { dir.deleteSync(recursive: true); } catch (_) {}
    });

    File leftBehind(String name) => File('${dir.path}/$name')
      ..createSync()
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));

    test('four takers of the same lease left behind, at once: exactly one gets it', () async {
      for (var round = 0; round < 25; round++) {
        final f = leftBehind('wf_lease_out_R$round.lock');
        final r = await Future.wait([for (var i = 0; i < 4; i++) WfQueueLock.takeForTest(f, WfQueueLock.leaseStale)]);
        final won = r.whereType<String>().where((t) => t.isNotEmpty).toList();
        expect(won.length, 1, reason: 'round $round: $r');
        expect(f.readAsStringSync(), won.single);
        expect(File('${f.path}.takeover').existsSync(), isFalse);
      }
    });

    test('the same in two real isolates (the screen and the shift service)', () async {
      for (var round = 0; round < 12; round++) {
        final f = leftBehind('wf_lease_out_I$round.lock');
        final start = DateTime.now().add(const Duration(milliseconds: 200)).microsecondsSinceEpoch;
        final r = await Future.wait([
          Isolate.run(_TakeJob(f.path, start).call),
          Isolate.run(_TakeJob(f.path, start).call),
        ]);
        expect(r.whereType<String>().where((t) => t.isNotEmpty).length, 1, reason: 'round $round: $r');
      }
    });

    test('a slow send renews its lease: never taken over while it runs, let go at the end', () async {
      final f = File('${dir.path}/wf_lease_slow.lock');
      const staleAfter = Duration(milliseconds: 600);
      final token = await WfQueueLock.takeForTest(f, staleAfter);
      expect(token, isNotNull);
      String? stolen = 'not tried';
      await WfQueueLock.holdForTest(f, token!, staleAfter, () async {
        await Future.delayed(const Duration(milliseconds: 1500));   // longer than the stale time
        stolen = await WfQueueLock.takeForTest(f, staleAfter);
      });
      expect(stolen, isNull);
      expect(f.existsSync(), isFalse);
    });

    test('a holder that was taken over (it stalled) never deletes the new holder\'s lease', () async {
      final f = File('${dir.path}/wf_lease_x.lock');
      final a = await WfQueueLock.takeForTest(f, WfQueueLock.leaseStale);
      f.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
      final b = await WfQueueLock.takeForTest(f, WfQueueLock.leaseStale);
      expect(b, isNotNull);
      expect(b, isNot(a));
      await WfQueueLock.letForTest(f, a!);
      expect(f.readAsStringSync(), b);
      await WfQueueLock.letForTest(f, b!);
      expect(f.existsSync(), isFalse);
    });

    test('a takeover file left by an isolate killed while taking over goes after 10 s', () async {
      final f = leftBehind('wf_lease_out_T.lock');
      File('${f.path}.takeover')
        ..createSync()
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(seconds: 30)));
      final t = await WfQueueLock.takeForTest(f, WfQueueLock.leaseStale, wait: const Duration(seconds: 1));
      expect(t, isNotNull);
      expect(t, isNotEmpty);
    });

    test('back online: while the other side sends everything, this side leaves it to it', () async {
      File('${dir.path}/wf_lease_${WfNetwork.kBackOnlineLease}.lock').writeAsStringSync('other-isolate');
      var sent = false;
      final r = await WfQueueLock.withLease<bool>(WfNetwork.kBackOnlineLease, () async => sent = true);
      expect(r, isNull);
      expect(sent, isFalse);
    });
  });

  group('3. an automatic clock-out keeps the last good fix it was made with', () {
    final clockIn = DateTime.utc(2026, 11, 22, 4);   // 09:00 PKT
    final out = DateTime.utc(2026, 11, 22, 13);      // 18:00 PKT shift end
    String fix(DateTime at, {double lat = 31.52, double lng = 74.35, double acc = 12}) =>
        jsonEncode({'lat': lat, 'lng': lng, 'acc': acc, 'mock': false, 'atMs': at.millisecondsSinceEpoch});
    final nextMorning = fix(out.add(const Duration(hours: 15)));

    test('the fix the native service froze at the clock-out wins over the phone\'s fix now', () {
      final native = jsonDecode(fix(out.subtract(const Duration(minutes: 4)))) as Map;
      expect(WfNativeClockOut.frozenFixFor(native, nextMorning, out, clockIn), jsonEncode(native));
      // the same as JSON text
      expect(WfNativeClockOut.frozenFixFor(jsonEncode(native), nextMorning, out, clockIn), jsonEncode(native));
    });

    test('no native copy (a Dart-side clock-out, or the native part of an older build): the phone\'s '
        'fix now, when it fits', () {
      final now = fix(out.subtract(const Duration(minutes: 2)));
      expect(WfNativeClockOut.frozenFixFor(null, now, out, clockIn), now);
      expect(WfNativeClockOut.frozenFixFor('', now, out, clockIn), now);
    });

    test('the 30-min rule stays: too old, after the clock-out, before the clock-in, or 0,0 → none', () {
      expect(WfNativeClockOut.frozenFixFor(null, fix(out.subtract(const Duration(minutes: 31))), out, clockIn), isNull);
      expect(WfNativeClockOut.frozenFixFor(null, fix(out.add(const Duration(minutes: 1))), out, clockIn), isNull);
      final lateIn = out.subtract(const Duration(minutes: 3));
      expect(WfNativeClockOut.frozenFixFor(null, fix(out.subtract(const Duration(minutes: 5))), out, lateIn), isNull);
      expect(WfNativeClockOut.frozenFixFor(fix(out, lat: 0, lng: 0), null, out, clockIn), isNull);
    });

    test('a native copy that does not fit: the phone\'s fix now is tried', () {
      final stale = fix(out.subtract(const Duration(hours: 2)));
      final now = fix(out.subtract(const Duration(minutes: 1)));
      expect(WfNativeClockOut.frozenFixFor(stale, now, out, clockIn), now);
    });

    test('sending: the frozen fix first, with its age at the clock-out (next morning\'s fix is never sent)', () {
      final frozen = fix(out.subtract(const Duration(minutes: 4)), acc: 9);
      final lk = WfApi.lastKnownForOutOf(frozen, nextMorning, out, clockIn);
      expect(lk?.ageS, 240);
      expect(lk?.acc, 9);
      // before build 97 only the phone's fix at send time was read: next morning's → no location
      expect(WfApi.lastKnownForOutOf(null, nextMorning, out, clockIn), isNull);
      // a record without a frozen fix keeps the old way
      final now = fix(out.subtract(const Duration(minutes: 1)));
      expect(WfApi.lastKnownForOutOf(null, now, out, clockIn)?.ageS, 60);
    });
  });

  group('4. a reload never brings back an older value this isolate has just written', () {
    Future<bool?> race(SharedPreferencesStorePlatform store, _SlowStore inner) async {
      inner.data['flutter.wf_setup_required'] = true;
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final h = Completer<void>();
      inner.hold = h;
      final reload = prefs.reload();                       // e.g. a queue edit in the same isolate
      await prefs.setBool('wf_setup_required', false);     // POST /setup said "ready" meanwhile
      h.complete();
      await reload;
      return prefs.getBool('wf_setup_required');
    }

    test('without the guard (as before): the old value comes back in memory', () async {
      final inner = _SlowStore();
      expect(await race(inner, inner), isTrue);
      expect(inner.data['flutter.wf_setup_required'], isFalse);   // the store itself had the new one
    });

    test('with the guard: the read is made again and the new value stays', () async {
      final inner = _SlowStore();
      expect(await race(WfPrefsGuard.wrapForTest(inner), inner), isFalse);
      expect(inner.reads, greaterThanOrEqualTo(3));   // getInstance, the held read, the read again
    });

    test('no write during a read: read once', () async {
      final inner = _SlowStore()..data['flutter.a'] = 'x';
      SharedPreferencesStorePlatform.instance = WfPrefsGuard.wrapForTest(inner);
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final before = inner.reads;
      await prefs.reload();
      expect(inner.reads, before + 1);
      expect(prefs.getString('a'), 'x');
    });
  });

  group('5. a spinner under a dialog waiting for the person is not "UI stuck"', () {
    testWidgets('Add shop: Save spinning while "This shop may already exist" is open', (tester) async {
      AppBusy.clear();
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(navigatorKey: nav,
          home: const Scaffold(body: AppBusyMarker(child: SizedBox(width: 10, height: 10)))));
      final start = AppBusy.longestSince();
      expect(start, isNotNull);
      // the dialog opens over the spinning Save button
      unawaited(showDialog<void>(context: nav.currentContext!, builder: (_) => const AlertDialog(content: Text('may already exist'))));
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      expect(AppBusy.longestSince(), isNull);   // covered: not counted
      // the person answers; the spinner counts again from about now, not from before the dialog
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      final again = AppBusy.longestSince();
      expect(again, isNotNull);
      expect(again!.isAfter(start!), isTrue);
      AppBusy.clear();
    });
  });

  group('7. the clock-in time is the employee\'s confirm (owner 23 Nov)', () {
    final confirm = DateTime(2026, 11, 23, 10, 1, 25, 600);
    test('the checks and a slow online call before the save do not move it', () {
      expect(clockInStampFor(confirm, confirm.add(const Duration(seconds: 3, milliseconds: 400))), confirm);
      expect(clockInStampFor(confirm, confirm.add(const Duration(seconds: 60))), confirm);
    });
    test('never in the future of the save, never a confirm from more than 10 min before', () {
      final now = DateTime(2026, 11, 23, 10, 1);
      expect(clockInStampFor(now.add(const Duration(seconds: 5)), now), now);
      expect(clockInStampFor(now.subtract(const Duration(minutes: 11)), now), now);
    });
  });
}
