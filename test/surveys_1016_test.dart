// Surveys (16 Oct, §31): pure logic of Services/wf_surveys.dart + notice routing
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:GPS_Workforce_Monitor/Services/wf_api.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_surveys.dart';
import 'package:GPS_Workforce_Monitor/ui/notification_tap.dart';

void main() {
  final rating = {'id': 'q1', 'type': 'rating', 'text': 'Rate', 'textAr': 'قيّم'};
  final nps = {'id': 'q2', 'type': 'nps', 'text': 'Recommend?'};
  final choice = {'id': 'q3', 'type': 'choice', 'text': 'Pick', 'options': ['A', 'B']};
  final text = {'id': 'q4', 'type': 'text', 'text': 'Why?', 'required': false};

  test('list shapes and answered', () {
    expect(WfSurveys.listOf([{'id': 1}]).length, 1);
    expect(WfSurveys.listOf({'items': [{'id': 1}, 3]}).length, 1);
    expect(WfSurveys.listOf(null), isEmpty);
    expect(WfSurveys.isAnswered({'answered': true, 'questions': []}), isTrue);
    expect(WfSurveys.isAnswered({'answered': false, 'questions': null}), isTrue);
    expect(WfSurveys.isAnswered({'answered': false, 'questions': [rating]}), isFalse);
    expect(WfSurveys.questionsOf({'questions': [rating, nps]}).length, 2);
  });

  test('required default and Arabic text', () {
    expect(WfSurveys.isRequired(rating), isTrue);
    expect(WfSurveys.isRequired(text), isFalse);
    expect(WfSurveys.questionText(rating, arabic: true), 'قيّم');
    expect(WfSurveys.questionText(rating, arabic: false), 'Rate');
    expect(WfSurveys.questionText(nps, arabic: true), 'Recommend?');
  });

  test('value checks per type', () {
    expect(WfSurveys.check(rating, 3), isNull);
    expect(WfSurveys.check(rating, 0), isNotNull);
    expect(WfSurveys.check(rating, 6), isNotNull);
    expect(WfSurveys.check(rating, null), 'Please answer this question');
    expect(WfSurveys.check(nps, 0), isNull);
    expect(WfSurveys.check(nps, 10), isNull);
    expect(WfSurveys.check(nps, 11), isNotNull);
    expect(WfSurveys.check(choice, 'B'), isNull);
    expect(WfSurveys.check(choice, 'C'), isNotNull);
    expect(WfSurveys.check(text, ''), isNull);
    expect(WfSurveys.check(text, 'x' * 2000), isNull);
    expect(WfSurveys.check(text, 'x' * 2001), isNotNull);
  });

  test('validate + body', () {
    final qs = [rating, nps, choice, text];
    expect(WfSurveys.validate(qs, {}).keys, ['q1', 'q2', 'q3']);
    final a = {'q1': 5, 'q2': 0, 'q3': 'A', 'q4': '  '};
    expect(WfSurveys.validate(qs, a), isEmpty);
    expect(WfSurveys.buildBody(qs, a), {'answers': {'q1': 5, 'q2': 0, 'q3': 'A'}});
    expect(WfSurveys.buildBody(qs, {...a, 'q4': ' fine '})['answers']['q4'], 'fine');
  });

  test('errors', () {
    WfApiError err(int s, String b) {
      try {
        WfSurveys.decode(http.Response(b, s, headers: {'content-type': 'application/json; charset=utf-8'}));
      } on WfApiError catch (e) {
        return e;
      }
      fail('no error');
    }
    final v = err(400, '{"code":"VALIDATION_FAILED","message":"Too long","fields":[{"path":"q4"}]}');
    expect(v.field, 'q4');
    expect(v.message, 'Too long');
    expect(err(403, '{"code":"FEATURE_NOT_ENTITLED"}').message, 'Not available for your company');
    expect(err(404, '{}').message, 'This survey is not for you');
    final c = err(409, '{"code":"SURVEY_CLOSED"}');
    expect(WfSurveys.reloadAfter(c.code), isTrue);
    expect(WfSurveys.reloadAfter(err(409, '{"code":"ALREADY_ANSWERED"}').code), isTrue);
    expect(WfSurveys.decode(http.Response('{"ok":true}', 200)), {'ok': true});
  });

  test('notice routing', () {
    expect(inboxRoute('survey_open', 'survey'), 'survey');
    expect(inboxRoute(null, 'survey'), 'survey');
    expect(notificationRoute('survey:12'), 'survey');
  });
}
