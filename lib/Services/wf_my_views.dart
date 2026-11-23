// ═════════════════════════════════════════════════════════════════════════════
// WfMyViews — MOBILE_API §18.12 GET /me/month and §18.15 GET /me/record (owner 16 Oct)
//
// Read-only views of the server's own attendance for the signed-in employee, per month
// (YYYY-MM, company time). Each month is cached with its ETag: If-None-Match → 304 keeps the
// copy; offline the last copy is shown (with the time it was fetched).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'wf_day_status.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

class MonthView {
  final Map<String, dynamic>? data;
  final DateTime? fetchedAt;
  final bool fromCache;
  /// Audit (selfservice): why the refresh failed when it was NOT a network problem (null = offline / ok).
  final String? problem;
  const MonthView(this.data, this.fetchedAt, this.fromCache, [this.problem]);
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
    String? problem;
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
        problem = plainHttpReason(500);
      } else {
        problem = plainHttpReason(r.statusCode);
      }
    } catch (_) {
      // network / timeout / client error → offline; the saved copy is shown
    }
    return MonthView(cached, cachedAt, true, problem);
  }

  /// Pure (D-182, §38): the day's overtime decision in plain words (" · waiting for approval").
  static String overtimeWords(Object? status, Object? approvedMinutes) => switch ('${status ?? ''}') {
        'pending' => ' · waiting for approval',
        'approved' => (approvedMinutes is num && approvedMinutes > 0) ? ' · approved ${hm(approvedMinutes)}' : ' · approved',
        'rejected' => ' · not approved',
        _ => '',
      };

  /// Pure (audit selfservice): plain words for an HTTP refusal that carried no usable message.
  static String plainHttpReason(int status) {
    if (status == 401) return 'Your sign-in has expired. Please sign in again.';
    if (status == 403) return 'You do not have access to this.';
    if (status == 404) return 'Not available yet — try again later.';
    if (status == 423) return 'Your account is locked. Contact HR.';
    if (status == 426) return 'Please update the app to continue.';
    if (status >= 500) return 'The server had a problem. Please try again shortly.';
    return 'Something went wrong. Please try again.';
  }

  /// prod test (19 Oct): "Late 0" in the summary while today's row said late 7 h 36 m — the server's
  /// total counts closed days only. Pure: the late days as the rows show them (the larger count).
  static int lateDays(Map totals, List<Map> days) {
    final fromRows = days.where((d) => (d['lateMinutes'] as num? ?? 0) > 0).length;
    final total = (totals['late'] as num?)?.toInt() ?? 0;
    return fromRows > total ? fromRows : total;
  }

  /// Pure: minutes as "7 h 21 m" ("0 m" for 0 / null).
  static String hm(Object? minutes) {
    final m = (minutes is num) ? minutes.round() : 0;
    if (m <= 0) return '0 m';
    final h = m ~/ 60, r = m % 60;
    return h == 0 ? '$r m' : (r == 0 ? '$h h' : '$h h $r m');
  }

  /// Pure: tone for a §18.12 day status.
  /// The day's status for the card: a saved copy can keep yesterday "in_progress" after the
  /// server closed it (Infinix offline test, 30 Oct) — an earlier day then reads "missing_punch"
  /// ("Missing clock-out") until the next refresh brings the server's word.
  static String dayStatus(Map day, DateTime now) {
    final status = '${day['status'] ?? ''}';
    if (status != 'in_progress') return status;
    // owner 5 Nov: "Came · clocked out" is no missing clock-out (its verdict comes after the shift)
    if (dayFlags(day).contains(kFlagClockedOutEarly)) return status;
    final d = DateTime.tryParse('${day['date'] ?? ''}');
    if (d == null) return status;
    final today = DateTime(now.year, now.month, now.day);
    return DateTime(d.year, d.month, d.day).isBefore(today) ? 'missing_punch' : status;
  }

  static String tone(String status) => switch (status) {
        'present' || 'weekly_off_worked' || 'holiday_worked' => 'success',
        'late' || 'half_day' || 'missing_punch' => 'warning',
        'absent' || 'no_shift' => 'danger',
        'in_progress' => 'info',
        _ => 'neutral',
      };
}
