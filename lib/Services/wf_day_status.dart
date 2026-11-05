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
