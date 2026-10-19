// ═══════════════════════════════════════════════════════════════════════════
// wf_surveys.dart — employee surveys (§31)
//
//   • GET  /surveys             → open surveys I am invited to (bare array or {items});
//                                 questions is null once answered
//   • POST /surveys/:id/answer  → { answers: { "<questionId>": value } } → { ok: true }
// Online only: answers are never queued.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'wf_api.dart';
import 'wf_errors.dart';

class WfSurveys {
  WfSurveys._();

  static const int textMax = 2000;
  static const String notEntitled = 'FEATURE_NOT_ENTITLED';

  static Future<List<Map<String, dynamic>>> list() async => listOf(decode(await WfApi.get('/surveys')));

  static Future<void> answer(String id, Map<String, dynamic> body) async =>
      decode(await WfApi.post('/surveys/${Uri.encodeComponent(id)}/answer', body));

  /// JSON of a 2xx reply, else a [WfApiError] with the server's code, message and field.
  static dynamic decode(http.Response r) {
    dynamic j;
    try {
      j = r.body.isEmpty ? null : jsonDecode(r.body);
    } catch (_) {}
    if (r.statusCode >= 200 && r.statusCode < 300) return j;
    final code = j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}';
    var msg = j is Map && j['message'] != null ? j['message'].toString() : '';
    if (j is Map && j['message'] is List) msg = (j['message'] as List).join('\n');
    String? field;
    if (j is Map && j['fields'] is List && (j['fields'] as List).isNotEmpty) {
      final f = (j['fields'] as List).first;
      if (f is Map && f['path'] != null) field = '${f['path']}';
      if (msg.isEmpty && f is Map && f['message'] != null) msg = '${f['message']}';
    }
    msg = errorMessage(r.statusCode, code, msg);
    // owner (19 Oct, errors): a server reply — shown only through WfErrors' allow-list.
    throw WfApiError(r.statusCode, code, msg, field: field, fromServer: true, referenceId: WfErrors.referenceIn(j));
  }

  /// Surveys (16 Oct): the words §31 asks for; the server's own message otherwise.
  static String errorMessage(int status, String code, String serverMsg) {
    if (code == notEntitled) return 'Not available for your company';
    if (status == 404) return 'This survey is not for you';
    if (code == 'ALREADY_ANSWERED') return serverMsg.isNotEmpty ? serverMsg : 'You have already answered this survey.';
    if (code == 'SURVEY_CLOSED') return serverMsg.isNotEmpty ? serverMsg : 'This survey is closed.';
    if (serverMsg.isNotEmpty) return serverMsg;
    return 'Something went wrong ($status). Please try again.';
  }

  /// 409s after which the list is reloaded (the survey changed under us).
  static bool reloadAfter(String code) => code == 'ALREADY_ANSWERED' || code == 'SURVEY_CLOSED';

  // ── pure logic (unit-tested) ─────────────────────────────────────────────

  static List<Map<String, dynamic>> listOf(dynamic j) {
    final raw = j is List ? j : (j is Map && j['items'] is List ? j['items'] as List : const []);
    return [for (final e in raw) if (e is Map) Map<String, dynamic>.from(e)];
  }

  static List<Map<String, dynamic>> questionsOf(Map<String, dynamic> s) => listOf({'items': s['questions']});

  /// Surveys (16 Oct): answered when the server says so, or when it no longer sends questions.
  static bool isAnswered(Map<String, dynamic> s) => s['answered'] == true || s['questions'] == null;

  /// required defaults to true.
  static bool isRequired(Map<String, dynamic> q) => q['required'] != false;

  /// textAr only for an Arabic phone, falling back to text.
  static String questionText(Map<String, dynamic> q, {required bool arabic}) {
    final ar = '${q['textAr'] ?? ''}'.trim();
    if (arabic && ar.isNotEmpty) return ar;
    return '${q['text'] ?? ''}';
  }

  static List<String> optionsOf(Map<String, dynamic> q) {
    final o = q['options'];
    if (o is! List) return const [];
    return [for (final e in o) if (e != null && '$e'.trim().isNotEmpty) '$e'];
  }

  /// Error text for one answer, or null when it is fine. [v] null/blank = not answered.
  static String? check(Map<String, dynamic> q, dynamic v) {
    final empty = v == null || (v is String && v.trim().isEmpty);
    if (empty) return isRequired(q) ? 'Please answer this question' : null;
    switch ('${q['type']}') {
      case 'rating':
        return v is int && v >= 1 && v <= 5 ? null : 'Pick 1 to 5';
      case 'nps':
        return v is int && v >= 0 && v <= 10 ? null : 'Pick 0 to 10';
      case 'choice':
        return v is String && optionsOf(q).contains(v) ? null : 'Pick one of the options';
      case 'text':
        if (v is! String) return 'Please type an answer';
        return v.trim().length > textMax ? 'Keep it under $textMax characters' : null;
    }
    return null;   // unknown type: let the server judge
  }

  /// questionId → error, for every question with a problem.
  static Map<String, String> validate(List<Map<String, dynamic>> questions, Map<String, dynamic> answers) => {
        for (final q in questions)
          if (check(q, answers['${q['id']}']) case final String e) '${q['id']}': e,
      };

  /// POST body; blank optional answers are left out, text is trimmed.
  static Map<String, dynamic> buildBody(List<Map<String, dynamic>> questions, Map<String, dynamic> answers) {
    final out = <String, dynamic>{};
    for (final q in questions) {
      final id = '${q['id']}';
      var v = answers[id];
      if (v is String) v = v.trim();
      if (v == null || (v is String && v.isEmpty)) continue;
      out[id] = v;
    }
    return {'answers': out};
  }

  /// closesOn (YYYY-MM-DD) as a date, or null.
  static DateTime? closesOn(Map<String, dynamic> s) => DateTime.tryParse('${s['closesOn'] ?? ''}');
}
