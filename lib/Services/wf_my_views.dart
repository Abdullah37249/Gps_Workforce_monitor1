// ═════════════════════════════════════════════════════════════════════════════
// WfMyViews — MOBILE_API §18.12 GET /me/month and §18.15 GET /me/record (owner 16 Oct)
//
// Read-only views of the server's own attendance for the signed-in employee, per month
// (YYYY-MM, company time). Each month is cached with its ETag: If-None-Match → 304 keeps the
// copy; offline the last copy is shown (with the time it was fetched).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

class MonthView {
  final Map<String, dynamic>? data;
  final DateTime? fetchedAt;
  final bool fromCache;
  const MonthView(this.data, this.fetchedAt, this.fromCache);
}

class WfMyViews {
  WfMyViews._();

  static String monthKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

  static Future<MonthView> month(String month) => _get('/me/month', month);
  static Future<MonthView> record(String month) => _get('/me/record', month);

  static Future<MonthView> _get(String path, String month) async {
    final prefs = await SharedPreferences.getInstance();
    final k = 'wf_view${path.replaceAll('/', '_')}_$month';
    Map<String, dynamic>? cached;
    DateTime? cachedAt;
    try {
      final raw = prefs.getString(k);
      if (raw != null) {
        final j = jsonDecode(raw) as Map;
        cached = Map<String, dynamic>.from(j['data'] as Map);
        cachedAt = DateTime.tryParse('${j['at']}');
      }
    } catch (_) {}
    try {
      final etag = prefs.getString('${k}_etag');
      final r = await WfApi.get('$path?month=$month',
              extra: (cached != null && etag != null && etag.isNotEmpty) ? {'If-None-Match': etag} : null)
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 304 && cached != null) {
        final now = DateTime.now();
        await prefs.setString(k, jsonEncode({'data': cached, 'at': now.toIso8601String()}));
        return MonthView(cached, now, false);
      }
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body);
        if (j is Map) {
          final d = Map<String, dynamic>.from(j);
          final now = DateTime.now();
          await prefs.setString(k, jsonEncode({'data': d, 'at': now.toIso8601String()}));
          final e = r.headers['etag'];
          if (e != null) await prefs.setString('${k}_etag', e);
          return MonthView(d, now, false);
        }
      }
    } catch (_) {}
    return MonthView(cached, cachedAt, true);
  }

  /// Pure: minutes as "7 h 21 m" ("0 m" for 0 / null).
  static String hm(Object? minutes) {
    final m = (minutes is num) ? minutes.round() : 0;
    if (m <= 0) return '0 m';
    final h = m ~/ 60, r = m % 60;
    return h == 0 ? '$r m' : (r == 0 ? '$h h' : '$h h $r m');
  }

  /// Pure: tone for a §18.12 day status.
  static String tone(String status) => switch (status) {
        'present' || 'weekly_off_worked' || 'holiday_worked' => 'success',
        'late' || 'half_day' || 'missing_punch' => 'warning',
        'absent' || 'no_shift' => 'danger',
        'in_progress' => 'info',
        _ => 'neutral',
      };
}
