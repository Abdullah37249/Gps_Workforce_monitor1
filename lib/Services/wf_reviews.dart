// ═══════════════════════════════════════════════════════════════════════════
// wf_reviews.dart — performance self-review for the signed-in employee
//
//   • GET  /performance/reviews          → my reviews (contract 16 Oct: bare array; {items} still read)
//   • GET  /performance/reviews/:id      → goals + competencies (+ review fields)
//   • POST /performance/reviews/:id/self → save draft / submit to manager
// Only allowed while status == 'self_review' (409 INVALID_STATUS otherwise).
// 403 FEATURE_NOT_ENTITLED: the feature is off for the company.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'wf_api.dart';
import 'wf_errors.dart';

class WfReviews {
  WfReviews._();

  /// Self-review (16 Oct): the server code for "not part of this company's plan".
  static const String notEntitled = 'FEATURE_NOT_ENTITLED';

  static Future<List<Map<String, dynamic>>> list() async {
    final r = await WfApi.get('/performance/reviews');
    return listOf(decode(r));
  }

  static Future<Map<String, dynamic>> detail(String id) async {
    final r = await WfApi.get('/performance/reviews/${Uri.encodeComponent(id)}');
    final j = decode(r);
    return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  }

  static Future<void> saveSelf(String id, Map<String, dynamic> body) async {
    final r = await WfApi.post('/performance/reviews/${Uri.encodeComponent(id)}/self', withSnakeKeys(body));
    decode(r);
  }

  /// JSON of a 2xx reply, or a [WfApiError] with the server's code and message.
  static dynamic decode(http.Response r) {
    dynamic j;
    try {
      j = r.body.isEmpty ? null : jsonDecode(r.body);
    } catch (_) {}
    if (r.statusCode >= 200 && r.statusCode < 300) return j;
    final code = j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}';
    var msg = j is Map && j['message'] != null ? j['message'].toString() : '';
    if (j is Map && j['message'] is List) msg = (j['message'] as List).join('\n');
    if (msg.isEmpty) {
      msg = switch (r.statusCode) {
        403 => 'Not available for your company.',
        404 => 'Review not found.',
        409 => 'This review can no longer be changed.',
        _ => 'Something went wrong (${r.statusCode}). Please try again.',
      };
    }
    // owner (19 Oct, errors): a server reply — shown only through WfErrors' allow-list.
    throw WfApiError(r.statusCode, code, msg, fromServer: true, referenceId: WfErrors.referenceIn(j));
  }

  // ── pure logic (unit-tested) ─────────────────────────────────────────────

  /// Self-review (16 Oct): the server may answer a bare array or {items:[...]}.
  static List<Map<String, dynamic>> listOf(dynamic j) {
    final raw = j is List ? j : (j is Map && j['items'] is List ? j['items'] as List : const []);
    return [for (final e in raw) if (e is Map) Map<String, dynamic>.from(e)];
  }

  /// Pure (26 Oct, stale-data audit): the review shown — [summary] (the list row) fills in what
  /// the detail [d] leaves out, but the detail's own status (top level or `review.status`) always
  /// wins; with [stale] (the list row is older than a server change) the row's status is dropped
  /// when the detail has none, so an old "Your turn" never keeps the form open.
  static Map<String, dynamic> mergeDetail(Map<String, dynamic> summary, Map<String, dynamic> d, {bool stale = false}) {
    final nested = d['review'] is Map ? Map<String, dynamic>.from(d['review'] as Map) : const <String, dynamic>{};
    final out = <String, dynamic>{...summary, ...nested, ...d};
    final st = d['status'] ?? nested['status'];
    if (st != null) {
      out['status'] = st;
    } else if (stale) {
      out.remove('status');
    }
    return out;
  }

  /// Pure (26 Oct, stale-data audit): the row of review [id] in a fresh list, or null.
  static Map<String, dynamic>? rowOf(List<Map<String, dynamic>> items, String id) {
    for (final r in items) {
      if ('${r['id']}' == id) return r;
    }
    return null;
  }

  static List<Map<String, dynamic>> goalsOf(Map<String, dynamic> d) => listOf({'items': d['goals']});
  static List<Map<String, dynamic>> competenciesOf(Map<String, dynamic> d) => listOf({'items': d['competencies']});

  /// Plain words for a review status.
  static String statusWord(String? s) => switch ((s ?? '').toLowerCase()) {
        'draft' || 'planned' || 'not_started' => 'Not started',
        'self_review' => 'Your turn',
        'manager_review' => 'With manager',
        'calibration' || 'calibrating' => 'Being finalised',
        'closed' || 'completed' || 'done' => 'Completed',
        'cancelled' || 'canceled' => 'Cancelled',
        '' => 'Unknown',
        final o => o[0].toUpperCase() + o.substring(1).replaceAll('_', ' '),
      };

  /// 'success' | 'warning' | 'danger' | 'info' | 'neutral' — the screen maps it to ChipTone.
  static String statusTone(String? s) => switch ((s ?? '').toLowerCase()) {
        'self_review' => 'warning',
        'manager_review' || 'calibration' || 'calibrating' => 'info',
        'closed' || 'completed' || 'done' => 'success',
        'cancelled' || 'canceled' => 'danger',
        _ => 'neutral',
      };

  /// Self-review (16 Oct): the server refuses edits outside 'self_review' (409 INVALID_STATUS).
  static bool editable(Map<String, dynamic> review) =>
      '${review['status'] ?? ''}'.toLowerCase() == 'self_review';

  /// Highest score: `scale`, `score_scale`, `scoreScale` or `scale_max`; 1..5 when absent.
  static int scaleOf(Map<String, dynamic> d) {
    for (final k in const ['scale', 'score_scale', 'scoreScale', 'scale_max', 'scaleMax']) {
      final v = d[k];
      final n = v is num ? v.toInt() : (v is Map ? int.tryParse('${v['max'] ?? ''}') : int.tryParse('${v ?? ''}'));
      if (n != null && n >= 2 && n <= 100) return n;
    }
    return 5;
  }

  static int? scoreOf(dynamic v) => v is num ? v.round() : int.tryParse('${v ?? ''}');

  /// Body for POST /self from the edited values. Scores outside 1..scale are left out; an empty
  /// actual is left out (the server keeps what it had).
  static Map<String, dynamic> buildBody({
    required Map<int, int?> goalScores,
    required Map<int, String> actuals,
    required Map<String, int?> competencyScores,
    required int scale,
    String? comment,
    bool submit = false,
  }) {
    bool ok(int? s) => s != null && s >= 1 && s <= scale;
    final goalNos = {...goalScores.keys, ...actuals.keys}.toList()..sort();
    final goals = <Map<String, dynamic>>[];
    for (final no in goalNos) {
      final s = goalScores[no];
      final a = (actuals[no] ?? '').trim();
      if (!ok(s) && a.isEmpty) continue;
      goals.add({
        'goalNo': no,
        if (ok(s)) 'selfScore': s,
        if (a.isNotEmpty) 'actual': num.tryParse(a) ?? a,
      });
    }
    final comps = [
      for (final e in competencyScores.entries)
        if (ok(e.value)) {'competencyId': num.tryParse(e.key) ?? e.key, 'selfScore': e.value},
    ];
    final c = (comment ?? '').trim();
    return {
      'goals': goals,
      'competencies': comps,
      if (c.isNotEmpty) 'comment': c,
      'submit': submit,
    };
  }

  /// Audit round 2 (16 Oct): the contract check did not name the /self body keys and the server
  /// drops unknown keys silently, so each camelCase key is also sent in snake_case
  /// (goalNo + goal_no, selfScore + self_score, competencyId + competency_id).
  static Map<String, dynamic> withSnakeKeys(Map<String, dynamic> body) {
    const twins = {'goalNo': 'goal_no', 'selfScore': 'self_score', 'competencyId': 'competency_id'};
    Map<String, dynamic> row(dynamic e) {
      final m = Map<String, dynamic>.from(e as Map);
      for (final t in twins.entries) {
        if (m.containsKey(t.key) && !m.containsKey(t.value)) m[t.value] = m[t.key];
      }
      return m;
    }
    return {
      ...body,
      if (body['goals'] is List) 'goals': [for (final g in body['goals'] as List) if (g is Map) row(g)],
      if (body['competencies'] is List) 'competencies': [for (final c in body['competencies'] as List) if (c is Map) row(c)],
    };
  }

  /// Names of what still has no self score (submit needs every goal and competency scored).
  /// Audit 23 Oct (F4-05): the one key a goal's score is kept under — a goal without goal_no is 0
  /// both when the screen stores it and when the check reads it (it was stored at 0, read at -1).
  static int goalKey(dynamic goalNo) => scoreOf(goalNo) ?? 0;

  static List<String> missingScores({
    required List<Map<String, dynamic>> goals,
    required List<Map<String, dynamic>> competencies,
    required Map<int, int?> goalScores,
    required Map<String, int?> competencyScores,
    required int scale,
  }) {
    bool ok(int? s) => s != null && s >= 1 && s <= scale;
    return [
      for (final g in goals)
        if (!ok(goalScores[goalKey(g['goal_no'])])) '${g['title'] ?? 'Goal ${g['goal_no']}'}',
      for (final c in competencies)
        if (!ok(competencyScores['${c['competency_id']}'])) '${c['name'] ?? c['code'] ?? 'Competency'}',
    ];
  }
}
