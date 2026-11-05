// ═══════════════════════════════════════════════════════════════════════════
// wf_loc_off_grace.dart — run 2 (F38, owner's ruling): location turned off during a shift gives a
// 2-minute grace period. Back on in time → nothing happens; still off → clocked out from the
// moment it went off. The native service (LocationMonitorService) keeps the same rule and the
// same start time (wf_loc_off_since, ms), so whichever notices first, the clock-out is the same.
// ═══════════════════════════════════════════════════════════════════════════

const String kLocOffSince = 'wf_loc_off_since';
const Duration kLocOffGrace = Duration(minutes: 2);

/// Pure: has the grace period that started at [sinceMs] run out at [now]?
bool locOffGraceOver(int sinceMs, DateTime now) =>
    now.millisecondsSinceEpoch - sinceMs >= kLocOffGrace.inMilliseconds;

/// Prod 5 Nov (PLAYB1 EMP-0011, owner approved): the grace never starts before the clock-in. An
/// off-time left from an earlier session (clocked out inside its grace, or the app closed) made
/// the next clock-in end 12 s later, dated before it. Every session gets its full 2 minutes.
int locOffGraceStart(int? sinceMs, DateTime? clockIn, DateTime now) {
  final s = (sinceMs == null || sinceMs <= 0) ? now.millisecondsSinceEpoch : sinceMs;
  final c = clockIn?.millisecondsSinceEpoch ?? 0;
  return s > c ? s : c;
}
