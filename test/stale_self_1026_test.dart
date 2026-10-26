// 26 Oct (stale-data audit): pure helpers behind the self-service / push stale-data fixes
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:GPS_Workforce_Monitor/Screens/SelfService/team_screen.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_menu_entitlement.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_push.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reviews.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_tasks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pending refresh topics (background push → resume)', () {
    test('merge: trimmed, lower-case, de-duplicated, order kept', () {
      expect(WfPush.mergeTopics(null, {'leave'}), ['leave']);
      expect(WfPush.mergeTopics(['leave', 'loans'], ['Loans', ' tasks ', '']), ['leave', 'loans', 'tasks']);
      expect(WfPush.mergeTopics(['all'], const []), ['all']);
      expect(WfPush.mergeTopics(const [], const []), isEmpty);
    });

    test('kept, merged across pushes, then taken once', () async {
      SharedPreferences.setMockInitialValues({});
      await WfPush.keepForResume({'leave'});
      await WfPush.keepForResume({'leave', 'payslip'});
      final p = await SharedPreferences.getInstance();
      expect(p.getStringList(WfPush.kPendingTopics), ['leave', 'payslip']);
      expect(await WfPush.takePending(), {'leave', 'payslip'});
      expect(await WfPush.takePending(), isEmpty);
      expect(p.containsKey(WfPush.kPendingTopics), isFalse);
    });

    test('nothing to keep → nothing saved', () async {
      SharedPreferences.setMockInitialValues({});
      await WfPush.keepForResume(const {});
      expect(await WfPush.takePending(), isEmpty);
    });
  });

  group('review detail merge', () {
    test("the detail's status wins over the list row", () {
      final r = WfReviews.mergeDetail({'status': 'self_review', 'cycle_name': 'Q3'}, {'status': 'manager_review'});
      expect(r['status'], 'manager_review');
      expect(r['cycle_name'], 'Q3');
    });

    test('nested review.status counts as the detail status', () {
      final r = WfReviews.mergeDetail({'status': 'self_review'}, {'review': {'status': 'closed'}, 'goals': []});
      expect(r['status'], 'closed');
      expect(WfReviews.editable(r), isFalse);
    });

    test('no detail status: the row fills in, unless the row is stale', () {
      expect(WfReviews.mergeDetail({'status': 'self_review'}, {'goals': []})['status'], 'self_review');
      final stale = WfReviews.mergeDetail({'status': 'self_review'}, {'goals': []}, stale: true);
      expect(stale.containsKey('status'), isFalse);
      expect(WfReviews.editable(stale), isFalse);
    });

    test('row of an id in a fresh list', () {
      final items = [{'id': 1, 'status': 'closed'}, {'id': '2', 'status': 'self_review'}];
      expect(WfReviews.rowOf(items, '2')?['status'], 'self_review');
      expect(WfReviews.rowOf(items, '1')?['status'], 'closed');
      expect(WfReviews.rowOf(items, '3'), isNull);
    });
  });

  group('chats badge', () {
    test('muted chats are not counted', () {
      expect(WfTasks.unreadOfChats({'chats': [
        {'unread': 2}, {'unread': '3'}, {'unread': 5, 'muted': true}, {'unread': null},
      ]}), 5);
      expect(WfTasks.unreadOfChats({'chats': []}), 0);
    });

    test('a saved offline copy never sets the badge', () {
      expect(WfTasks.unreadOfChats({'chats': [{'unread': 4}], '_cached': true}), isNull);
    });
  });

  group('menu entitlement', () {
    test('a new /config (features / all) clears the refusals', () {
      expect(WfMenuEntitlement.clearsOn({'profile', 'config', 'sites', 'shift', 'features'}), isTrue);
      expect(WfMenuEntitlement.clearsOn({'all'}), isTrue);
      expect(WfMenuEntitlement.clearsOn({'leave'}), isFalse);
    });

    test('clearAll removes every remembered refusal', () async {
      SharedPreferences.setMockInitialValues({});
      await WfMenuEntitlement.note(WfMenuEntitlement.reviews, refused: true);
      await WfMenuEntitlement.note(WfMenuEntitlement.surveys, refused: true);
      await WfMenuEntitlement.clearAll();
      final p = await SharedPreferences.getInstance();
      expect(p.getKeys().where((k) => k.startsWith('wf_not_entitled_')), isEmpty);
    });
  });

  group('team view after resume', () {
    final d24 = DateTime(2026, 10, 24), d25 = DateTime(2026, 10, 25), d26 = DateTime(2026, 10, 26);
    test('"today" moves on with the company date', () {
      expect(TeamTodayView.dateAfterResume(d25, d25, d26), d26);
      expect(TeamTodayView.dateAfterResume(d25, null, d26), d26);
    });
    test('a past day the leader picked stays', () {
      expect(TeamTodayView.dateAfterResume(d24, d25, d26), d24);
    });
  });
}
