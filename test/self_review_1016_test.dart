// Self-review (16 Oct): pure logic of Services/wf_reviews.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_reviews.dart';

void main() {
  group('list shape', () {
    test('bare array and {items}', () {
      expect(WfReviews.listOf([{'id': 1}]).single['id'], 1);
      expect(WfReviews.listOf({'items': [{'id': 2}, 'junk']}).single['id'], 2);
      expect(WfReviews.listOf(null), isEmpty);
      expect(WfReviews.goalsOf({'goals': [{'goal_no': 1}]}).length, 1);
      expect(WfReviews.competenciesOf({}), isEmpty);
    });
  });

  group('status', () {
    test('plain words', () {
      expect(WfReviews.statusWord('self_review'), 'Your turn');
      expect(WfReviews.statusWord('manager_review'), 'With manager');
      expect(WfReviews.statusWord('closed'), 'Completed');
      expect(WfReviews.statusWord('weird_one'), 'Weird one');
      expect(WfReviews.statusWord(null), 'Unknown');
      expect(WfReviews.statusTone('self_review'), 'warning');
      expect(WfReviews.statusTone('closed'), 'success');
    });
    test('editable only in self_review', () {
      expect(WfReviews.editable({'status': 'self_review'}), isTrue);
      expect(WfReviews.editable({'status': 'SELF_REVIEW'}), isTrue);
      expect(WfReviews.editable({'status': 'manager_review'}), isFalse);
      expect(WfReviews.editable({}), isFalse);
    });
  });

  test('scale: default 5, field names, bad values', () {
    expect(WfReviews.scaleOf({}), 5);
    expect(WfReviews.scaleOf({'scale': 4}), 4);
    expect(WfReviews.scaleOf({'score_scale': '10'}), 10);
    expect(WfReviews.scaleOf({'scale': {'max': 7}}), 7);
    expect(WfReviews.scaleOf({'scale': 0}), 5);
  });

  group('body', () {
    test('draft with scores, actuals, comment', () {
      final b = WfReviews.buildBody(
        goalScores: {2: 4, 1: 3, 3: null},
        actuals: {1: ' 120 ', 3: 'done', 4: ''},
        competencyScores: {'7': 5, 'abc': 2, '9': null},
        scale: 5,
        comment: '  ok ',
      );
      expect(b['goals'], [
        {'goalNo': 1, 'selfScore': 3, 'actual': 120},
        {'goalNo': 2, 'selfScore': 4},
        {'goalNo': 3, 'actual': 'done'},
      ]);
      expect(b['competencies'], [
        {'competencyId': 7, 'selfScore': 5},
        {'competencyId': 'abc', 'selfScore': 2},
      ]);
      expect(b['comment'], 'ok');
      expect(b['submit'], isFalse);
    });
    test('out-of-scale scores dropped; submit flag; no empty comment', () {
      final b = WfReviews.buildBody(goalScores: {1: 6, 2: 0}, actuals: {}, competencyScores: {'1': 9}, scale: 5, comment: ' ', submit: true);
      expect(b['goals'], isEmpty);
      expect(b['competencies'], isEmpty);
      expect(b.containsKey('comment'), isFalse);
      expect(b['submit'], isTrue);
    });
  });

  test('missing scores before submit', () {
    final m = WfReviews.missingScores(
      goals: [{'goal_no': 1, 'title': 'Sales'}, {'goal_no': 2, 'title': 'Visits'}],
      competencies: [{'competency_id': 5, 'name': 'Teamwork'}],
      goalScores: {1: 3, 2: 9},
      competencyScores: {},
      scale: 5,
    );
    expect(m, ['Visits', 'Teamwork']);
  });

  group('decode', () {
    test('2xx returns json', () {
      expect(WfReviews.decode(http.Response('[1]', 200)), [1]);
      expect(WfReviews.decode(http.Response('', 204)), isNull);
    });
    test('403 FEATURE_NOT_ENTITLED and 409 INVALID_STATUS', () {
      expect(() => WfReviews.decode(http.Response('{"code":"FEATURE_NOT_ENTITLED"}', 403)),
          throwsA(isA<WfApiError>().having((e) => e.code, 'code', WfReviews.notEntitled)
              .having((e) => e.message, 'message', 'Not available for your company.')));
      expect(() => WfReviews.decode(http.Response('{"code":"INVALID_STATUS","message":"Closed"}', 409)),
          throwsA(isA<WfApiError>().having((e) => e.status, 'status', 409).having((e) => e.message, 'm', 'Closed')));
    });
  });
}
