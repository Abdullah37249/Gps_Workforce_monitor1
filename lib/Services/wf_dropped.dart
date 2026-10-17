// ═════════════════════════════════════════════════════════════════════════════
// wf_dropped.dart — Phase 1 (17 Oct audit E6): no silent drops.
//
// Every phone queue has a size limit; when one is full its OLDEST entries go. That used to happen
// without a trace (fraud, time-change and crash evidence lost). Now each drop is counted per
// queue here, and the next heartbeat sends one EVENTS_DROPPED event {counts: {queue: n}} — the
// company sees that records were lost and how many. Counts are kept until that event is sent.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

class WfDropped {
  WfDropped._();

  static const String kCounts = 'wf_dropped_counts';
  static bool _reporting = false;

  /// Pure: how many entries a queue of [length] loses to its [cap].
  static int over(int length, int cap) => length > cap ? length - cap : 0;

  /// Pure: [counts] with [n] more for [queue].
  static Map<String, int> add(Map<String, int> counts, String queue, int n) =>
      n <= 0 ? counts : {...counts, queue: (counts[queue] ?? 0) + n};

  static Map<String, int> _read(SharedPreferences p) {
    try {
      return Map<String, int>.from((jsonDecode(p.getString(kCounts) ?? '{}') as Map).map((k, v) => MapEntry('$k', (v as num).toInt())));
    } catch (_) {
      return {};
    }
  }

  /// [n] entries of [queue] were dropped (the queue was full).
  static Future<void> note(String queue, int n) async {
    if (n <= 0) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(kCounts, jsonEncode(add(_read(p), queue, n)));
    } catch (_) {}
  }

  /// Sends the counts as one EVENTS_DROPPED event; they are cleared only after a 2xx.
  static Future<void> report() async {
    if (_reporting) return;
    _reporting = true;
    try {
      final p = await SharedPreferences.getInstance();
      final c = _read(p);
      if (c.isEmpty) return;
      final total = c.values.fold<int>(0, (a, b) => a + b);
      final now = DateTime.now();
      final r = await WfApi.sendEvents([{
        'type': 'EVENTS_DROPPED', 'at': now, 'seed': 'dropped|${now.millisecondsSinceEpoch}',
        'data': {'counts': c, 'total': total, 'summary': '$total phone record${total == 1 ? '' : 's'} dropped: a queue on the phone was full'},
      }]);
      if (r.statusCode >= 200 && r.statusCode < 300) {
        // only what was reported is removed (a drop counted meanwhile stays)
        final now2 = _read(p);
        final left = <String, int>{for (final e in now2.entries) if (e.value - (c[e.key] ?? 0) > 0) e.key: e.value - (c[e.key] ?? 0)};
        left.isEmpty ? await p.remove(kCounts) : await p.setString(kCounts, jsonEncode(left));
      }
    } catch (_) {
    } finally {
      _reporting = false;
    }
  }
}
