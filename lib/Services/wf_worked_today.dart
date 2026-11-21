// ═══════════════════════════════════════════════════════════════════════════
// wf_worked_today.dart — run 2 (F20/F60, owner's ruling): the home card's "Worked today" counts
// like the server — every clock-in session of the day, minus short breaks. (A lunch break is a
// clock-out, so it is never inside a session.) Display only: the session's own elapsed time,
// which the clock-out sends, is not changed.
//
// Each session's length is kept under its clock-in time (wf_worked_<yyyy-MM-dd>), so the sessions
// before the current one add up after a re-clock-in or an app restart.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class WfWorkedToday {
  WfWorkedToday._();

  static String dayOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _key(DateTime clockIn) => 'wf_worked_${dayOf(clockIn)}';

  static Map<String, int> _read(SharedPreferences prefs, String key) {
    try {
      final m = jsonDecode(prefs.getString(key) ?? '{}');
      if (m is! Map) return {};
      return {for (final e in m.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0};
    } catch (_) {
      return {};
    }
  }

  /// Saves the current session's length (seconds) and drops other days.
  static Future<void> record(SharedPreferences prefs, DateTime clockIn, DateTime now) async {
    final key = _key(clockIn);
    final m = _read(prefs, key)..[clockIn.toIso8601String()] = now.difference(clockIn).inSeconds.clamp(0, 86400 * 2);
    for (final k in prefs.getKeys().where((k) => k.startsWith('wf_worked_') && k != key).toList()) {
      await prefs.remove(k);
    }
    await prefs.setString(key, jsonEncode(m));
  }

  /// Seconds worked today in sessions BEFORE the one that started at [clockIn].
  static int earlierSeconds(SharedPreferences prefs, DateTime clockIn) {
    final me = clockIn.toIso8601String();
    return _read(prefs, _key(clockIn)).entries.where((e) => e.key != me).fold(0, (a, e) => a + e.value);
  }

  /// Sessions today (the current one included once it has been recorded).
  static int sessions(SharedPreferences prefs, DateTime clockIn) => _read(prefs, _key(clockIn)).length;

  // ── Owner (15 Oct): the last automatic clock-out, said plainly on the home card ──
  static const String kLastAutoOut = 'wf_last_auto_out';   // {"atMs":…, "reason":"…"}

  static Future<void> noteAutoOut(SharedPreferences prefs, DateTime at, String reason) =>
      prefs.setString(kLastAutoOut, jsonEncode({'atMs': at.millisecondsSinceEpoch, 'reason': reason}));

  /// Pure: why, in plain words, from the native reason text.
  static String autoOutWhy(String reason) {
    final r = reason.toLowerCase();
    if (r.contains('shift end')) return 'shift end';
    if (r.contains('location off')) return 'user turned location off';
    if (r.contains('permission')) return 'location permission removed';
    if (r.contains('auto time')) return 'automatic time turned off';
    if (r.contains('overtime rules')) return 'overtime rules changed';   // owner 21 Nov
    if (r.contains('overtime')) return 'overtime ended';
    if (r.contains('midnight')) return 'end of day';
    return 'by the app';
  }

  /// Pure: "Clocked out automatically at 2:15 PM (shift end)" — only for today, else null.
  static String? autoOutLine(String? raw, DateTime now, String Function(DateTime) hm) {
    try {
      final m = jsonDecode(raw ?? '') as Map;
      final at = DateTime.fromMillisecondsSinceEpoch((m['atMs'] as num).toInt());
      if (dayOf(at) != dayOf(now)) return null;
      return 'Clocked out automatically at ${hm(at)} (${autoOutWhy('${m['reason'] ?? ''}')})';
    } catch (_) {
      return null;
    }
  }

  /// Pure: "Today 3 h 56 m · 3 sessions" (minutes only).
  static String todayLine(int seconds, int sessions) {
    final m = seconds ~/ 60;
    final t = m >= 60 ? '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m' : '$m m';
    // Owner 10 Nov (Pixel): "Total today" so the day's total is never read as the last session
    return 'Total today $t${sessions > 1 ? ' · $sessions sessions' : ''}';
  }

  /// Contract (15 Oct): the phone's own count, shown only offline — marked as an estimate.
  static String estimated(String line) => line.isEmpty ? line : '$line (estimated)';

  /// Pure: the "Worked today" text.
  static String text({required int earlierSec, required Duration session, required int breakSec}) {
    var s = earlierSec + session.inSeconds - breakSec;
    if (s < 0) s = 0;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(s ~/ 3600)}:${two((s ~/ 60) % 60)}:${two(s % 60)}';
  }
}
