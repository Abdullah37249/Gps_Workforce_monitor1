import 'package:flutter_test/flutter_test.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reviews.dart';
import 'package:GPS_Workforce_Monitor/Screens/leave_screen.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

void main() {
  group('leave refusals (contract 16 Oct)', () {
    test('LEAVE_BALANCE adds the balance left', () {
      final t = leaveRefusalText(const WfApiError(409, 'LEAVE_BALANCE', 'Not enough balance.', data: {'balance': 2.5}));
      expect(t, 'Not enough balance. (balance left: 2.5 days)');
    });
    test('old OVER_BALANCE name and nested balance still read', () {
      final t = leaveRefusalText(const WfApiError(409, 'OVER_BALANCE', 'No.', data: {'data': {'balance': 1}}));
      expect(t, 'No. (balance left: 1 day)');
    });
    test('balance already in the message is not repeated; empty message gets plain words', () {
      expect(leaveRefusalText(const WfApiError(409, 'LEAVE_BALANCE', 'Only 3 days left', data: {'balance': 3})), 'Only 3 days left');
      expect(leaveRefusalText(const WfApiError(409, 'LEAVE_BALANCE', '')), 'Not enough leave balance for these dates.');
    });
    test('DOCUMENT_REQUIRED', () {
      expect(leaveRefusalText(const WfApiError(400, 'DOCUMENT_REQUIRED', '')), contains('supporting document'));
      expect(leaveRefusalText(const WfApiError(400, 'DOCUMENT_REQUIRED', 'Attach a medical note.')), 'Attach a medical note.');
    });
    test('other errors untouched', () {
      expect(leaveRefusalText(const WfApiError(409, 'INVALID_STATUS', 'x')), isNull);
    });
  });

  test('review /self body carries camelCase and snake_case keys', () {
    final b = WfReviews.withSnakeKeys(WfReviews.buildBody(
      goalScores: {1: 3},
      actuals: {},
      competencyScores: {'7': 4},
      scale: 5,
      submit: true,
    ));
    expect(b['goals'], [
      {'goalNo': 1, 'selfScore': 3, 'goal_no': 1, 'self_score': 3},
    ]);
    expect(b['competencies'], [
      {'competencyId': 7, 'selfScore': 4, 'competency_id': 7, 'self_score': 4},
    ]);
    expect(b['submit'], isTrue);
  });

  test('review list accepts bare array and {items}', () {
    expect(WfReviews.listOf([{'id': 1}]).length, 1);
    expect(WfReviews.listOf({'items': [{'id': 1}]}).length, 1);
  });

  test('tk_open_after_shift opens Timekeeper Attendance', () {
    expect(inboxRoute('tk_open_after_shift', null), 'tk_attendance');
    expect(inboxRoute('tk_open_after_shift', 'attendance'), 'tk_attendance');
  });
}
