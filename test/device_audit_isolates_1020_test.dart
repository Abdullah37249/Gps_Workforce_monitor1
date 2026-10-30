// Device audit (20 Oct): the 17:00 automatic clock-out sent twice (screen + shift service), the
// Home card's stale last session, and the empty offline Attendance history.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';
import 'package:GPS_Workforce_Monitor/Screens/HomeScreenComponents/timer_card.dart';
import 'package:GPS_Workforce_Monitor/Screens/side_drawer_screens/attendance_report_rules.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_queue_lock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('wflease');
    WfQueueLock.dirOverride = dir.path;
    WfQueueLock.resetForTest();
  });
  tearDown(() {
    WfQueueLock.dirOverride = null;
    WfQueueLock.resetForTest();
    try { dir.deleteSync(recursive: true); } catch (_) {}
  });

  group('one send of a clock record across isolates', () {
    test('two sends of the same clock-out at once: only one posts', () async {
      var posts = 0;
      Future<int?> send() => AttendanceOutRepository.sendLeased<int>('A1', () async {
            posts++;
            await Future.delayed(const Duration(milliseconds: 100));
            return 1;
          });
      final r = await Future.wait([send(), send()]);
      expect(posts, 1);
      expect(r.where((x) => x == null).length, 1);   // the other one stepped aside
    });

    test('the other isolate holds the lease (its file): this one does not send', () async {
      File('${dir.path}/wf_lease_out_A2.lock').createSync();
      var posted = false;
      final r = await AttendanceOutRepository.sendLeased<bool>('A2', () async => posted = true);
      expect(r, isNull);
      expect(posted, isFalse);
    });

    test('released after the send (also when it fails); the next send may go', () async {
      await expectLater(WfQueueLock.withLease('k', () async => throw StateError('x')), throwsStateError);
      expect(await WfQueueLock.withLease('k', () async => 7), 7);
      expect(dir.listSync().whereType<File>().where((f) => f.path.contains('wf_lease_')), isEmpty);
    });

    test('a stale lease (isolate killed mid-send) is taken over', () async {
      final f = File('${dir.path}/wf_lease_out_A3.lock')..createSync();
      f.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
      expect(await AttendanceOutRepository.sendLeased<int>('A3', () async => 1), 1);
    });

    test('creation waits for the lease, then finds the row the other made (one row)', () async {
      final rows = <String>{};
      var made = 0;
      Future<void> make() => WfQueueLock.withLease<void>('native-out|X', () async {
            if (!rows.contains('X')) {
              await Future.delayed(const Duration(milliseconds: 50));
              rows.add('X');
              made++;
            }
          }, wait: const Duration(seconds: 2));
      await Future.wait([make(), make()]);
      expect(made, 1);
    });

    test('different records do not wait for each other', () async {
      final r = await Future.wait([
        WfQueueLock.withLease('out|1', () async => 1),
        WfQueueLock.withLease('out|2', () async => 2),
      ]);
      expect(r, [1, 2]);
    });
  });

  group('Home card: the latest session', () {
    final in451 = DateTime(2026, 10, 20, 16, 51), out456 = DateTime(2026, 10, 20, 16, 56);
    final in456 = DateTime(2026, 10, 20, 16, 56, 30), out500 = DateTime(2026, 10, 20, 17, 0);

    test('the shift service\'s 17:00 automatic clock-out wins over the card\'s 4:51–4:56', () {
      final s = latestCardSession(in451, out456, in456, out500);
      expect(s.inAt, in456);
      expect(s.outAt, out500);
      expect(todaySessionSummary(s.inAt, s.outAt, DateTime(2026, 10, 20, 17, 5))?.replaceAll('\u00A0', ' '), contains('04:56 PM – 05:00 PM'));
    });

    test('the card\'s own session stays when it is the newest (or nothing on the phone)', () {
      expect(latestCardSession(in456, out500, in451, out456).outAt, out500);
      expect(latestCardSession(in451, out456, null, null).inAt, in451);
    });

    test('nothing kept by the card: the phone\'s newest clock-out shows', () {
      expect(latestCardSession(null, null, in456, out500).outAt, out500);
    });
  });

  group('offline Attendance history: kept copy + phone punches', () {
    Map<String, dynamic> row(String day, String what) => {'attendance_in_date': day, 'address': what};

    test('a copy from yesterday + today\'s punches on the phone: both shown', () {
      final out = AttendanceReportRules.mergeKeptWithPhone(
          [row('2026-10-19', 'server')], [row('2026-10-20', 'phone'), row('2026-10-19', 'phone')],
          keptOn: '2026-10-19');
      expect(out.map((r) => '${r['attendance_in_date']} ${r['address']}'),
          unorderedEquals(['2026-10-19 phone', '2026-10-20 phone']));
    });

    test('older days keep the server\'s words (no duplicates from the phone)', () {
      final out = AttendanceReportRules.mergeKeptWithPhone(
          [row('2026-10-18', 'server')], [row('2026-10-18', 'phone')], keptOn: '2026-10-20');
      expect(out.single['address'], 'server');
    });

    test('a kept day with no phone punches stays', () {
      final out = AttendanceReportRules.mergeKeptWithPhone([row('2026-10-20', 'server')], const [], keptOn: '2026-10-20');
      expect(out.single['address'], 'server');
    });
  });
}
