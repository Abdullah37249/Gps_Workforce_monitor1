// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P1 send): sends the reliability events kept on the phone to POST /events —
// NET_STATE (WfNetMonitor), STORAGE_LOW (WfStorageGuard), AUTO_TIME_OFF / CLOCK_MISMATCH
// (WfTimeCheck) — only while WfPolicy.reliabilityV1 is on (off by default; off = nothing sent).
//
// • Each kept envelope's local clientRef is the /events seed, so a re-send after a lost answer
//   is the same event on the server (WfApi.ref, the existing outbox semantics).
// • A 2xx removes the sent items; a "later" answer (WfApi.isHold) or no internet keeps them;
//   a refusal for good is listed in WfRefused and the items are removed (as the native queue).
// • The wire shape of each event is made by its own mapping function (netStateEnvelope,
//   storageLowEnvelope, WfTimeCheck.event); [eventFromEnvelope] only hands it to sendEvents.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_queue_lock.dart';
import 'wf_api.dart';
import 'wf_auth.dart';
import 'wf_consent.dart';
import 'wf_device_events.dart';
import 'wf_health.dart';
import 'wf_net_monitor.dart';
import 'wf_policy.dart';
import 'wf_refused.dart';
import 'wf_time_check.dart';

/// One kept queue: how to read it and how to remove sent items (by local clientRef).
class _Queue {
  final String name;
  final List<Map<String, dynamic>> Function(SharedPreferences) read;
  final Future<void> Function(SharedPreferences, Set<String>) remove;
  const _Queue(this.name, this.read, this.remove);
}

List<Map<String, dynamic>> _decodeAll(Iterable<dynamic> raw) {
  final out = <Map<String, dynamic>>[];
  for (final x in raw) {
    try {
      final m = x is String ? jsonDecode(x) : x;
      if (m is Map) out.add(Map<String, dynamic>.from(m));
    } catch (_) {}
  }
  return out;
}

String _refOf(dynamic e) {
  if (e is Map) return '${e['clientRef'] ?? ''}';
  try {
    return '${(jsonDecode('$e') as Map)['clientRef'] ?? ''}';
  } catch (_) {
    return '';
  }
}

/// Pure: a kept envelope → a [WfApi.sendEvents] item. `at` / `data` (or the older aliases
/// `startedAt` / `observed`); every other envelope field rides along unchanged.
Map<String, dynamic> eventFromEnvelope(Map<String, dynamic> env) {
  final atRaw = env['at'] ?? env['startedAt'];
  final data = env['data'] ?? env['observed'];
  final rest = Map<String, dynamic>.of(env)
    ..removeWhere((k, _) => const {'clientRef', 'type', 'at', 'startedAt', 'data', 'observed'}.contains(k))
    ..removeWhere((_, v) => v == null);
  return {
    'type': env['type'],
    'at': DateTime.tryParse('${atRaw ?? ''}') ?? DateTime.now(),
    'seed': env['clientRef'],
    'data': data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    'envelope': rest,
  };
}

/// Pure (21 Oct): a refused batch split by the positions a 400 named — null when the answer
/// names none (or only bad / out-of-range ones), so the whole batch is refused as before.
({List<Map<String, dynamic>> good, List<Map<String, dynamic>> bad})? splitRefused(
    List<Map<String, dynamic>> batch, Set<int> badIndexes) {
  final known = badIndexes.where((i) => i >= 0 && i < batch.length).toSet();
  if (known.isEmpty || known.length != badIndexes.length || known.length == batch.length) return null;
  return (
    good: [for (var i = 0; i < batch.length; i++) if (!known.contains(i)) batch[i]],
    bad: [for (final i in known) batch[i]],
  );
}

class WfReliability {
  WfReliability._();

  static bool _busy = false;

  static final List<_Queue> _queues = [
    _Queue('NET_STATE', (p) => _decodeAll(p.getStringList(WfNetMonitor.kQueue) ?? const []), (p, refs) async {
      await WfQueueLock.edit(WfNetMonitor.kQueue, (l) => l.where((e) => !refs.contains(_refOf(e))).toList());
    }),
    _Queue('STORAGE_LOW', (p) => _decodeAll(p.getStringList(WfStorageGuard.kQueue) ?? const []), (p, refs) async {
      await WfQueueLock.edit(WfStorageGuard.kQueue, (l) => l.where((e) => !refs.contains(_refOf(e))).toList());
    }),
    // v10.12 (P1 device events): WIFI_TURNED_OFF, GPS_GAP, APP_KILLED … (wf_device_events.dart)
    _Queue('device', (p) => _decodeAll(p.getStringList(WfDeviceEvents.kQueue) ?? const []), (p, refs) async {
      await WfQueueLock.edit(WfDeviceEvents.kQueue, (l) => l.where((e) => !refs.contains(_refOf(e))).toList());
    }),
    _Queue('time check', (p) {
      try {
        return _decodeAll(jsonDecode(p.getString(WfTimeCheck.kEvents) ?? '[]') as List);
      } catch (_) {
        return const [];
      }
    }, (p, refs) async {
      List<dynamic> l;
      try { l = jsonDecode(p.getString(WfTimeCheck.kEvents) ?? '[]') as List; } catch (_) { l = []; }
      await p.setString(WfTimeCheck.kEvents, jsonEncode(l.where((e) => !refs.contains(_refOf(e))).toList()));
    }),
  ];

  /// Sends every kept reliability event (nothing while the switch is off or signed out).
  static Future<void> drain() async {
    if (!WfPolicy.reliabilityV1 || _busy) return;
    _busy = true;
    try {
      if (await WfAuth.token() == null) return;
      await WfDeviceEvents.collect();   // v10.12 (P1 device events): native facts → events
      final prefs = await SharedPreferences.getInstance();
      for (final q in _queues) {
        if (!await _drainOne(prefs, q)) break;
      }
    } catch (e) {
      debugPrint('⚠️ [Reliability] $e');
    } finally {
      _busy = false;
    }
  }

  /// false = stop (no internet / server busy): everything left is kept.
  static Future<bool> _drainOne(SharedPreferences prefs, _Queue q) async {
    var items = q.read(prefs).where((e) => _refOf(e).isNotEmpty).toList();
    if (items.isEmpty) return true;
    // nothing made while consent was outstanding is ever sent (as the native queue)
    final ws = WfConsent.windows(prefs);
    if (ws.isNotEmpty) {
      final drop = items.where((e) {
        final at = DateTime.tryParse('${e['at'] ?? e['startedAt'] ?? ''}');
        return at != null && WfConsent.inWindows(at, ws);
      }).map(_refOf).toSet();
      if (drop.isNotEmpty) {
        await q.remove(prefs, drop);
        items = items.where((e) => !drop.contains(_refOf(e))).toList();
      }
    }
    try {
      for (var batch in WfApi.splitBySize(items)) {
        // 21 Oct: one bad event refused the whole batch (400) and every event in it was lost.
        // A 400 naming batch positions (fields[].path) removes just those and sends the rest once
        // more; clientRefs are stable, so nothing is doubled.
        for (var round = 0;; round++) {
          final refs = batch.map(_refOf).toSet();
          final r = await WfApi.sendEvents(batch.map(eventFromEnvelope).toList());
          if (r.statusCode >= 200 && r.statusCode < 300) {
            await q.remove(prefs, refs);
            break;
          }
          if (WfApi.isHold(r.statusCode, WfApi.codeOf(r.body))) return false;
          final bad = WfApi.badEventPaths(r.body);
          if (bad.paths.isNotEmpty) debugPrint('⚠️ [Reliability] ${q.name} ${r.statusCode}: ${bad.paths.join(', ')}');
          final split = r.statusCode == 400 && round == 0 ? splitRefused(batch, bad.indexes) : null;
          final refused = split?.bad ?? batch;
          await WfRefused.add(stream: 'Phone status', what: '${refused.length} ${q.name} event(s)',
              status: r.statusCode, code: WfApi.codeOf(r.body),
              message: [WfApi.messageOf(r.body), if (bad.paths.isNotEmpty) 'fields: ${bad.paths.join(', ')}']
                  .where((x) => x.isNotEmpty).join(' — '));
          await q.remove(prefs, refused.map(_refOf).toSet());
          if (split == null) break;
          batch = split.good;
        }
      }
      return true;
    } on SocketException {
      return false;
    } catch (e) {
      debugPrint('⚠️ [Reliability] ${q.name}: $e');
      return false;
    }
  }
}
