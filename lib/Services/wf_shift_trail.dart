// ═══════════════════════════════════════════════════════════════════════════
// wf_shift_trail.dart — Live location (24 Oct, owner): the old iPhone app let an employee see
// where they are and where they went. Sent points are deleted from SQLite and the server has no
// "my route" call, so the tracker keeps a small copy of the open shift's kept fixes here.
// Only for the screen: never sent, never used for attendance. Reset at each new clock-in.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class TrailPoint {
  final double lat, lng;
  final int atMs;
  const TrailPoint(this.lat, this.lng, this.atMs);
}

class WfShiftTrail {
  WfShiftTrail._();

  static const String _pref = 'wf_shift_trail';
  static const int maxPoints = 1500;

  /// Pure: [raw] with one fix added. A new [clockIn] starts a fresh trail; the oldest fixes
  /// are dropped past [maxPoints]; a fix older than the last one is ignored.
  static Map<String, dynamic> add(Map<String, dynamic>? raw, String clockIn, double lat, double lng, int atMs) {
    final same = raw != null && raw['clockIn'] == clockIn && raw['p'] is List;
    final pts = same ? List<dynamic>.from(raw['p'] as List) : <dynamic>[];
    if (pts.isNotEmpty && pts.last is List && ((pts.last as List)[2] as num) > atMs) {
      return {'clockIn': clockIn, 'p': pts};
    }
    pts.add([double.parse(lat.toStringAsFixed(6)), double.parse(lng.toStringAsFixed(6)), atMs]);
    if (pts.length > maxPoints) pts.removeRange(0, pts.length - maxPoints);
    return {'clockIn': clockIn, 'p': pts};
  }

  /// Pure: the trail of [raw] for [clockIn] (empty for another shift or bad data).
  static List<TrailPoint> parse(Map<String, dynamic>? raw, String clockIn) {
    if (raw == null || raw['clockIn'] != clockIn || raw['p'] is! List) return const [];
    final out = <TrailPoint>[];
    for (final e in raw['p'] as List) {
      if (e is List && e.length >= 3 && e[0] is num && e[1] is num && e[2] is num) {
        out.add(TrailPoint((e[0] as num).toDouble(), (e[1] as num).toDouble(), (e[2] as num).toInt()));
      }
    }
    return out;
  }

  static Map<String, dynamic>? _read(SharedPreferences prefs) {
    try {
      final s = prefs.getString(_pref);
      return s == null ? null : Map<String, dynamic>.from(jsonDecode(s) as Map);
    } catch (_) {
      return null;
    }
  }

  /// Called by the tracker for every kept fix. Never throws.
  static Future<void> record(SharedPreferences prefs, double lat, double lng, int atMs) async {
    try {
      final ci = prefs.getString('clockInTime') ?? '';
      if (ci.isEmpty) return;
      await prefs.setString(_pref, jsonEncode(add(_read(prefs), ci, lat, lng, atMs)));
    } catch (_) {}
  }

  /// The open shift's trail, oldest first (empty when clocked out).
  static Future<List<TrailPoint>> current() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final ci = prefs.getString('clockInTime') ?? '';
      if (ci.isEmpty || prefs.getBool('isClockedIn') != true) return const [];
      return parse(_read(prefs), ci);
    } catch (_) {
      return const [];
    }
  }
}
