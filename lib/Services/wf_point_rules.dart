// ═══════════════════════════════════════════════════════════════════════════
// wf_point_rules.dart — v10.10: what POST /locations accepts (Work-Force, MOBILE_API §21).
//
// The server takes points from the last 35 days and at most 10 minutes in the future; ONE point
// outside that refuses the WHOLE batch (400 VALIDATION_FAILED, path "points"). Such points are
// set aside before a batch is built, and a batch the server still refuses is halved until the bad
// points are found, so they never block the others.
// ═══════════════════════════════════════════════════════════════════════════
import 'wf_api.dart';

class WfPointRules {
  WfPointRules._();

  static const Duration maxAge = Duration(days: 35);
  static const Duration maxAhead = Duration(minutes: 10);

  /// The point's own time (UTC): `at_utc` when saved, else its local date + time.
  static DateTime pointTime(Map<String, dynamic> r) {
    final saved = DateTime.tryParse('${r['at_utc'] ?? ''}');
    final at = saved ??
        WfApi.parseLocal(r['locationtracking_date']?.toString(), r['locationtracking_time']?.toString()) ??
        DateTime.now();
    return at.toUtc();
  }

  /// Pure: null when the server takes a point made at [at]; otherwise why not. A small margin
  /// (1 h / 1 min) keeps a point from going stale between this check and the upload.
  static String? rejectReason(DateTime at, DateTime now) {
    final u = at.toUtc(), n = now.toUtc();
    if (u.isBefore(n.subtract(maxAge - const Duration(hours: 1)))) return 'too old for the server';
    if (u.isAfter(n.add(maxAhead - const Duration(minutes: 1)))) return 'time in the future';
    return null;
  }

  /// Splits [items] by halving until every refused part is a single item. [send] posts a list and
  /// returns its status. Returns the items refused on their own (status 400); stops early (and
  /// returns null) on any answer other than 200 / 400, so the rest is kept for later.
  static Future<List<T>?> findRefused<T>(List<T> items, Future<int> Function(List<T>) send) async {
    if (items.isEmpty) return const [];
    final s = await send(items);
    if (s == 200) return const [];
    if (s != 400) return null;
    if (items.length == 1) return items;
    final mid = items.length ~/ 2;
    final a = await findRefused(items.sublist(0, mid), send);
    if (a == null) return null;
    final b = await findRefused(items.sublist(mid), send);
    if (b == null) return null;
    return [...a, ...b];
  }
}
