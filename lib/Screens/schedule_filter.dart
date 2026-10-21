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

/// Owner (21 Oct, Pixel): the Schedule tab said "Nothing scheduled" while Field Ops showed a
/// beat (BT-001, 5 shops) for today — the tab read only /config visits. The beat plan
/// (GET /field-ops/plan, WfFieldOps.plan) as Schedule rows: target 'beat' (listed under
/// Locations, never Routes), no SCHEDULE_NO (no Start / Done here — visits are logged in Field Ops).
/// An off day, no date or no shops → none.
List<Map<String, dynamic>> beatPlanRows(Map? plan) {
  if (plan == null || plan['off'] != null) return const [];
  final date = '${plan['date'] ?? ''}';
  final shops = plan['shops'];
  if (date.isEmpty || DateTime.tryParse(date) == null || shops is! List) return const [];
  return [
    for (final s in shops.whereType<Map>())
      {
        'target': 'beat',
        'SCHEDULE_DATE': date,
        'LOCATION_NAME': '${s['name'] ?? s['code'] ?? 'Shop'}',
        'schedule_code': '${s['code'] ?? ''}',
        'title': [s['beat_code'], s['beat_name']].where((v) => v != null && '$v'.trim().isNotEmpty).join(' · '),
        'notes': '${s['area_name'] ?? ''}',
        'lat_in': s['latitude'],
        'lng_in': s['longitude'],
        '_beat_visited': s['visited'] == true,
      }
  ];
}
