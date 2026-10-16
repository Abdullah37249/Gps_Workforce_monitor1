import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_helpdesk.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_tasks.dart';

void main() {
  group('POSSIBLE_DUPLICATE candidates', () {
    test('top level (server shape)', () {
      final c = WfHelpDesk.duplicateCandidates({'code': 'POSSIBLE_DUPLICATE', 'candidates': [{'id': '1', 'code': 'C-1'}]});
      expect(c.single['code'], 'C-1');
    });
    test('old data.candidates still read', () {
      expect(WfHelpDesk.duplicateCandidates({'data': {'candidates': [{'id': '2'}]}}).single['id'], '2');
    });
    test('missing or bad -> empty', () {
      expect(WfHelpDesk.duplicateCandidates(null), isEmpty);
      expect(WfHelpDesk.duplicateCandidates({'candidates': 'x'}), isEmpty);
    });
  });

  test('job photos reply photoReused', () {
    expect(WfHelpDesk.photosReplyReused({'photoReused': true}), isTrue);
    expect(WfHelpDesk.photosReplyReused({'photo_reused': true}), isTrue);
    expect(WfHelpDesk.photosReplyReused({'ok': true}), isFalse);
    expect(WfHelpDesk.photosReplyReused(null), isFalse);
  });

  test('ticket list rows have no can', () {
    expect(WfHelpDesk.can({'id': '1', 'status': 'new'}, 'take'), isFalse);
  });

  test('job events: to_status label, offline only from server flags or times', () {
    expect(WfHelpDesk.eventLabel({'kind': 'status', 'from_status': 'on_the_way', 'to_status': 'checked_in'}),
        WfHelpDesk.jobStatusLabel('checked_in'));
    final at = DateTime.utc(2026, 10, 16, 10).toIso8601String();
    expect(WfHelpDesk.eventSavedOffline({'kind': 'status', 'at': at, 'recorded_at': at}, const []), isFalse);
  });

  group('WfTasks.rows', () {
    test('bare array wrapped as items', () {
      expect(WfTasks.rows({'items': [{'id': 'a'}, {'id': 'b'}]}).length, 2);
    });
    test('/chats {unread, chats}', () {
      expect(WfTasks.rows({'unread': 3, 'chats': [{'id': 'c1', 'unread': 3}]}, 'chats').single['id'], 'c1');
    });
    test('non-list or junk is skipped, not thrown', () {
      expect(WfTasks.rows({'items': {'x': 1}}), isEmpty);
      expect(WfTasks.rows({'items': [1, {'id': 'z'}]}).single['id'], 'z');
    });
  });

  test('timesheet running entry uses task_code / task_title', () {
    final now = DateTime(2026, 10, 16, 12);
    final e = runningTimesheetEntry(
        running: {'task_code': 'T-9', 'task_title': 'Fix', 'started_at': DateTime(2026, 10, 16, 11).toIso8601String()},
        dayEntries: const [], day: DateTime(2026, 10, 16), now: now);
    expect(e?['task_code'], 'T-9');
    expect(e?['task_title'], 'Fix');
    expect(e?['minutes'], 60);
  });
}
