// Audit 23 Oct (F3-01): "too early to clock in" must judge against the
// nearest real shift-start DateTime, not minutes-of-day, so night shifts
// that wrap midnight are handled correctly.

/// Minutes from [now] until the shift start (HH:mm) nearest to [now]
/// (yesterday's, today's or tomorrow's). Positive = before shift start;
/// zero or negative = shift already started.
int minutesUntilNearestShiftStart(DateTime now, int startHour, int startMinute) {
  final today = DateTime(now.year, now.month, now.day, startHour, startMinute);
  final candidates = [
    DateTime(now.year, now.month, now.day - 1, startHour, startMinute),
    today,
    DateTime(now.year, now.month, now.day + 1, startHour, startMinute),
  ];
  DateTime best = today;
  for (final c in candidates) {
    if (c.difference(now).abs() < best.difference(now).abs()) best = c;
  }
  return best.difference(now).inMinutes;
}

/// True when clocking in at [now] is earlier than [allowedMinutesBefore]
/// minutes before the nearest shift start.
bool isTooEarlyForShift(
    DateTime now, int startHour, int startMinute, int allowedMinutesBefore) {
  if (allowedMinutesBefore <= 0) return false;
  final before = minutesUntilNearestShiftStart(now, startHour, startMinute);
  return before > allowedMinutesBefore;
}
