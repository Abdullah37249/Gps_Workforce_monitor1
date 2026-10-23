// ═════════════════════════════════════════════════════════════════════════════
// wf_legacy_report.dart — 23 Oct (v1.14.0 contract, owner): proof that the old store app's unsent
// records reached the new server. Counted when the first sign-in decides their fate, then sent
// ONCE as the device event LEGACY_IMPORT_REPORT {kept, sent, refused, waiting, deleted} ×
// {clockIn, clockOut, points, selfies} — when nothing is waiting any more, or after 7 days.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import 'wf_device_events.dart';
import 'wf_refused.dart';
import 'wf_server_switch.dart';

class WfLegacyReport {
  WfLegacyReport._();

  static const String kPending = 'wf_legacy_report';   // {startedAt, kept:{…}}
  static const List<String> kinds = ['clockIn', 'clockOut', 'points', 'selfies'];
  static const Duration giveUpAfter = Duration(days: 7);

  /// The old app's records still on the phone, by kind.
  static Future<Map<String, int>> _waiting() async {
    final c = await DBHelper().getUnpostedCountsFromDB();
    var selfies = c['Selfie'] ?? 0;
    try {
      if ((await SharedPreferences.getInstance()).getBool('flutter.selfie_pending') ?? false) selfies++;
    } catch (_) {}
    return {'clockIn': c['Clock In'] ?? 0, 'clockOut': c['Clock Out'] ?? 0,
      'points': (c['GPS Track'] ?? 0) + (c['Location'] ?? 0), 'selfies': selfies};
  }

  /// Pure: the kind of a "Not accepted" entry (null = not one of the four).
  static String? kindOfRefused(Map e) {
    final stream = '${e['stream'] ?? ''}', what = '${e['what'] ?? ''}'.toLowerCase();
    if (stream == 'Attendance') return what.contains('out') ? 'clockOut' : 'clockIn';
    if (stream == 'Location') return 'points';
    if (stream == 'Selfies') return 'selfies';
    return null;
  }

  /// Pure: refused old records — entries dated before the switch [since].
  static Map<String, int> refusedOf(List<Map> entries, DateTime? since) {
    final out = {for (final k in kinds) k: 0};
    for (final e in entries) {
      final k = kindOfRefused(e);
      final when = DateTime.tryParse('${e['when'] ?? ''}');
      if (k == null || (since != null && when != null && !when.isBefore(since))) continue;
      out[k] = out[k]! + 1;
    }
    return out;
  }

  /// Pure: the event data. sent = kept − waiting − refused (never below 0).
  static Map<String, dynamic> data({required Map<String, int> kept, Map<String, int>? waiting, Map<String, int>? refused,
      Map<String, int>? deleted}) {
    Map<String, int> z(Map<String, int>? m) => {for (final k in kinds) k: m?[k] ?? 0};
    final w = z(waiting), r = z(refused);
    return {
      'kept': z(kept),
      'sent': {for (final k in kinds) k: ((kept[k] ?? 0) - w[k]! - r[k]!).clamp(0, 1 << 30)},
      'refused': r,
      'waiting': w,
      'deleted': z(deleted),
    };
  }

  static DevEvent _event(Map<String, dynamic> d) => DevEvent('LEGACY_IMPORT_REPORT', DateTime.now().toUtc().toIso8601String(),
      source: 'app', confidence: 'verified', data: {...d, 'summary': 'Old app records after the switch to the new app'});

  /// Same employee signed in: the kept records are counted, then [maybeSend] reports them.
  static Future<void> start() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(kPending) != null) return;
      await prefs.setString(kPending, jsonEncode({'startedAt': DateTime.now().toUtc().toIso8601String(), 'kept': await _waiting()}));
    } catch (_) {}
  }

  /// Another employee signed in: the kept records are deleted — reported at once.
  static Future<void> deleted(Map<String, int> counts) async {
    await WfDeviceEvents.add(_event(data(kept: counts, deleted: counts)));
  }

  /// The old records' counts before they are deleted.
  static Future<Map<String, int>> keptNow() async {
    try { return await _waiting(); } catch (_) { return {for (final k in kinds) k: 0}; }
  }

  /// App start / after a sync: sends the report once nothing is waiting, or after [giveUpAfter].
  static Future<void> maybeSend() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kPending);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map;
      final kept = {for (final k in kinds) k: ((j['kept'] as Map?)?[k] as num?)?.toInt() ?? 0};
      final started = DateTime.tryParse('${j['startedAt']}') ?? DateTime.now();
      final waiting = await _waiting();
      final total = waiting.values.fold<int>(0, (a, b) => a + b);
      if (total > 0 && DateTime.now().difference(started) < giveUpAfter) return;
      final since = DateTime.tryParse(prefs.getString(WfServerSwitch.kSince) ?? '');
      final refused = refusedOf(await WfRefused.all(), since);
      await WfDeviceEvents.add(_event(data(kept: kept, waiting: waiting, refused: refused)));
      await prefs.remove(kPending);
    } catch (_) {}
  }
}
