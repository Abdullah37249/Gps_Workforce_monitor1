// ═══════════════════════════════════════════════════════════════════════════
// wf_timeline.dart — v10.12 (MOBILE_API §18.16): the employee's own day.
//
//   GET  /me/timeline?date=YYYY-MM-DD → {day, rows, summary}  (today or the last 31 days)
//   POST /me/timeline/:id/note {clientRef, text}  → {id, status:'pending', duplicate}
//        404 not yours · 409 NOTE_PENDING · 409 TOO_OLD · 400 text under 3 characters
//
// Labels and explanations come ready to show from the server. A note keeps the same clientRef
// for the same row and text, so a re-send after a lost answer is not a second note.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'wf_api.dart';

class TimelineNote {
  final String id, status, text;
  final String? decisionNote;
  const TimelineNote(this.id, this.status, this.text, this.decisionNote);

  static TimelineNote? from(dynamic m) {
    if (m is! Map) return null;
    return TimelineNote('${m['id'] ?? ''}', '${m['status'] ?? 'pending'}', '${m['text'] ?? ''}',
        m['decisionNote'] == null ? null : '${m['decisionNote']}');
  }
}

class TimelineRow {
  final String id, kind, category, label, why, confidence, severity;
  final DateTime? at, endedAt;
  final int? minutes;
  final TimelineNote? note;
  const TimelineRow({
    required this.id, required this.kind, required this.category, required this.label, required this.why,
    required this.confidence, required this.severity, this.at, this.endedAt, this.minutes, this.note,
  });

  /// A gap: a connection period, or an event with an end and minutes ("GPS gap …").
  bool get isGap => kind == 'period' || (kind == 'event' && endedAt != null && (minutes ?? 0) > 0);

  /// Only gaps can be explained, and only one note waits at a time.
  bool get canExplain => isGap && note?.status != 'pending' && note?.status != 'accepted';

  /// E2E 21 Nov: "Explain this" on the day the gap began — not on every later day it still shows
  /// as open (old Wi-Fi states carried the button on today's page).
  bool canExplainOn(DateTime day) =>
      canExplain && (at == null || !at!.isBefore(DateTime(day.year, day.month, day.day)));

  static TimelineRow from(Map m) {
    int? i(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    DateTime? t(dynamic v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();
    return TimelineRow(
      id: '${m['id'] ?? ''}',
      kind: '${m['kind'] ?? 'event'}',
      category: '${m['category'] ?? ''}',
      label: '${m['label'] ?? ''}',
      why: '${m['why'] ?? ''}',
      confidence: '${m['confidence'] ?? 'unverified'}',
      severity: '${m['severity'] ?? 'info'}',
      at: t(m['at']),
      endedAt: t(m['endedAt']),
      minutes: i(m['minutes']),
      note: TimelineNote.from(m['note']),
    );
  }
}

class TimelineDay {
  final String day;
  final List<TimelineRow> rows;
  final Map<String, dynamic>? summary;
  const TimelineDay(this.day, this.rows, this.summary);

  int? get dutyMinutes => (summary?['dutyMinutes'] as num?)?.toInt();
  int? get onlineMinutes => (summary?['onlineMinutes'] as num?)?.toInt();
  num? get gpsCoveragePct => summary?['gpsCoveragePct'] as num?;

  static TimelineDay parse(Map m) {
    // E2E 21 Nov: Wi-Fi periods from October showed on today's page — a row that ended before this
    // day began is not part of it
    final dayStart = DateTime.tryParse('${m['day'] ?? ''}');
    final rows = [
      for (final r in (m['rows'] as List? ?? const []))
        if (r is Map) TimelineRow.from(r),
    ].where((r) => dayStart == null || r.endedAt == null || !r.endedAt!.isBefore(dayStart)).toList()
      ..sort((a, b) => (a.at ?? DateTime(0)).compareTo(b.at ?? DateTime(0)));
    return TimelineDay('${m['day'] ?? ''}', rows, m['summary'] is Map ? Map<String, dynamic>.from(m['summary']) : null);
  }
}

/// Result of sending a note: ok, or the message to show.
class NoteResult {
  final bool ok;
  final String? message;
  const NoteResult.ok() : ok = true, message = null;
  const NoteResult.fail(this.message) : ok = false;
}

class WfTimeline {
  WfTimeline._();

  static const int daysBack = 31;
  static const int minNote = 3, maxNote = 1000;

  static String dayOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Throws on no internet; returns null when the server refuses.
  static Future<TimelineDay?> load(DateTime date) async {
    final r = await WfApi.get('/me/timeline?date=${dayOf(date)}');
    if (r.statusCode != 200) return null;
    final j = jsonDecode(r.body);
    return j is Map ? TimelineDay.parse(j) : null;
  }

  /// Pure: the same row + text always gives the same clientRef (repeat-safe).
  static String noteRef(String rowId, String text) => WfApi.ref('timeline-note|$rowId|${text.trim()}');

  /// Pure: the message for a refused note.
  static String refusedText(int status, String code) {
    if (status == 409 && code == 'NOTE_PENDING') return 'Your explanation for this is already waiting for your manager.';
    if (status == 409 && code == 'TOO_OLD') return 'This day is too old to explain (more than $daysBack days ago).';
    if (status == 404) return 'This entry could not be found. Pull down to refresh.';
    if (status == 400) return 'Please write at least $minNote characters.';
    return 'Could not send your explanation. Please try again.';
  }

  static Future<NoteResult> sendNote(String rowId, String text) async {
    final t = text.trim();
    if (t.length < minNote) return const NoteResult.fail('Please write at least $minNote characters.');
    try {
      final r = await WfApi.post('/me/timeline/${Uri.encodeComponent(rowId)}/note',
          {'clientRef': noteRef(rowId, t), 'text': t.length > maxNote ? t.substring(0, maxNote) : t});
      if (r.statusCode >= 200 && r.statusCode < 300) return const NoteResult.ok();
      return NoteResult.fail(refusedText(r.statusCode, WfApi.errorCode(r)));
    } catch (_) {
      return const NoteResult.fail('Can\'t reach Work-Force right now. Your explanation was not sent; please try again.');
    }
  }
}
