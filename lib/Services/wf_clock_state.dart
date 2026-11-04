// ═══════════════════════════════════════════════════════════════════════════
// wf_clock_state.dart — prod 4 Nov (MSFAB1 EMP-0007, build 86; owner approved F1–F3):
// "If someone is clocked out in actual — then in reality both app and server should be on the
// same page."
//
// The native service clocked the employee out at 14:14 (location off, 2-min grace) and the clock-out
// reached the server, but at the next app start the home card showed "Clocked in" again with a
// running timer: AttendanceViewModel restored the session from the saved clock-in time alone,
// after the card had already applied the automatic clock-out.
//
//   F1  restore "clocked in" on start only when every saved flag agrees
//       ([mayRestoreClockIn]), checked again after the slow deadline lookup.
//   F2  the background automatic clock-out also clears the saved clock-in time
//       (WfNativeClockOut), so a later start has nothing stale to restore.
//   F3  the card shows clocked out when a clock-out for its current clock-in already exists:
//       this phone's own clock-out row, or the server's own closed session
//       ([serverClosedSession]).
//
// Honest: nothing here makes a clock-out or a time. It only stops showing a session that a real
// record (the phone's or the server's) already ended. The gap stays visible.
// ═══════════════════════════════════════════════════════════════════════════

/// F1, pure: may the saved clock-in be shown as a running session on start?
/// [isClockedIn] null (an old install without the flag) still restores, as before.
bool mayRestoreClockIn({
  required String? clockInTime,
  required bool? isClockedIn,
  required bool? timerFrozen,
  required bool? criticalEventPending,
}) =>
    (clockInTime ?? '').trim().isNotEmpty &&
    isClockedIn != false &&
    timerFrozen != true &&
    criticalEventPending != true;

/// F3, pure: the server's own closed session for this phone's current clock-in, or null.
/// Matched by the server session id the clock-in reply gave, or else by the clock-in instant
/// (within [slack]); the session must be closed (open false) with a clock-out on record.
/// Only a FRESH server day may be passed (a kept copy can be older than the phone's state).
Map<dynamic, dynamic>? serverClosedSession(
  Object? day, {
  String? sessionId,
  DateTime? clockIn,
  Duration slack = const Duration(seconds: 90),
}) {
  final l = day is Map ? day['clockSessions'] : null;
  if (l is! List) return null;
  final sid = (sessionId ?? '').trim();
  for (final s in l.whereType<Map>()) {
    final byId = sid.isNotEmpty && '${s['id'] ?? ''}' == sid;
    var byTime = false;
    if (!byId && clockIn != null) {
      final inMap = s['in'];
      final at = inMap is Map ? DateTime.tryParse('${inMap['at'] ?? ''}') : null;
      byTime = at != null && at.toUtc().difference(clockIn.toUtc()).abs() <= slack;
    }
    if (!byId && !byTime) continue;
    final closed = s['open'] == false && s['out'] is Map && (s['out'] as Map)['at'] != null;
    return closed ? s : null;   // the matching session decides; an open one = nothing to do
  }
  return null;
}
