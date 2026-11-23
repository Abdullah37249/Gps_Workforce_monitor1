// ═══════════════════════════════════════════════════════════════════════════
// wf_evidence.dart — v10.10 (audit week 2): trusted time for records made on the phone.
//
// Every break, visit, delivery, order, stock request, Timekeeper mark and Help Desk step carries
//   evidence: { bootId, elapsedMs, phoneTime, anchor?: { serverTime, elapsedMs, bootId } }
//   • elapsedMs = SystemClock.elapsedRealtime when the record was MADE (the user cannot change it);
//   • phoneTime = the phone's own clock (UTC ISO 8601, `Z`) read at the same moment as elapsedMs
//                 (§28.1) — the server compares it with the rebuilt true time;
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
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_info_service.dart';
import 'wf_fresh_fix.dart';
import 'wf_time_check.dart';

class WfEvidence {
  WfEvidence._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/auto_time_check');
  static const String kAnchor = 'wf_time_anchor';
  static DateTime? _lastAnchorAt;

  /// The phone's monotonic clock now: {bootId, elapsedMs, phoneTime}, or null where the native
  /// side is not reachable (a headless background engine, a test). phoneTime (§28.1) is the wall
  /// clock read on the same reply as elapsedMs (the channel call's return).
  /// Engine step 1: the same clock for a location point (db_helper.insertPoint).
  static Future<Map<String, dynamic>?> clockNow() => _clock();

  static Future<Map<String, dynamic>?> _clock() async {
    try {
      final m = await _ch.invokeMapMethod<String, dynamic>('clockEvidence');
      final wall = DateTime.now();
      if (m == null || m['elapsedMs'] == null || m['bootId'] == null) return null;
      return {'bootId': '${m['bootId']}', 'elapsedMs': (m['elapsedMs'] as num).toInt(), 'phoneTime': phoneTimeIso(wall)};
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
  /// Run 1 (Work-Force #10): a body with evidence also carries `recordedAt` — the server compares
  /// the two, and without recordedAt its verdict was "no_time" (stock receive, Help Desk ticket
  /// take / start / hold / resume / resolve …). A recordedAt the caller set is kept.
  static Future<Map<String, dynamic>> attach(Map<String, dynamic> body) async {
    if (body['evidence'] != null) return withRecordedAt(body, DateTime.now());
    final e = await capture();
    return e == null ? body : withRecordedAt({...body, 'evidence': e}, DateTime.now());
  }

  /// Pure: [body] with `recordedAt` (UTC ISO of [at]) unless it has one.
  static Map<String, dynamic> withRecordedAt(Map<String, dynamic> body, DateTime at) {
    final v = body['recordedAt'];
    if (v != null && '$v'.isNotEmpty) return body;
    return {...body, 'recordedAt': at.toUtc().toIso8601String()};
  }

  /// Pure: the phone clock as the evidence writes it — UTC ISO 8601 ending in `Z`.
  static String phoneTimeIso(DateTime t) => t.toUtc().toIso8601String();

  /// Pure: the evidence object. The anchor is used only when it belongs to the same boot and is
  /// not later than now. §28.1: every object carries `phoneTime` — the one read with elapsedMs
  /// ([now]'s), or [phoneNow] / the clock now when [now] has none.
  static Map<String, dynamic> build(Map<String, dynamic> now, Map<String, dynamic>? anchor, {DateTime? phoneNow}) {
    final pt = now['phoneTime'];
    final out = <String, dynamic>{
      'bootId': now['bootId'],
      'elapsedMs': now['elapsedMs'],
      'phoneTime': pt is String && pt.isNotEmpty ? pt : phoneTimeIso(phoneNow ?? DateTime.now()),
    };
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
      final c = await capture();
      if (c == null) return;
      final e = withTimeCheck(c, WfTimeCheck.evidenceFields(await WfTimeCheck.last(), DateTime.now()));
      final prefs = await SharedPreferences.getInstance();
      final m = _byRecord(prefs)..[key] = e;
      while (m.length > _byRecordCap) {
        m.remove(m.keys.first);
      }
      await prefs.setString(kByRecord, jsonEncode(m));
    } catch (_) {}
  }

  /// v10.12 (P1 time check): pure — the clock-in / clock-out timeEvidence with the last time
  /// check under `timeCheck` (fields from [WfTimeCheck.toWire]). timeEvidence is outside the
  /// signed canonical text ([punchFields] reads only bootId / elapsedMs from it), so the chain
  /// and the evidenceHash are unchanged.
  static Map<String, dynamic> withTimeCheck(Map<String, dynamic> evidence, Map<String, dynamic>? timeCheck) =>
      timeCheck == null ? evidence : {...evidence, 'timeCheck': timeCheck};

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
  /// Punch events (BREAK_START / BREAK_END, Work-Force #5) put it in `timeEvidence` instead:
  /// their `evidence` is the signed punch text (see [punch]).
  static Map<String, dynamic> liftToItem(Map<String, dynamic> item) {
    final d = item['data'];
    if (d is! Map || d['evidence'] is! Map) return item;
    final data = Map<String, dynamic>.from(d)..remove('evidence');
    final key = punchTypes.contains(item['type']) ? 'timeEvidence' : 'evidence';
    return {...item, 'data': data, key: d['evidence']};
  }

  // ── Signed punch record (Work-Force #5) ─────────────────────────────────────
  // Clock-in, clock-out, BREAK_START and BREAK_END send
  //   evidence     = the punch as canonical JSON text (keys sorted, no spaces), made from the
  //                  record's own fields: clientRef, at, lat, lng, accuracy, mock, deviceId,
  //                  bootId, elapsedMs (null where unknown);
  //   evidenceHash = SHA-256 of that text, lower-case hex;
  //   timeEvidence = the trusted-time object ({bootId, elapsedMs, phoneTime, anchor?}).
  // The server can rebuild the hash from the text and chain/compare punches. Everything comes
  // from what was saved with the record, so a re-send gives the same text and hash.

  /// Event types that are punches.
  static const Set<String> punchTypes = {'BREAK_START', 'BREAK_END'};

  /// Pure: canonical JSON — map keys sorted at every level, no whitespace; whole doubles keep
  /// one decimal (`31.0`) as Dart's jsonEncode writes them.
  static String canonicalJson(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => '$k').toList()..sort();
      return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(v[k])}').join(',')}}';
    }
    if (v is List) return '[${v.map(canonicalJson).join(',')}]';
    return jsonEncode(v);
  }

  /// Pure: SHA-256 of [text] (UTF-8), lower-case hex.
  static String sha256Hex(String text) => sha256.convert(utf8.encode(text)).toString();

  /// Pure: the punch fields in the fixed set (null where unknown).
  static Map<String, dynamic> punchFields({
    required String clientRef,
    required String atUtc,
    double? lat,
    double? lng,
    double? accuracy,
    bool? mock,
    String? deviceId,
    Map<String, dynamic>? timeEvidence,
  }) {
    final te = timeEvidence;
    return {
      'clientRef': clientRef,
      'at': atUtc,
      'lat': lat,
      'lng': lng,
      'accuracy': accuracy,
      'mock': mock,
      'deviceId': deviceId,
      'bootId': te == null ? null : (te['bootId'] == null ? null : '${te['bootId']}'),
      'elapsedMs': te == null ? null : (te['elapsedMs'] is num ? (te['elapsedMs'] as num).toInt() : null),
    };
  }

  /// Pure: {evidence: <canonical text>, evidenceHash: <sha-256 hex>} for [fields].
  static Map<String, String> signedText(Map<String, dynamic> fields) {
    final text = canonicalJson(fields);
    return {'evidence': text, 'evidenceHash': sha256Hex(text)};
  }

  static String? _deviceIdCache;

  /// The Android ID (null where it cannot be read, e.g. a headless engine or a test).
  static Future<String?> deviceId() async {
    if (_deviceIdCache != null) return _deviceIdCache;
    try {
      _deviceIdCache = await DeviceInfoService.androidId().timeout(const Duration(seconds: 3));
    } catch (_) {}
    return _deviceIdCache;
  }

  // ── Punch chain (MOBILE_API §7.7) ──────────────────────────────────────────
  // Each signed punch carries seq (+1 per punch on this install, never reset or reused),
  // prevHash (evidenceHash of the previous punch, "0"×64 for the first), serverOffsetMs and
  // lastSyncAt. A record gets its link ONCE (kept by clientRef), so a re-send sends the same text
  // and hash; the chain head moves only when a new record is linked.
  static const String kChain = 'wf_punch_chain';
  static const String zeroHash = '0000000000000000000000000000000000000000000000000000000000000000';
  static const int _chainKeep = 300;
  static Future<void> _chainLock = Future.value();

  /// Pure: the chain fields from the last anchor {serverTime, phoneTime} (null where unknown).
  static Map<String, dynamic> syncFields(Map<String, dynamic>? anchor) {
    final st = DateTime.tryParse('${anchor?['serverTime'] ?? ''}');
    final pt = DateTime.tryParse('${anchor?['phoneTime'] ?? ''}');
    return {
      'serverOffsetMs': (st != null && pt != null) ? pt.difference(st).inMilliseconds : null,
      'lastSyncAt': st?.toUtc().toIso8601String(),
    };
  }

  /// Pure: links [fields] into [chain] for [clientRef] → (signed, newChain). An already linked
  /// record keeps its link (same text, same hash).
  static (Map<String, String>, Map<String, dynamic>) link(
      Map<String, dynamic> chain, String clientRef, Map<String, dynamic> fields, Map<String, dynamic> sync) {
    final byRef = Map<String, dynamic>.from((chain['byRef'] as Map?) ?? const {});
    final kept = byRef[clientRef];
    // the same record sent again (same fields) keeps its link; the same clientRef with other
    // fields is a new attempt and takes the next seq (Work-Force: a reused seq with another text
    // is seq_reused → CHAIN_BROKEN)
    final fieldsHash = sha256Hex(canonicalJson(fields));
    if (kept is Map && kept['_f'] == fieldsHash) {
      final link = Map<String, dynamic>.from(kept)..remove('_f');
      return (signedText({...fields, ...link}), chain);
    }
    final seq = ((chain['next'] as num?) ?? 1).toInt();
    final linkFields = <String, dynamic>{
      'seq': seq,
      'prevHash': (chain['lastHash'] as String?) ?? zeroHash,
      ...sync,
    };
    final signed = signedText({...fields, ...linkFields});
    byRef.remove(clientRef);   // re-inserted last (newest)
    byRef[clientRef] = {...linkFields, '_f': fieldsHash};
    while (byRef.length > _chainKeep) {
      byRef.remove(byRef.keys.first);
    }
    return (signed, {'next': seq + 1, 'lastHash': signed['evidenceHash'], 'byRef': byRef});
  }

  /// The signed punch for a record: {evidence, evidenceHash}, linked into this install's chain.
  static Future<Map<String, String>> punch({
    required String clientRef,
    required String atUtc,
    double? lat,
    double? lng,
    double? accuracy,
    bool? mock,
    Map<String, dynamic>? timeEvidence,
  }) async {
    final fields = punchFields(
      clientRef: clientRef, atUtc: atUtc, lat: lat, lng: lng, accuracy: accuracy, mock: mock,
      deviceId: await deviceId(), timeEvidence: timeEvidence,
    );
    final done = Completer<Map<String, String>>();
    _chainLock = _chainLock.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        Map<String, dynamic> chain;
        try { chain = Map<String, dynamic>.from(jsonDecode(prefs.getString(kChain) ?? '{}') as Map); } catch (_) { chain = {}; }
        Map<String, dynamic>? anchor;
        try { anchor = Map<String, dynamic>.from(jsonDecode(prefs.getString(kAnchor) ?? '') as Map); } catch (_) {}
        final (signed, next) = link(chain, clientRef, fields, syncFields(anchor));
        if (!identical(next, chain)) await prefs.setString(kChain, jsonEncode(next));
        done.complete(signed);
      } catch (e) {
        done.complete(signedText(fields));
      }
    });
    return done.future;
  }

  // ── The fix of a clock-in / clock-out (Work-Force #6) ───────────────────────
  // An offline clock-in reached the server without accuracyM: when it was sent later the phone's
  // last fix was another place / time, so its accuracy could not be used. The accuracy and mock
  // flag of the fix the record was made with are now kept with it (like the trusted time).
  static const String kFixByRecord = 'wf_fix_by_record';

  /// Keeps {accuracy, mock} for [key] when the phone's last fix is the record's own place
  /// (≤ 150 m from [lat]/[lng], ≤ 10 min old). [last] = {lat, lng, accuracy, mock, at}.
  static Future<void> rememberFix(String key, double? lat, double? lng, Map<String, dynamic>? last) async {
    try {
      final f = fixFor(lat, lng, last, DateTime.now());
      if (f == null) return;
      final prefs = await SharedPreferences.getInstance();
      Map<String, dynamic> m;
      try { m = Map<String, dynamic>.from(jsonDecode(prefs.getString(kFixByRecord) ?? '{}') as Map); } catch (_) { m = {}; }
      m[key] = f;
      while (m.length > _byRecordCap) {
        m.remove(m.keys.first);
      }
      await prefs.setString(kFixByRecord, jsonEncode(m));
    } catch (_) {}
  }

  // Work-Force Dev (30 Oct, location.ageS): how old the punch's own fix was when it was saved —
  // a clock-out may use the clock-in check's fix up to 5 min old (21 Oct); the server shows it
  static const String kFixAgeByRecord = 'wf_fix_age_by_record';

  /// Pure: seconds from the fix's own time to [now] when [fix] is the record's position (≤ 2 m),
  /// else null.
  static int? fixAgeFor(double lat, double lng, ({double lat, double lng, DateTime at})? fix, DateTime now) {
    if (fix == null || _metres(lat, lng, fix.lat, fix.lng) > 2) return null;
    final s = now.difference(fix.at).inSeconds;
    return s < 0 ? 0 : s;
  }

  static Future<int?> recallFixAge(String key) async {
    try {
      final m = jsonDecode((await SharedPreferences.getInstance()).getString(kFixAgeByRecord) ?? '{}');
      final v = m is Map ? m[key] : null;
      return v is num ? v.toInt() : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _rememberFixAge(String key, double lat, double lng) async {
    final f = WfFreshFix.checkFix();
    await _keepFixAge(key, fixAgeFor(lat, lng, f == null ? null : (lat: f.latitude, lng: f.longitude, at: f.timestamp), DateTime.now()));
  }

  static Future<void> _keepFixAge(String key, int? age) async {
    try {
      if (age == null) return;
      final prefs = await SharedPreferences.getInstance();
      Map<String, dynamic> m;
      try { m = Map<String, dynamic>.from(jsonDecode(prefs.getString(kFixAgeByRecord) ?? '{}') as Map); } catch (_) { m = {}; }
      m[key] = age;
      while (m.length > _byRecordCap) {
        m.remove(m.keys.first);
      }
      await prefs.setString(kFixAgeByRecord, jsonEncode(m));
    } catch (_) {}
  }

  /// [rememberFix] with the phone's last known fix (the clock-in / clock-out screen has just
  /// taken one). Never waits more than 2 s; nothing is kept when there is none.
  static Future<void> rememberFixNow(String key, dynamic lat, dynamic lng) async {
    try {
      final la = lat is num ? lat.toDouble() : double.tryParse('${lat ?? ''}');
      final ln = lng is num ? lng.toDouble() : double.tryParse('${lng ?? ''}');
      if (la == null || ln == null) return;
      await _rememberFixAge(key, la, ln);
      // E2E 21 Nov (TECNO, offline clock-in refused WEAK_GPS): the record carried ±222 m — the
      // phone's last-known (network) position — although the device check had judged ±14 m. The
      // fix the check took is the record's own when it is the same place (≤ 2 m): keep that one.
      final c = WfFreshFix.checkFix();
      if (c != null && fixAgeFor(la, ln, (lat: c.latitude, lng: c.longitude, at: c.timestamp), DateTime.now()) != null) {
        await rememberFix(key, la, ln,
            {'lat': c.latitude, 'lng': c.longitude, 'accuracy': c.accuracy, 'mock': c.isMocked, 'at': c.timestamp});
        return;
      }
      final p = await Geolocator.getLastKnownPosition().timeout(const Duration(seconds: 2));
      if (p == null) return;
      // Build 97 (23 Nov phone test, offline clock-in #13): the record's own fix (taken at the punch,
      // not the device check's) kept its accuracy but no age — the server stored location_age_s
      // NULL. Its age is kept too when it is the record's position (≤ 2 m).
      await _keepFixAge(key, fixAgeFor(la, ln, (lat: p.latitude, lng: p.longitude, at: p.timestamp), DateTime.now()));
      await rememberFix(key, la, ln,
          {'lat': p.latitude, 'lng': p.longitude, 'accuracy': p.accuracy, 'mock': p.isMocked, 'at': p.timestamp});
    } catch (_) {}
  }

  /// Pure: {accuracy, mock} of [last] when it is the record's own fix, else null.
  static Map<String, dynamic>? fixFor(double? lat, double? lng, Map<String, dynamic>? last, DateTime now) {
    if (last == null || lat == null || lng == null) return null;
    final acc = last['accuracy'], la = last['lat'], ln = last['lng'];
    if (acc is! num || acc <= 0 || la is! num || ln is! num) return null;
    final at = last['at'] is DateTime ? last['at'] as DateTime : DateTime.tryParse('${last['at']}');
    if (at == null || now.difference(at).inMinutes.abs() > 10) return null;
    if (_metres(lat, lng, la.toDouble(), ln.toDouble()) > 150) return null;
    return {'accuracy': acc.toDouble(), 'mock': last['mock'] == true};
  }

  /// The kept {accuracy, mock} for [key], or null.
  static Future<Map<String, dynamic>?> recallFix(String key) async {
    try {
      final m = jsonDecode((await SharedPreferences.getInstance()).getString(kFixByRecord) ?? '{}');
      final f = m is Map ? m[key] : null;
      return f is Map ? Map<String, dynamic>.from(f) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> forgetFix(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final m = Map<String, dynamic>.from(jsonDecode(prefs.getString(kFixByRecord) ?? '{}') as Map);
      if (m.remove(key) != null) await prefs.setString(kFixByRecord, jsonEncode(m));
    } catch (_) {}
  }

  /// Distance in metres (haversine; enough for a 150 m check).
  static double _metres(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.sin(dLng / 2) * math.sin(dLng / 2);
    return 2 * r * math.asin(math.sqrt(a));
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
        'phoneTime': now.toUtc().toIso8601String(),   // §7.7 serverOffsetMs = phone − server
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
