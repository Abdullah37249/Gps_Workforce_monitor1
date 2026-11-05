// ═══════════════════════════════════════════════════════════════════════════
// wf_loc_off_grace.dart — owner 5 Nov: location services OFF during a shift = immediate automatic
// clock-out, at the moment it went off. No grace period, countdown or warning first. (The 2-minute
// grace of run 2 / F38 is removed and must not come back.) A missing GPS fix with location ON is
// never a clock-out. The native service (LocationMonitorService) stamps the off moment in
// wf_loc_off_since (ms) when Android reports it; whichever side acts first uses that time.
// ═══════════════════════════════════════════════════════════════════════════

const String kLocOffSince = 'wf_loc_off_since';

/// Pure: the clock-out time in ms — when location went off ([sinceMs], else [now]), never before
/// the clock-in (an off-time left from an earlier session never dates a new one).
int locOffAt(int? sinceMs, DateTime? clockIn, DateTime now) {
  final s = (sinceMs == null || sinceMs <= 0) ? now.millisecondsSinceEpoch : sinceMs;
  final c = clockIn?.millisecondsSinceEpoch ?? 0;
  return s > c ? s : c;
}
