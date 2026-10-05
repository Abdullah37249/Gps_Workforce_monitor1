// v9.1: the Schedule period filter as a pure function (unit-tested in
// test/schedule_filter_test.dart with the exact /config visits shape).

DateTime? scheduleDateOf(Map<String, dynamic> r) {
  final raw = r['SCHEDULE_DATE'] ?? r['schedule_date'] ?? r['ROUTE_DATE'] ?? r['route_date'];
  if (raw == null || raw.toString().isEmpty) return null;
  return DateTime.tryParse(raw.toString());
}

bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

bool sameWeek(DateTime a, DateTime b) {
  final start = DateTime(b.year, b.month, b.day).subtract(Duration(days: b.weekday - 1));
  final end = start.add(const Duration(days: 6));
  final d = DateTime(a.year, a.month, a.day);
  return !d.isBefore(start) && !d.isAfter(end);
}

/// period: Daily | Weekly | Monthly | Kanban. [pickedDay] (a tapped calendar day) wins
/// over the week / month; Daily is always [today].
List<Map<String, dynamic>> filterSchedule(List<Map<String, dynamic>> items,
    {required String period, required DateTime reference, DateTime? pickedDay, required DateTime today}) {
  if (period == 'Kanban') return items;
  return items.where((r) {
    final d = scheduleDateOf(r);
    if (d == null) return false;
    if (pickedDay != null && period != 'Daily') return sameDay(d, pickedDay);
    return switch (period) {
      'Weekly' => sameWeek(d, reference),
      'Monthly' => d.year == reference.year && d.month == reference.month,
      _ => sameDay(d, today),
    };
  }).toList();
}
