// Sync audit (20 Oct): queue removal and receipt rules — pure parts.
import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Repositories/attendance_out_repository.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_breaks.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_sync.dart';

void main() {
  group('WfApi.afterSent (a sent queue item leaves, nothing else)', () {
    test('removes the item that was sent', () {
      expect(WfApi.afterSent(['a', 'b', 'c'], 'a'), ['b', 'c']);
    });
    test('the queue was trimmed meanwhile: the unsent first item stays', () {
      expect(WfApi.afterSent(['b', 'c', 'd'], 'a'), ['b', 'c', 'd']);
    });
    test('two runs sent the same item: the second removes nothing more', () {
      final once = WfApi.afterSent(['a', 'b'], 'a');
      expect(WfApi.afterSent(once, 'a'), ['b']);
    });
    test('an item added while sending is kept', () {
      expect(WfApi.afterSent(['a', 'b', 'new'], 'a'), ['b', 'new']);
    });
    test('the input list is not changed', () {
      final q = ['a', 'b'];
      WfApi.afterSent(q, 'a');
      expect(q, ['a', 'b']);
    });
  });

  group('WfBreaks.replaced (the selfie id is written into the queue as it is now)', () {
    test('a break event added during the upload is kept', () {
      expect(WfBreaks.replaced(['old', 'added'], 'old', 'new'), ['new', 'added']);
    });
    test('the item is gone: queue unchanged', () {
      expect(WfBreaks.replaced(['x'], 'old', 'new'), ['x']);
    });
  });

  group('points receipt on a split part (400 batch split)', () {
    final part = [
      {'id': 1, 'seq': 10},
      {'id': 2, 'seq': 11},
      {'id': 3, 'seq': 12},
    ];
    test('only stored / duplicate points are done; refused and missing ones are not deleted', () {
      final rc = WfSync.pointsReceipt(part,
          '{"receipt":{"stored":[[10,10]],"duplicate":[],"refused":[{"seq":11,"code":"TOO_OLD"}]}}');
      expect(rc.done.map((r) => r['id']), [1]);
      expect(rc.refused.map((r) => r.row['id']), [2]);
      expect(rc.keep.map((r) => r['id']), [3]);
    });
  });

  group('clock-out order (also for the Sync dialog)', () {
    test('an unsent or retried clock-in holds its clock-out', () {
      expect(AttendanceOutRepository.clockInBlocksClockOut(0), isTrue);
      expect(AttendanceOutRepository.clockInBlocksClockOut(2), isTrue);
      expect(AttendanceOutRepository.clockInBlocksClockOut(1), isFalse);
    });
  });
}
