// ═══════════════════════════════════════════════════════════════════════════
// wf_evidence.dart — v10.10 (audit week 2): trusted time for records made on the phone.
//
// Every break, visit, delivery, order, stock request, Timekeeper mark and Help Desk step carries
//   evidence: { bootId, elapsedMs, anchor?: { serverTime, elapsedMs } }
//   • elapsedMs = SystemClock.elapsedRealtime when the record was MADE (the user cannot change it);
//   • bootId    = which boot that counter belongs to (Settings.Global.BOOT_COUNT);
//   • anchor    = the server's clock (HTTP Date header) and the phone's elapsedMs at the last
//                 successful reply in the same boot.
// The server can rebuild the true time as anchor.serverTime + (elapsedMs − anchor.elapsedMs) and
// flag a phone clock that disagrees, also for records made offline. Fields the server does not use
// yet are ignored by it. Nothing here changes GPS points or the tracker.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WfEvidence {
  WfEvidence._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/auto_time_check');
  static const String kAnchor = 'wf_time_anchor';
  static DateTime? _lastAnchorAt;

  /// The phone's monotonic clock now: {bootId, elapsedMs}, or null where the native side is not
  /// reachable (a headless background engine, a test).
  static Future<Map<String, dynamic>?> _clock() async {
    try {
      final m = await _ch.invokeMapMethod<String, dynamic>('clockEvidence');
      if (m == null || m['elapsedMs'] == null || m['bootId'] == null) return null;
      return {'bootId': '${m['bootId']}', 'elapsedMs': (m['elapsedMs'] as num).toInt()};
    } catch (_) {
      return null;
    }
  }

  /// The evidence for a record made now (null = not available; the record goes without it).
  static Future<Map<String, dynamic>?> capture() async {
    final now = await _clock();
    if (now == null) return null;
    Map<String, dynamic>? anchor;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(kAnchor);
      if (raw != null) anchor = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
    return build(now, anchor);
  }

  /// Adds `evidence` to [body] unless it has one already (a re-send keeps the first one).
  static Future<Map<String, dynamic>> attach(Map<String, dynamic> body) async {
    if (body['evidence'] != null) return body;
    final e = await capture();
    return e == null ? body : {...body, 'evidence': e};
  }

  /// Pure: the evidence object. The anchor is used only when it belongs to the same boot and is
  /// not later than now.
  static Map<String, dynamic> build(Map<String, dynamic> now, Map<String, dynamic>? anchor) {
    final out = <String, dynamic>{'bootId': now['bootId'], 'elapsedMs': now['elapsedMs']};
    if (anchor != null &&
        anchor['bootId'] == now['bootId'] &&
        anchor['elapsedMs'] is num &&
        (anchor['elapsedMs'] as num) <= (now['elapsedMs'] as num) &&
        anchor['serverTime'] is String) {
      // §28: anchor.bootId lets the server see a reboot between anchor and record (no_anchor)
      out['anchor'] = {'serverTime': anchor['serverTime'], 'elapsedMs': (anchor['elapsedMs'] as num).toInt(), 'bootId': anchor['bootId']};
    }
    return out;
  }

  // ── Clock-in / clock-out (§28): captured when the row is saved, sent later as `timeEvidence` ──
  static const String kByRecord = 'wf_evidence_by_record';
  static const int _byRecordCap = 200;

  /// Keeps the evidence of a record made now under [key] (e.g. 'in|<attendance_in_id>').
  static Future<void> remember(String key) async {
    try {
      final e = await capture();
      if (e == null) return;
      final prefs = await SharedPreferences.getInstance();
      final m = _byRecord(prefs)..[key] = e;
      while (m.length > _byRecordCap) {
        m.remove(m.keys.first);
      }
      await prefs.setString(kByRecord, jsonEncode(m));
    } catch (_) {}
  }

  /// The evidence kept for [key]; for a record sent at once (none kept), a fresh capture.
  static Future<Map<String, dynamic>?> recall(String key, {required bool madeJustNow}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final e = _byRecord(prefs)[key];
      if (e is Map) return Map<String, dynamic>.from(e);
    } catch (_) {}
    return madeJustNow ? capture() : null;   // an old record without kept evidence goes without
  }

  /// The record reached the server: its kept evidence is no longer needed.
  static Future<void> forget(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final m = _byRecord(prefs);
      if (m.remove(key) != null) await prefs.setString(kByRecord, jsonEncode(m));
    } catch (_) {}
  }

  static Map<String, dynamic> _byRecord(SharedPreferences prefs) {
    try {
      return Map<String, dynamic>.from(jsonDecode(prefs.getString(kByRecord) ?? '{}') as Map);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Pure (§28): an event item with the trusted-time object moved from `data.evidence` to the item.
  static Map<String, dynamic> liftToItem(Map<String, dynamic> item) {
    final d = item['data'];
    if (d is! Map || d['evidence'] is! Map) return item;
    final data = Map<String, dynamic>.from(d)..remove('evidence');
    return {...item, 'data': data, 'evidence': d['evidence']};
  }

  /// A successful server reply: its Date header becomes the anchor (at most every 30 s).
  static Future<void> noteServerReply(String? dateHeader) async {
    if (dateHeader == null || dateHeader.isEmpty) return;
    final now = DateTime.now();
    if (_lastAnchorAt != null && now.difference(_lastAnchorAt!) < const Duration(seconds: 30)) return;
    final server = parseHttpDate(dateHeader);
    if (server == null) return;
    final clock = await _clock();
    if (clock == null) return;
    _lastAnchorAt = now;
    try {
      await (await SharedPreferences.getInstance()).setString(kAnchor, jsonEncode({
        'serverTime': server.toUtc().toIso8601String(),
        'elapsedMs': clock['elapsedMs'],
        'bootId': clock['bootId'],
      }));
    } catch (e) {
      debugPrint('⚠️ [Evidence] anchor not saved: $e');
    }
  }

  /// Pure: an HTTP Date header ("Thu, 09 Oct 2026 11:05:00 GMT") as UTC, or null.
  static DateTime? parseHttpDate(String v) {
    try {
      return HttpDate.parse(v).toUtc();
    } catch (_) {
      return null;
    }
  }
}
