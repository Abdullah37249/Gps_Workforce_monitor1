// ═══════════════════════════════════════════════════════════════════════════
// wf_day_status.dart — owner 5 Nov (PLAYB1 Shan Ali): nobody is "Absent" while their shift still
// runs. The server (release after 1.30.0) marks such a day:
//   • no clock-in yet          → status 'absent'      + flag 'not_in_yet'        → "Not in yet"
//   • came, clocked out early  → status 'in_progress' + flag 'clocked_out_early' → "Came · clocked out (N worked)"
//   • team view: item.state 'came_left'; /me/month totals.cameLeft; team summary.cameLeft
// The verdict (Absent / Half day) comes only after the shift end. Before that release the server
// sends the old values; a missing flag / key is read as "not this case" / zero.
// Words and sentences are the portal's (Work-Force Dev, 5 Nov).
// ═══════════════════════════════════════════════════════════════════════════

const String kFlagClockedOutEarly = 'clocked_out_early';
const String kFlagNotInYet = 'not_in_yet';

List<String> dayFlags(Map d) => [for (final f in (d['flags'] is List ? d['flags'] as List : const [])) '$f'];

/// Came today and clocked out with too little time so far (the shift still runs).
bool isCameLeft(Map d) =>
    '${d['state'] ?? ''}' == 'came_left' ||
    ('${d['status'] ?? ''}' == 'in_progress' && dayFlags(d).contains(kFlagClockedOutEarly));

/// No clock-in yet and the shift still runs.
bool isNotInYet(Map d) =>
    '${d['state'] ?? ''}' == 'not_in' ||
    ('${d['status'] ?? ''}' == 'absent' && dayFlags(d).contains(kFlagNotInYet));

String _hm(Object? minutes) {
  final m = (minutes is num) ? minutes.round() : int.tryParse('${minutes ?? ''}') ?? 0;
  if (m <= 0) return '0 min';
  final h = m ~/ 60, r = m % 60;
  return h == 0 ? '$r min' : (r == 0 ? '$h h' : '$h h $r min');
}

/// "Came · clocked out (25 min worked)".
String cameLeftWords(Object? workedMinutes) => 'Came · clocked out (${workedWords(workedMinutes)})';

/// "25 min worked".
String workedWords(Object? workedMinutes) => '${_hm(workedMinutes)} worked';

/// The words for a running-shift day, or null → the screen keeps its own words.
String? runningDayWords(Map d) =>
    isCameLeft(d) ? cameLeftWords(d['workedMinutes']) : isNotInYet(d) ? 'Not in yet' : null;

/// The portal's one-sentence explanation for a running-shift day (null otherwise).
String? runningDayHelp(Map d) => isCameLeft(d)
    ? dayStatusHelp['came_left']
    : isNotInYet(d) ? dayStatusHelp['not_in_yet'] : null;

/// The portal's chip sentences (Work-Force Dev, 5 Nov).
const Map<String, String> dayStatusHelp = {
  'not_in_yet': 'The shift has not ended and there is no clock-in yet; it becomes Absent only after the shift end.',
  'came_left': 'Came today but is clocked out with too little time so far; Absent or Half day is decided only after the shift end.',
  'absent': 'The shift is over and the person never came, or worked less than the absent limit of the shift rule.',
  'present': 'Came within the grace time and worked enough hours for a full day.',
  'late': 'Came after the shift start plus the grace time.',
  'half_day': 'The shift is over and the hours worked count as a half day under the shift rule.',
  'in_progress': 'Clocked in and still working.',
  'incomplete': 'Clocked in, but no clock-out was received after the shift.',
  'missing_in': 'A clock-out was received without a clock-in.',
  'leave': 'On approved leave.',
  'weekly_off': 'A weekly off under the shift rule or roster.',
  'holiday': 'A public holiday in the company calendar.',
  'no_shift': 'No shift rule applies to this day.',
};

// ── Late-synced records (Work-Force Dev, 5 Nov, MOBILE_API §18.12.1; release after 1.30.0) ──────
// /me/day and /me/month days[] carry `sync`: null, or {state, label, originalStatus, receivedAt}
// when records the phone sent after the shift end changed the day. The server's `label` is shown
// as sent; for `delayed` the old status is struck through before the real one.

class DaySync {
  final String state;            // delayed | review | after_limit | accepted | kept
  final String label;            // the server's words
  final String? originalStatus;  // the status shown before the late records (delayed only)
  final String? receivedAt;      // company time "YYYY-MM-DD HH:MM"
  const DaySync(this.state, this.label, this.originalStatus, this.receivedAt);

  /// Strike the old status through (only when the day really changed).
  bool get showsOriginal => state == 'delayed' && (originalStatus ?? '').isNotEmpty;

  /// "Received on 05 Nov 2026, 18:40" (the server's company time, as sent when unparsable).
  String? get receivedLine {
    final r = (receivedAt ?? '').trim();
    if (r.isEmpty) return null;
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})').firstMatch(r);
    if (m == null) return 'Received on $r';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final mo = int.parse(m[2]!);
    if (mo < 1 || mo > 12) return 'Received on $r';
    return 'Received on ${m[3]} ${months[mo - 1]} ${m[1]}, ${m[4]}:${m[5]}';
  }
}

const Map<String, String> _syncFallback = {
  'delayed': 'Sync delayed',
  'review': 'Sync delayed · needs HR review',
  'after_limit': 'Synced after the permitted threshold',
  'accepted': 'Sync delayed · accepted by HR',
  'kept': 'Late records not accepted by HR',
};

/// The day's late-sync note, or null (no `sync`, an old server, or an unknown shape).
DaySync? daySync(Map d) {
  final s = d['sync'];
  if (s is! Map) return null;
  final state = '${s['state'] ?? ''}'.trim();
  final sent = '${s['label'] ?? ''}'.trim();
  final label = sent.isNotEmpty ? sent : _syncFallback[state];
  if (label == null) return null;
  String? str(Object? v) => v == null || '$v'.trim().isEmpty ? null : '$v'.trim();
  return DaySync(state, label, str(s['originalStatus']), str(s['receivedAt']));
}

/// Plain words for a day status code (for the struck-through original status).
String dayStatusName(String s) => switch (s) {
      'present' => 'Present', 'late' => 'Late', 'absent' => 'Absent', 'half_day' => 'Half day',
      'in_progress' => 'Still clocked in', 'incomplete' || 'missing_punch' => 'Clock-out missing',
      'missing_in' => 'Clock-in missing', 'leave' => 'On leave', 'weekly_off' => 'Weekly off',
      'holiday' => 'Holiday', 'no_shift' => 'No shift',
      _ => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1).replaceAll('_', ' ')}',
    };

/// One line for list rows that show plain text: "Sync delayed (was Absent) · Received on …".
String? daySyncText(Map d) {
  final s = daySync(d);
  if (s == null) return null;
  return [
    s.showsOriginal ? '${s.label} (was ${dayStatusName(s.originalStatus!)})' : s.label,
    if (s.receivedLine != null) s.receivedLine!,
  ].join(' · ');
}
