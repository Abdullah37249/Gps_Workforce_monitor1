// ═════════════════════════════════════════════════════════════════════════════
// WfSync — honest sync (MOBILE_API §30, owner 2026-10-16: "sync status must be honest")
//
// • Receipts (§30.1): a record leaves the queue only on a `stored` / `duplicate` receipt; a
//   `refused` one goes to the "Not accepted" list (WfRefused); no receipt = keep and send again.
// • Heartbeat (§30.2): the reply's `sync` object is kept here; refused clock records the employee
//   has seen are sent back in `refusedAck`.
// • The eight states (§30.3): one at a time, first match wins. "synced" and "Last full sync" come
//   from the server only — never from the phone's own guess.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The outcome of a /locations reply for the rows that were sent.
class PointsReceipt {
  final List<Map<String, dynamic>> done;                              // stored / duplicate → delete
  final List<({Map<String, dynamic> row, String code})> refused;      // → "Not accepted"
  final List<Map<String, dynamic>> keep;                              // not in the receipt → send again
  const PointsReceipt(this.done, this.refused, this.keep);
}

class SyncView {
  final String state;   // §30.3 key
  final String text;    // the employee's line
  const SyncView(this.state, this.text);
  @override
  String toString() => '$state: $text';
}

class WfSync {
  WfSync._();

  static const String kServer = 'wf_sync_server';        // the last heartbeat `sync` object
  static const String kAck = 'wf_sync_refused_ack';      // clientRefs the employee has seen
  static const String kPhone = 'wf_sync_phone_state';    // signed_out_elsewhere | update_required | ''

  /// Changes whenever the server's sync object or the phone's state changes (home listens).
  static final ValueNotifier<int> changed = ValueNotifier(0);

  // ── §30.1 receipts ─────────────────────────────────────────────────────────

  /// Pure: the status in a clock-in / clock-out reply ('' = no receipt, an older server).
  static ({String status, String code}) clockReceipt(String body) {
    try {
      final j = jsonDecode(body);
      final r = j is Map ? j['receipt'] : null;
      if (r is Map) return (status: '${r['status'] ?? ''}', code: '${r['code'] ?? ''}');
    } catch (_) {}
    return (status: '', code: '');
  }

  /// Pure: splits the sent [rows] (each with `seq`) by the /locations receipt in [body]. Without a
  /// receipt (an older server) a 200 means everything was taken.
  static PointsReceipt pointsReceipt(List<Map<String, dynamic>> rows, String body) {
    Map? r;
    try {
      final j = jsonDecode(body);
      if (j is Map && j['receipt'] is Map) r = j['receipt'] as Map;
    } catch (_) {}
    if (r == null) return PointsReceipt(rows, const [], const []);
    bool inRanges(Object? list, int seq) {
      if (list is! List) return false;
      for (final p in list) {
        if (p is List && p.length >= 2 && p[0] is num && p[1] is num && seq >= (p[0] as num) && seq <= (p[1] as num)) {
          return true;
        }
      }
      return false;
    }
    final refusedCodes = <int, String>{};
    for (final x in (r['refused'] as List? ?? const [])) {
      if (x is Map && x['seq'] is num) refusedCodes[(x['seq'] as num).toInt()] = '${x['code'] ?? ''}';
    }
    final done = <Map<String, dynamic>>[], keep = <Map<String, dynamic>>[];
    final refused = <({Map<String, dynamic> row, String code})>[];
    for (final row in rows) {
      final seq = (row['seq'] as num?)?.toInt();
      if (seq == null) { keep.add(row); continue; }
      if (inRanges(r['stored'], seq) || inRanges(r['duplicate'], seq)) {
        done.add(row);
      } else if (refusedCodes.containsKey(seq)) {
        refused.add((row: row, code: refusedCodes[seq]!));
      } else {
        keep.add(row);
      }
    }
    return PointsReceipt(done, refused, keep);
  }

  /// Pure: the status of one /events result item ('' = none sent: an older server).
  static String eventStatus(Object? item) => item is Map ? '${item['status'] ?? ''}' : '';

  // ── §30.2 heartbeat ────────────────────────────────────────────────────────

  /// §30.2 pending keys from the phone's own counts.
  static Map<String, int> pendingBody(Map<String, int> c) => {
        'attendance': c['attendance'] ?? 0,
        'events': c['events'] ?? 0,
        'points': c['points'] ?? 0,
        'files': c['files'] ?? 0,
        'requests': c['other'] ?? c['requests'] ?? 0,
      };

  static Future<void> noteServer(Object? sync) async {
    if (sync is! Map) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kServer, jsonEncode(sync));
      // a ref the server no longer lists was taken off its list: forget the ack
      final listed = {for (final x in (sync['refused'] as List? ?? const [])) if (x is Map) '${x['clientRef']}'};
      final ack = prefs.getStringList(kAck) ?? const <String>[];
      final keep = ack.where(listed.contains).toList();
      if (keep.length != ack.length) await prefs.setStringList(kAck, keep);
    } catch (_) {}
    changed.value++;
  }

  static Future<Map<String, dynamic>?> server() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(kServer);
      return s == null ? null : Map<String, dynamic>.from(jsonDecode(s) as Map);
    } catch (_) {
      return null;
    }
  }

  /// Refused clock records from the server the employee has not seen yet.
  static Future<List<Map<String, dynamic>>> unseenRefused() async {
    final s = await server();
    final prefs = await SharedPreferences.getInstance();
    final ack = (prefs.getStringList(kAck) ?? const <String>[]).toSet();
    return [
      for (final x in (s?['refused'] as List? ?? const []))
        if (x is Map && !ack.contains('${x['clientRef']}')) Map<String, dynamic>.from(x)
    ];
  }

  /// The employee saw these: sent in `refusedAck` on the next heartbeats.
  static Future<void> acknowledge(Iterable<String> refs) async {
    final prefs = await SharedPreferences.getInstance();
    final l = {...prefs.getStringList(kAck) ?? const <String>[], ...refs}.toList();
    await prefs.setStringList(kAck, l.length > 200 ? l.sublist(l.length - 200) : l);
    changed.value++;
  }

  static Future<List<String>> refusedAck() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(kAck) ?? const <String>[];
  }

  /// The phone-side states: 'signed_out_elsewhere' (401 SIGNED_IN_ELSEWHERE / DEVICE_REVOKED),
  /// 'update_required' (426); '' clears.
  static Future<void> notePhone(String state) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if ((prefs.getString(kPhone) ?? '') == state) return;
      await prefs.setString(kPhone, state);
    } catch (_) {}
    changed.value++;
  }

  // ── §30.3 the eight states ─────────────────────────────────────────────────

  /// Pure. [phone] = notePhone state; [setupFailed] = text of the first failed /setup check (null =
  /// ready or unknown); [online] = the phone has a connection and its last request went through;
  /// [pending] = records waiting on the phone; [server] = the heartbeat `sync` object.
  static SyncView decide({
    required String phone,
    required String? setupFailed,
    required bool online,
    required int pending,
    required Map<String, dynamic>? server,
    int unseenRefused = 0,
  }) {
    final last = DateTime.tryParse('${server?['lastFullSyncAt'] ?? ''}')?.toLocal();
    final lastText = last == null ? '' : ' · last full sync ${_hm(last)}';
    final state = '${server?['state'] ?? 'unknown'}';
    if (phone == 'signed_out_elsewhere') {
      return const SyncView('signed_out_elsewhere', 'Signed in on another phone — your unsent records are kept and sent');
    }
    if (phone == 'update_required') {
      return const SyncView('update_required', 'Update the app — your records are kept and sent');
    }
    if (setupFailed != null || state == 'setup_incomplete') {
      return SyncView('setup_incomplete', 'Finish set-up: ${setupFailed ?? 'open the set-up screen'}');
    }
    if (!online) {
      return SyncView('waiting_network', 'Offline — $pending ${_records(pending)} waiting$lastText');
    }
    if (state == 'rules_outdated' || server?['configCurrent'] == false) {
      return const SyncView('rules_outdated', 'Updating company rules…');
    }
    final serverPending = (server?['pending'] as num?)?.toInt() ?? 0;
    final n = pending > 0 ? pending : serverPending;
    // the server still has the count from the last check-in, but this phone sent it since: say so,
    // without calling it "synced" before the server confirms at the next check-in
    if (pending == 0 && state == 'sending') {
      return SyncView('sending', 'Nothing waiting on this phone$lastText');
    }
    if (pending > 0 || state == 'sending') {
      return SyncView('sending', 'Sending $n ${_records(n)}…');
    }
    if (state == 'refused_items' || unseenRefused > 0) {
      final r = unseenRefused > 0 ? unseenRefused : ((server?['refused'] as List?)?.length ?? 0);
      return SyncView('refused_items', '$r ${_records(r)} not accepted — tap to see why');
    }
    if (state == 'synced') {
      return SyncView('synced', 'All sent${last == null ? '' : ' · ${_hm(last)}'}');
    }
    // the server has not confirmed anything yet: never "synced" from the phone's own guess
    return SyncView('unknown', 'Checking with the server…$lastText');
  }

  static String _records(int n) => n == 1 ? 'record' : 'records';
  static String _hm(DateTime d) => AppDateFmt.time(d);
}
