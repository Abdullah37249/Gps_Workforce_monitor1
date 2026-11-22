// ═════════════════════════════════════════════════════════════════════════════
// WfFieldOps — Field Operations on our server (v10.0, D-98, MOBILE_API.md §20)
//
//   • home()              GET  /field-ops/home       today's counts, rules, company lists
//   • shops(…)            GET  /field-ops/shops      nearest first, with distance / allowed
//   • shop(id)            GET  /field-ops/shops/:id  details + my visits there
//   • duplicates(…)       POST /field-ops/shops/duplicates
//   • createShop(…)       POST /field-ops/shops      (photos first: POST /files shop_photo / owner_photo)
//   • myShops()           GET  /field-ops/my-shops
//   • fixLocation(…)      POST /field-ops/shops/:id/location
//   • logVisit(…)         POST /field-ops/visits     (photos first: POST /files field_visit_photo)
//   • visits(from, to)    GET  /field-ops/visits
//   • summary(from, to)   GET  /field-ops/summary
//   • plan(date)          GET  /field-ops/plan       today's beat plan in route order (v10.1, D-99)
//
// Offline queue: a shop, a visit or a location fix made without internet is kept on the
// phone (<documents>/field_ops_queue/, one JSON file per request + its camera photos) and
// sent later in the order it was made — photos first, then the request with the file ids.
// The same clientRef is used for every try, so a re-send never makes a second record.
// Queued visits are sent with offline: true (the server never refuses them, it flags them).
// Sent by the heartbeat (every minute while the app runs), when the hub opens and after
// every new item. v10.1 (D-94): at a sign-out whatever is still queued is captured into the
// encrypted send-only store (WfOutbox) like attendance — photos as /files, then the request
// with `at` = when it was made on the phone — and sent by the background sender; then the
// queue folder is deleted by the wipe.
// v10.8 (D-104): the same queue also carries CRM records made offline (leads, contacts, logged
// activities, visit check-in / check-out with camera photos) through [submitQueued]; a check-out
// of a visit checked in offline names the check-in by its clientRef (`{ref:<clientRef>}` in the
// path) and waits until the check-in has been sent and its id is known. At a sign-out CRM items are
// captured into the send-only store like Field Operations (§19.8; the sender resolves {ref:…});
// 409 AFTER_SIGN_OUT (made after the sign-out / no recordedAt) = refused and dropped.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'wf_usage.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_evidence.dart';
import 'wf_fo_stock.dart';
import 'wf_refused.dart';
import 'wf_vault.dart';
import 'wf_identity.dart';
import 'wf_outbox.dart';
import 'wf_errors.dart';

/// A camera photo waiting to be uploaded (kind: shop_photo | owner_photo | field_visit_photo).
class FoPhoto {
  final Uint8List bytes;
  final DateTime at;
  final double? lat, lng;
  const FoPhoto(this.bytes, this.at, {this.lat, this.lng});
}

/// What happened to a request: sent now (server answer) or kept on the phone.
class FoResult {
  final Map<String, dynamic>? answer;
  final bool queued;
  const FoResult.sent(this.answer) : queued = false;
  const FoResult.queued() : answer = null, queued = true;
}

class WfFieldOps {
  WfFieldOps._();

  /// Items waiting on this phone (hub badge; refreshed after every change).
  static final ValueNotifier<int> queued = ValueNotifier<int>(0);
  /// Items the server refused for good while sending later (message shown on the hub once).
  static const String _kRefused = 'wf_fo_refused';

  static String day(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  static Map<String, dynamic> _json(http.Response r) => decode(r);

  /// A server answer as JSON, or a [WfApiError] with the server's message (v10.8: also CRM, [module] names the module on 403).
  static Map<String, dynamic> decode(http.Response r, {String module = 'Field Operations'}) {
    dynamic j;
    try {
      j = r.body.isEmpty ? {} : jsonDecode(r.body);
    } catch (_) {
      j = {};
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{'items': j};
    }
    final code = j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}';
    var msg = j is Map && j['message'] != null ? j['message'].toString() : '';
    if (j is Map && j['message'] is List) msg = (j['message'] as List).join('\n');
    if (msg.isEmpty) {
      msg = switch (r.statusCode) {
        401 => 'Please sign in again.',
        403 => '$module is not enabled for your company.',
        404 => 'Not found.',
        423 => 'Your company account is on hold. Please contact your HR.',
        _ => 'Something went wrong (${r.statusCode}). Please try again.',
      };
    }
    // v10.4: 400 VALIDATION_FAILED names the field (fields[0].path) — shown under that field
    String? field;
    try { field = j is Map && j['fields'] is List && (j['fields'] as List).isNotEmpty ? '${((j['fields'] as List).first as Map)['path']}' : null; } catch (_) {}
    // owner (19 Oct, errors): a server reply — shown only through WfErrors' allow-list.
    throw WfApiError(r.statusCode, code, msg, field: field, data: j is Map ? Map<String, dynamic>.from(j) : null, fromServer: true, referenceId: WfErrors.referenceIn(j));
  }

  static List<Map<String, dynamic>> _list(http.Response r) {
    final j = _json(r);
    final items = j['items'];
    return items is List ? [for (final e in items) Map<String, dynamic>.from(e as Map)] : const [];
  }

  static String _q(Map<String, String?> q) {
    final parts = q.entries.where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}').toList();
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  // ── reads ────────────────────────────────────────────────────────────────

  /// {today, counts{visits_today, shops_today, flagged_today, my_pending, added_today},
  ///  rules{minPhotos, maxPhotos, toleranceM, outsideAction, shopPhotoRequired, approvalMode, cameraOnly},
  ///  lists{types, cities, areas, purposes}} — cached for offline use of the forms.
  /// Pure (audit 16 Oct): a failure that means "no network" — the saved copy is used for it.
  static bool isOffline(Object e) => e is SocketException || e is TimeoutException || e is http.ClientException;

  /// Pure (audit 16 Oct): queued records sent later are marked offline (fleet records too —
  /// one queued after a timeout was sent as live before).
  static bool sendsAsOffline(String kind) =>
      kind == 'visit' || kind == 'crm_visit' || kind == 'fo_order' || kind.startsWith('fleet_');

  static Future<Map<String, dynamic>> home() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('/field-ops/home'));
      // 26 Oct (stale-data audit): WfApi.get's kept copy (offline / 5xx) is shown as offline, and
      // neither saved as new nor allowed to set the company's date
      if (isCachedCopy(j)) return j..['offline'] = true;
      await prefs.setString('wf_fo_home', jsonEncode(j));
      companyToday = DateTime.tryParse('${j['today'] ?? ''}');   // v10.5: the company's date
      await WfIdentity.apply(j['identity']);   // v10.4: the form's ID / phone formats
      return j;
    } on Object catch (e) {
      if (!isOffline(e)) rethrow;   // audit 16 Oct: a timeout / dropped connection is offline too
      final raw = prefs.getString('wf_fo_home');
      if (raw != null) return Map<String, dynamic>.from(jsonDecode(raw) as Map)..['offline'] = true;
      rethrow;
    }
  }

  /// v10.5 (audit MEDIUM): today's date of the COMPANY (/field-ops/home `today`) — report dates
  /// default to it and never go past it (the server refuses future dates).
  static DateTime? companyToday;

  /// Pure (26 Oct, stale-data audit): the day the screens use — the company's date, but the phone's
  /// once that is later (an app left open overnight kept yesterday's company date).
  static DateTime todayOf(DateTime? company, DateTime now) {
    final p = DateTime(now.year, now.month, now.day);
    if (company == null) return p;
    final c = DateTime(company.year, company.month, company.day);
    return p.isAfter(c) ? p : c;
  }

  /// Pure (26 Oct, stale-data audit): a reply WfApi.get answered from its kept copy (offline / 5xx).
  static bool isCachedCopy(Map j) => j['_cached'] == true;

  /// Pure (26 Oct, stale-data audit): is this plan copy for [want] (yyyy-MM-dd)?
  static bool planIsFor(Map j, String want) => '${j['date'] ?? ''}'.split('T').first == want;

  /// 26 Oct (stale-data audit): what this account left in memory — called at an account switch / sign-out.
  static void resetMemory() {
    companyToday = null;
    _visitPhotoCache.clear();
  }

  static Future<Map<String, dynamic>?> cachedHome() async {
    final raw = (await SharedPreferences.getInstance()).getString('wf_fo_home');
    return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  /// Active shops + my own waiting ones; nearest first when lat/lng are given. Cached for offline picking.
  static Future<List<Map<String, dynamic>>> shops({double? lat, double? lng, String? q, String? areaId, int limit = 200}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final rows = _list(await WfApi.get('/field-ops/shops${_q({
        'lat': lat?.toStringAsFixed(6), 'lng': lng?.toStringAsFixed(6), 'q': q, 'areaId': areaId, 'limit': '$limit'})}'));
      if ((q ?? '').isEmpty && areaId == null) await prefs.setString('wf_fo_shops', jsonEncode(rows));
      return rows;
    } on Object catch (e) {
      if (!isOffline(e)) rethrow;
      final raw = prefs.getString('wf_fo_shops');
      if (raw == null) rethrow;
      var rows = [for (final e in jsonDecode(raw) as List) Map<String, dynamic>.from(e as Map)];
      final s = (q ?? '').toLowerCase();
      if (s.isNotEmpty) {
        rows = rows.where((r) => '${r['name']} ${r['code']} ${r['owner_name'] ?? ''} ${r['phone'] ?? ''}'.toLowerCase().contains(s)).toList();
      }
      if (lat != null && lng != null) {
        for (final r in rows) {
          r['distance_m'] = distanceM(lat, lng, (r['latitude'] as num).toDouble(), (r['longitude'] as num).toDouble()).round();
        }
        rows.sort((a, b) => (a['distance_m'] as int).compareTo(b['distance_m'] as int));
      }
      return rows;
    }
  }

  static Future<Map<String, dynamic>> shop(String id) async => _json(await WfApi.get('/field-ops/shops/$id'));
  static Future<(Uint8List, String)> shopPhoto(String id) => WfSelf.download('/field-ops/shops/$id/photo');
  static Future<List<Map<String, dynamic>>> myShops() async => _list(await WfApi.get('/field-ops/my-shops'));

  static Future<List<Map<String, dynamic>>> duplicates({required String name, String? phone, String? whatsapp, String? ownerCnic,
      required double lat, required double lng}) async {
    final j = _json(await WfApi.post('/field-ops/shops/duplicates', {
      'name': name, 'phone': phone, 'whatsapp': whatsapp, 'ownerCnic': ownerCnic, 'lat': lat, 'lng': lng}));
    return [for (final e in (j['duplicates'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
  }

  /// {from, to, cards{visits, shops, repeatShops, flagged}, rows[…]}
  static Future<Map<String, dynamic>> visits(DateTime from, DateTime to) async =>
      _json(await WfApi.get('/field-ops/visits${_q({'from': day(from), 'to': day(to)})}'));

  /// v10.11 (run 1 F7): one visit of mine — the visit's fields, flagLabels,
  /// photos[{fileId, url, reused}] (url needs the bearer header), delivery (null or {…totals,
  /// lines[…]}; totals null when prices are hidden) and orders[{id, code, status, total, created_at}].
  /// Another employee's visit / an unknown id: 404 (WfApiError).
  static Future<Map<String, dynamic>> visit(String id) async =>
      _json(await WfApi.get('/field-ops/visits/${Uri.encodeComponent(id)}'));

  // Contract (15 Oct): GET /field-ops/visits/:id/photos/:fileId (own visits, Bearer) — bytes,
  // kept in memory for this run of the app (a failed load is not cached, so Retry asks again).
  static final Map<String, Uint8List> _visitPhotoCache = {};
  static Future<Uint8List> visitPhoto(String visitId, String fileId) async {
    final key = '$visitId/$fileId';
    final hit = _visitPhotoCache[key];
    if (hit != null) return hit;
    final (bytes, _) = await WfSelf.download('/field-ops/visits/${Uri.encodeComponent(visitId)}/photos/${Uri.encodeComponent(fileId)}');
    if (_visitPhotoCache.length >= 60) _visitPhotoCache.remove(_visitPhotoCache.keys.first);
    return _visitPhotoCache[key] = bytes;
  }

  /// Pure: a visit photo's url as an absolute address on our server ([base] = WfApi.base).
  static String photoUrl(String url, String base) =>
      url.startsWith('http://') || url.startsWith('https://') ? url : '$base${url.startsWith('/') ? '' : '/'}$url';

  /// v10.1 (D-99): {date, off, shops:[{shop_id, code, name, latitude, longitude, radius_m, area_name,
  ///  beat_code, beat_name, position, visited, visitedAt}], planned, visited, coverage, unplanned}.
  /// The last answer for today is kept for offline use.
  static Future<Map<String, dynamic>> plan([DateTime? date]) async {
    final prefs = await SharedPreferences.getInstance();
    final d = date == null ? null : day(date);
    final want = d ?? day(DateTime.now());
    try {
      final j = _json(await WfApi.get('/field-ops/plan${_q({'date': d})}'));
      // 26 Oct (stale-data audit): WfApi.get's kept copy (offline / 5xx) only for the day asked —
      // yesterday's copy of "today's plan" goes to the saved copy below, as offline does
      if (isCachedCopy(j)) {
        if (planIsFor(j, want)) return j..['offline'] = true;
        throw const SocketException('the kept plan is for another day');
      }
      if (d == null || d == day(DateTime.now())) await prefs.setString('wf_fo_plan', jsonEncode(j));
      return j;
    } on Object catch (e) {
      if (!isOffline(e)) rethrow;
      final raw = prefs.getString('wf_fo_plan');
      if (raw != null) {
        final j = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        if (planIsFor(j, want)) return j..['offline'] = true;
      }
      rethrow;
    }
  }

  /// A plan row as the shop map the visit form expects.
  static Map<String, dynamic> planShop(Map p) => {
        'id': p['shop_id'], 'code': p['code'], 'name': p['name'], 'name_ar': p['name_ar'], 'latitude': p['latitude'], 'longitude': p['longitude'],
        'radius_m': p['radius_m'], 'area_name': p['area_name'], 'status': 'active',
      };

  /// {from, to, current{…}, previous{…}, rank{rank, of}|null}
  static Future<Map<String, dynamic>> summary(DateTime from, DateTime to) async =>
      _json(await WfApi.get('/field-ops/summary${_q({'from': day(from), 'to': day(to)})}'));

  // ── offline copies (v10.10, test run 1 #11) ─────────────────────────────
  // The first visit of the day must work without internet: the shops, the forms' lists, today's
  // plan, the catalogue and the stock snapshot are saved when the hub opens and, after a sign-in,
  // by the heartbeat (through [syncQueue]) — at most every [warmEvery] per employee.

  static const String _kWarm = 'wf_fo_warm';
  static const Duration warmEvery = Duration(hours: 3);
  static bool _warming = false;

  /// Pure: is a new download of the offline copies due? [last] = '<employeeId>|<utc iso>' or null.
  static bool warmDue(String? last, String? employeeId, DateTime nowUtc, {Duration every = warmEvery}) {
    if (employeeId == null || employeeId.isEmpty) return false;
    if (last == null || last.isEmpty) return true;
    final i = last.lastIndexOf('|');
    if (i < 0 || last.substring(0, i) != employeeId) return true;
    final at = DateTime.tryParse(last.substring(i + 1));
    return at == null || nowUtc.difference(at.toUtc()) >= every;
  }

  /// Downloads the copies the Field Operations forms use offline. [force] (the hub) skips the
  /// time limit. Without internet nothing is noted, so the next heartbeat tries again.
  /// [homeFresh]: the caller has just downloaded /field-ops/home (not asked again).
  static Future<void> warmCache({bool force = false, bool homeFresh = false}) async {
    if (_warming || WfOutbox.capturing) return;
    final emp = WfIds.employeeId;
    if (emp == null) return;
    try {
      if (!await WfFeatures.on('fieldOps')) return;
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().toUtc();
      if (!force && !warmDue(prefs.getString(_kWarm), emp, now)) return;
      _warming = true;
      try {
        if (!homeFresh) await home();
      } on SocketException {
        return;   // offline: try again at the next heartbeat
      } on WfApiError {
        await prefs.setString(_kWarm, '$emp|${now.toIso8601String()}');   // module off: not every minute
        return;
      }
      try { await shops(); } catch (_) {}
      try { await plan(); } catch (_) {}
      if (await WfFoStock.stockOn() || await WfFoStock.ordersOn()) {
        try { await WfFoStock.catalog(); } catch (_) {}
      }
      if (await WfFoStock.stockOn()) {
        try { await WfFoStock.stock(); } catch (_) {}
        // Pixel offline test (21 Oct): today's planned shops' open order lines are kept fresh too —
        // offline the form showed an order delivered that morning from an older copy
        if (await WfFoStock.ordersOn()) {
          try {
            final p = await plan();
            for (final s in (p['shops'] as List? ?? const []).whereType<Map>().take(50)) {
              if (s['shop_id'] == null) continue;
              try { await WfFoStock.openOrderLines('${s['shop_id']}'); } catch (_) {}
            }
          } catch (_) {}
        }
      }
      await prefs.setString(_kWarm, '$emp|${now.toIso8601String()}');
    } catch (e) {
      debugPrint('⚠️ [FIELD OPS] offline copies: $e');
    } finally {
      _warming = false;
    }
  }

  /// Pure (test run 1 #9): the trusted-time evidence of a moment [age] before it was captured —
  /// a visit's evidence belongs to its GPS fix (the visit's `at`), not to the Save tap.
  static Map<String, dynamic> evidenceAged(Map<String, dynamic> e, Duration age) {
    final ms = e['elapsedMs'];
    if (ms is! num || age <= Duration.zero) return e;
    final v = ms.toInt() - age.inMilliseconds;
    return {...e, 'elapsedMs': v < 0 ? 0 : v};
  }

  /// The evidence for a GPS fix taken at [fixAt] (null when the phone cannot give one).
  static Future<Map<String, dynamic>?> evidenceForFix(DateTime fixAt) async {
    final e = await WfEvidence.capture();
    if (e == null) return null;
    return evidenceAged(e, DateTime.now().difference(fixAt));
  }

  // ── writes (sent now, or kept on the phone when offline) ─────────────────

  /// New shop: [body] without the photo ids; [shopPhoto] / [ownerPhoto] taken with the camera.
  /// v10.1: `at` = when the shop was recorded on the phone (needed to send it after a sign-out).
  static Future<FoResult> createShop(Map<String, dynamic> body, {FoPhoto? shopPhoto, FoPhoto? ownerPhoto}) =>
      _submit('shop', '/field-ops/shops', {...body, 'at': body['at'] ?? WfApi.utcIso(DateTime.now())}, [
        if (shopPhoto != null) ('shop_photo', 'shopPhotoFileId', shopPhoto),
        if (ownerPhoto != null) ('owner_photo', 'ownerPhotoFileId', ownerPhoto),
      ]);

  /// Visit: [body] = {clientRef, shopId, at, lat, lng, accuracy, mock, purposeId, remarks}; photos from the camera.
  /// Online refusals (e.g. 409 OUTSIDE_SHOP_RADIUS) are thrown as WfApiError and NOT queued.
  static Future<FoResult> logVisit(Map<String, dynamic> body, List<FoPhoto> photos) =>
      _submit('visit', '/field-ops/visits', body, [for (final ph in photos) ('field_visit_photo', 'photoFileIds', ph)]);

  /// "Fix shop location": waits for a manager's approval.
  /// v10.1: `at` = when it was recorded on the phone.
  /// Pure (audit 2): the words after a location correction — the reply is {id, status:'pending',
  /// replay} (replay: the same clientRef was already received).
  static String locationReplyWords(FoResult r) {
    if (r.queued) return 'Saved on this phone — it will be sent when you are online.';
    if (r.answer?['replay'] == true) return 'Already sent. Your office will approve the new location.';
    return 'Sent. Your office will approve the new location.';
  }

  static Future<FoResult> fixLocation(String shopId, Map<String, dynamic> body) =>
      _submit('location', '/field-ops/shops/$shopId/location', {...body, 'at': body['at'] ?? WfApi.utcIso(DateTime.now())}, const []);

  static Future<FoResult> _submit(String kind, String path, Map<String, dynamic> body, List<(String, String, FoPhoto)> photos) =>
      submitQueued(kind, path, body, photos);

  /// Sends [body] to [path] now (photos first: `(file kind, body field, photo)`), or keeps it in the
  /// queue when there is no internet. [label] names the item in "Not accepted: …" messages.
  /// A path with `{ref:<clientRef>}` (a CRM check-out of a visit checked in offline) is always queued.
  /// [afterQueued] (v10.10 HD 3): an earlier item of the same record is still waiting — this one
  /// goes into the queue behind it, never ahead of it.
  /// Pure (Phase D, 28 Oct): the usage key of a queued record (null = not counted).
  static String? usageKey(String kind, String path, Map<String, dynamic> body) => switch (kind) {
        'visit' => body['kind'] == 'stock_delivery' ? 'stock_delivery' : 'field_visit_submit',
        'shop' => 'shop_add',
        'fo_order' => 'order_book',
        'fo_receive' => 'stock_receive',
        'tk_marks' => 'tk_mark',
        'crm_visit' => 'crm_visit',
        'hd_job' => path.endsWith('/checkin') || path.endsWith('/check-in') ? 'hd_job_checkin' : null,
        _ => null,
      };

  static Future<FoResult> submitQueued(String kind, String path, Map<String, dynamic> body, List<(String, String, FoPhoto)> photos,
      {String? label, bool afterQueued = false}) async {
    final key = usageKey(kind, path, body);
    try {
      final r = await _submitQueued(kind, path, body, photos, label: label, afterQueued: afterQueued);
      if (key != null) WfUsage.note(key, offline: r.queued);   // Phase D (28 Oct): success signal
      return r;
    } on WfApiError {
      if (key != null) WfUsage.note(key, outcome: 'fail');
      rethrow;
    }
  }

  static Future<FoResult> _submitQueued(String kind, String path, Map<String, dynamic> body, List<(String, String, FoPhoto)> photos,
      {String? label, bool afterQueued = false}) async {
    body = await WfEvidence.attach(body);   // v10.10 (week 2): trusted time, captured when the record is made
    if (afterQueued || await _resolve(path) == null || await _resolveBody(body) == null) {
      // build 96: an order waiting for its visit was made online — offline only if it goes late
      await _enqueue(kind, path, body, photos, label: label, tried: !localFirstKinds.contains(kind));
      unawaited(syncQueue());   // the check-in may be ready to go now
      return const FoResult.queued();
    }
    // Build 96 (LABLI1, owner 22 Nov): shops, visits and orders are saved on the phone FIRST and
    // sent from there; the form waits at most [liveWait] for the server's answer
    if (localFirstKinds.contains(kind)) return _localFirst(kind, path, body, photos, label: label);
    path = (await _resolve(path))!;
    return _sendNow(kind, path, body, photos, label: label);
  }

  /// The live send: photos first, then the request. Network failures queue the item (as before).
  static Future<FoResult> _sendNow(String kind, String path, Map<String, dynamic> body, List<(String, String, FoPhoto)> photos,
      {String? label, bool queueOnFail = true}) async {
    final clientRef = '${body['clientRef']}';
    try {
      final out = Map<String, dynamic>.from((await _resolveBody(body))!);
      for (var i = 0; i < photos.length; i++) {
        final (fileKind, field, ph) = photos[i];
        // v10.5 (audit 13): each picture has its own ref (a retaken photo never reuses the old one)
        final id = await WfApi.uploadFile(ph.bytes, kind: fileKind, seed: '$clientRef|$i|${ph.at.microsecondsSinceEpoch}', at: ph.at, lat: ph.lat, lng: ph.lng);
        if (id == null) throw const WfApiError(409, 'STORAGE_FULL', 'Your company’s storage is full. Please tell your HR.');
        putFileId(out, field, id);
      }
      final r = await WfApi.post(path, out);
      final answer = decode(r, module: kind.startsWith('crm') ? 'CRM' : 'Field Operations');
      await _remember(clientRef, answer);
      return FoResult.sent(answer);
    } on SocketException {
      if (!queueOnFail) rethrow;   // build 96: a saved-first item is already in the queue
      await _enqueue(kind, path, body, photos, label: label);
      return const FoResult.queued();
    } on TimeoutException {
      if (!queueOnFail) rethrow;
      await _enqueue(kind, path, body, photos, label: label);
      return const FoResult.queued();
    } on http.ClientException {
      if (!queueOnFail) rethrow;
      // Audit (15 Oct): a dropped connection is offline too (queued, same clientRef)
      await _enqueue(kind, path, body, photos, label: label);
      return const FoResult.queued();
    } on WfApiError catch (e) {
      // server 1.15.1 (§20.2): the shop left my list — the list is read again, the screen says why
      if (e.code == shopNotInList) unawaited(warmCache(force: true));
      rethrow;
    }
  }

  static const String shopNotInList = 'SHOP_NOT_IN_YOUR_LIST';

  // ── save first, send in the background (build 96, LABLI1) ─────────────────
  // Prod 21 Nov: on weak 4.5G each photo upload waited up to 60 s and the request 30 s BEFORE the
  // item was queued ("Screen stuck: /FoAddShopScreen" ×20); 98% of one person's visits then went
  // as offline. Now the item is written to the queue first (never lost, even if the app is killed),
  // one live send starts at once, and the form closes after [liveWait] at the latest with "Saved
  // on this phone". A server refusal that arrives while the form still waits is shown in the form
  // (the item is removed, as before); a later one goes to "Not accepted" like any queued item.

  /// Kinds saved first (owner 22 Nov: Add shop, visit, order).
  static const localFirstKinds = {'shop', 'visit', 'fo_order'};

  /// How long a form waits for the server before it closes with "Saved on this phone".
  static Duration liveWait = const Duration(seconds: 8);

  /// Queue files a live send owns right now (the queue sender leaves them alone).
  static final Set<String> _inFlight = <String>{};

  /// Tests: stands in for the live send; [debugNoQueueSync] keeps the queue sender out.
  @visibleForTesting
  static Future<FoResult> Function(String kind, String path, Map<String, dynamic> body)? debugSendNow;
  @visibleForTesting
  static bool debugNoQueueSync = false;
  @visibleForTesting
  static Future<FoResult> localFirstForTest(String kind, String path, Map<String, dynamic> body) =>
      _localFirst(kind, path, body, const []);

  /// Pure: is a queue item's live answer final (refused) — not "try again later"?
  static bool isFinalRefusal(WfApiError e) => !(e.code == 'STORAGE_FULL' || e.status >= 500 || WfApi.isHold(e.status, e.code));

  /// Pure (build 96): a record sent from the queue goes as offline when an earlier try failed or it
  /// is sent more than 2 min after it was made (the breaks rule). Items queued by builds before 96
  /// carry no `tried` and were all queued after a failure.
  static bool sendsLate(Map<String, dynamic> item, DateTime now) {
    if (item['tried'] != false) return true;
    final made = DateTime.tryParse('${item['createdAt'] ?? ''}');
    return made == null || now.toUtc().difference(made.toUtc()) > const Duration(minutes: 2);
  }

  static Future<FoResult> _localFirst(String kind, String path, Map<String, dynamic> body,
      List<(String, String, FoPhoto)> photos, {String? label}) async {
    final f = await _enqueue(kind, path, body, photos, label: label, tried: false);
    final name = p.basename(f.path);
    _inFlight.add(name);
    final madeAt = DateTime.now();
    final done = Completer<FoResult>();
    var formWaiting = true;
    unawaited(() async {
      try {
        final resolved = (await _resolve(path))!;
        final send = Map<String, dynamic>.from(body);
        // a live send that took longer than 2 min is offline too (the server flags, never refuses)
        if (sendsAsOffline(kind) && DateTime.now().difference(madeAt) > const Duration(minutes: 2)) send['offline'] = true;
        final r = await (debugSendNow != null
            ? debugSendNow!(kind, resolved, send)
            : _sendNow(kind, resolved, send, photos, label: label, queueOnFail: false));
        await _removeFile(f);
        if (!done.isCompleted) done.complete(r);
        if (!debugNoQueueSync) unawaited(syncQueue());   // an order naming this visit by {ref:…} can go now
      } on WfApiError catch (e) {
        if (isFinalRefusal(e)) {
          if (formWaiting) {
            await _removeFile(f);
            if (!done.isCompleted) done.completeError(e);   // the form shows it, as before
          } else {
            await _refuse(<String, dynamic>{'kind': kind, 'path': path, if (label != null) 'label': label}, body, path,
                '${body['clientRef']}', e.status, e.code, e.message.trim().isEmpty ? 'Refused' : e.message);
            await _removeFile(f);
          }
        } else {
          await _markTried(f);   // storage full / server busy: the queue tries again
          if (!done.isCompleted) done.complete(const FoResult.queued());
        }
      } catch (e) {
        await _markTried(f);     // no network / timeout: the queue sends it later, as offline
        if (!done.isCompleted) done.complete(const FoResult.queued());
      } finally {
        _inFlight.remove(name);
        await count();
      }
    }());
    return done.future.timeout(liveWait, onTimeout: () {
      formWaiting = false;
      return const FoResult.queued();
    });
  }

  static Future<void> _removeFile(File f) async {
    try {
      final item = Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map);
      final photos = [for (final e in (item['photos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
      await _remove(f.parent, f, photos);
    } catch (_) {
      try { await f.delete(); } catch (_) {}
    }
  }

  static Future<void> _markTried(File f) async {
    try {
      if (!await f.exists()) return;
      final item = Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map);
      item['tried'] = true;
      await _writeAtomic(f, jsonEncode(item));
    } catch (_) {}
  }

  // ── clientRef → server id (v10.8): a later queued request may name an earlier one ──

  static const String _kIds = 'wf_queue_ids';
  static final RegExp _refInPath = RegExp(r'\{ref:([^}]+)\}');

  /// The id the server gave the record sent with [clientRef] (null = not sent yet).
  static Future<String?> idOf(String clientRef) async {
    final raw = (await SharedPreferences.getInstance()).getString(_kIds);
    if (raw == null) return null;
    try { return (jsonDecode(raw) as Map)[clientRef]?.toString(); } catch (_) { return null; }
  }

  /// 16 Oct: the clientRefs whose record got server id [id] (reverse of [idOf]) — a CRM reminder
  /// made offline is named by its clientRef, a later cancel knows only the server id.
  static Future<List<String>> refsOf(String id) async {
    final raw = (await SharedPreferences.getInstance()).getString(_kIds);
    if (raw == null) return const [];
    try { return refsIn(jsonDecode(raw) as Map, id); } catch (_) { return const []; }
  }

  /// Pure part of [refsOf].
  static List<String> refsIn(Map ids, String id) =>
      [for (final e in ids.entries) if ('${e.value}' == id && id.isNotEmpty && id != refusedId) '${e.key}'];

  /// A refused record: requests that name it are dropped too (their record does not exist).
  static const String refusedId = '!refused';

  static Future<void> _remember(String clientRef, Map<String, dynamic> answer) async {
    final id = answer['id']?.toString();
    // 16 Oct: CRM replies echo clientRef — the phone's own ref is kept as the key either way
    if ((clientRef.isEmpty || clientRef == 'null') && answer['clientRef'] != null) clientRef = '${answer['clientRef']}';
    if (id == null || clientRef.isEmpty || clientRef == 'null') return;
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> m = {};
    try { m = Map<String, dynamic>.from(jsonDecode(prefs.getString(_kIds) ?? '{}') as Map); } catch (_) {}
    m[clientRef] = id;
    while (m.length > 200) { m.remove(m.keys.first); }
    await prefs.setString(_kIds, jsonEncode(m));
  }

  /// [path] with every `{ref:…}` replaced by its server id; null while one is not known yet.
  static Future<String?> _resolve(String path) async {
    var out = path;
    for (final m in _refInPath.allMatches(path)) {
      final id = await idOf(m.group(1)!);
      if (id == null) return null;
      out = out.replaceAll(m.group(0)!, id);
    }
    return out;
  }

  /// Body fields that hold a LIST of file ids (v10.10 HD 3: a job's photos go as `fileIds`).
  static bool isListField(String field) => field == 'photoFileIds' || field == 'fileIds' || field == 'damageFileIds';   // fleet (15 Oct): several damage photos

  /// Pure: puts an uploaded file id into [body] at [field]. A list field gets it appended; a field
  /// `name@i` (§27.3 Timekeeper marks) goes into `body['marks'][i][name]`, and `name@*` into every
  /// mark (one batch photo when rules.groupPhoto).
  static void putFileId(Map<String, dynamic> body, String field, String id) {
    final at = field.indexOf('@');
    if (at > 0) {
      final name = field.substring(0, at), which = field.substring(at + 1);
      final marks = body['marks'];
      if (marks is! List) return;
      for (var i = 0; i < marks.length; i++) {
        if (which == '*' || which == '$i') {
          final m = Map<String, dynamic>.from(marks[i] as Map)..[name] = id;
          marks[i] = m;
        }
      }
      return;
    }
    if (isListField(field)) {
      ((body[field] ??= <String>[]) as List).add(id);
    } else {
      body[field] = id;
    }
  }

  /// Pure: clientRefs of marks the server answered REQUEST_NOT_FOUND (kept and resent later).
  static Set<String> tkKeep(String responseBody) {
    try {
      final j = jsonDecode(responseBody);
      return {
        for (final r in (j is Map ? j['results'] as List? ?? const [] : const []))
          if (r is Map && r['ok'] != true && r['error'] is Map && (r['error'] as Map)['code'] == 'REQUEST_NOT_FOUND') '${r['clientRef']}'
      };
    } catch (_) {
      return const {};
    }
  }

  /// Pure: the queue item cut down to the marks in [keep] — their photo slots renumbered
  /// (`@i` → new index, `@*` kept; uploaded file ids are kept so nothing uploads twice).
  static Map<String, dynamic> tkKeepItem(Map<String, dynamic> item, Set<String> keep) {
    final body = Map<String, dynamic>.from(item['body'] as Map);
    final marks = [for (final m in (body['marks'] as List? ?? const [])) Map<String, dynamic>.from(m as Map)];
    final newIndex = <int, int>{};
    final kept = <Map<String, dynamic>>[];
    for (var i = 0; i < marks.length; i++) {
      if (keep.contains('${marks[i]['clientRef']}')) { newIndex[i] = kept.length; kept.add(marks[i]); }
    }
    final photos = <Map<String, dynamic>>[];
    for (final ph in (item['photos'] as List? ?? const [])) {
      final p0 = Map<String, dynamic>.from(ph as Map);
      final f = '${p0['field']}';
      final at = f.indexOf('@');
      if (at > 0 && f.substring(at + 1) != '*') {
        final ni = newIndex[int.tryParse(f.substring(at + 1)) ?? -1];
        if (ni == null) continue;
        p0['field'] = '${f.substring(0, at)}@$ni';
      }
      photos.add(p0);
    }
    return {...item, 'body': {...body, 'marks': kept, if (kept.isNotEmpty) 'clientRef': kept.first['clientRef']}, 'photos': photos};
  }

  /// Rewrites the queue file with only the kept marks (a mark of a refused wager is dropped).
  static Future<bool> _tkRequeue(File f, Map<String, dynamic> item, Set<String> keep) async {
    final next = tkKeepItem(item, keep);
    final marks = [for (final m in (next['body'] as Map)['marks'] as List) m as Map];
    final alive = <Map>[];
    for (final m in marks) {
      final rr = m['requestRef'];
      if (rr != null && await idOf('$rr') == refusedId) {
        await WfRefused.add(stream: 'Timekeeper', what: 'Mark', status: 0, code: 'PARENT_REFUSED', message: 'Not sent: the wager request was not accepted.');
      } else {
        alive.add(m);
      }
    }
    if (alive.isEmpty) return false;
    final out = tkKeepItem(next, {for (final m in alive) '${m['clientRef']}'});
    await _writeAtomic(f, jsonEncode(out));   // Audit 23 Oct (SA-01): never half-written
    return true;
  }

  /// Pure: the Sync details stream a queue item belongs to.
  static String streamOf(String kind) => kind.startsWith('hd') ? 'Help Desk' : kind.startsWith('crm') ? 'CRM'
      : kind.startsWith('tk') ? 'Timekeeper' : 'Field operations';

  /// §27.3: marks the server answered with ok: false (sent later from the queue) go to the
  /// "Not accepted" list, each with its person.
  static Future<void> _tkRefusedMarks(String responseBody, Map<String, dynamic> body) async {
    try {
      final j = jsonDecode(responseBody);
      final results = j is Map && j['results'] is List ? j['results'] as List : const [];
      // the person's name per mark clientRef, kept on the phone by WfTimekeeper (never sent)
      Map names = const {};
      try { names = jsonDecode((await SharedPreferences.getInstance()).getString('wf_tk_mark_names') ?? '{}') as Map; } catch (_) {}
      for (final r in results) {
        if (r is! Map || r['ok'] == true) continue;
        if (r['error'] is Map && (r['error'] as Map)['code'] == 'REQUEST_NOT_FOUND') continue;   // stays queued
        final e = r['error'] is Map ? r['error'] as Map : const {};
        await WfRefused.add(stream: 'Timekeeper', what: 'Mark for ${names['${r['clientRef']}'] ?? 'a person'}',
            status: 400, code: '${e['code'] ?? ''}', message: WfErrors.safeText('${e['message'] ?? ''}') ? '${e['message']}' : 'Not accepted');   // owner (19 Oct, errors): plain words only
      }
    } catch (_) {}
  }

  /// Pure: the `{ref:…}` placeholder for a record not sent yet (tests).
  static String refPath(String clientRef) => '{ref:$clientRef}';

  /// v10.10 (D-109): top-level body values that are exactly `{ref:<clientRef>}` (a Help Desk ticket
  /// for a customer added offline) get the id the server gave that record. Pure: [lookup] gives the
  /// id or null; the result is null while one is not known yet (the item waits, like a path).
  static Map<String, dynamic>? swapBodyRefs(Map<String, dynamic> body, String? Function(String clientRef) lookup) {
    final out = Map<String, dynamic>.from(body);
    for (final e in body.entries) {
      final v = e.value;
      if (v is! String) continue;
      final m = _refInPath.firstMatch(v);
      if (m == null || m.group(0) != v) continue;
      final id = lookup(m.group(1)!);
      if (id == null) return null;
      out[e.key] = id;
    }
    return out;
  }

  static bool hasBodyRef(Map<String, dynamic> body) => body.values.any((v) => v is String && _refInPath.hasMatch(v));

  static Future<Map<String, dynamic>?> _resolveBody(Map<String, dynamic> body) async {
    if (!hasBodyRef(body)) return body;
    final ids = <String, String?>{};
    for (final v in body.values) {
      final m = v is String ? _refInPath.firstMatch(v) : null;
      if (m != null) ids[m.group(1)!] = await idOf(m.group(1)!);
    }
    return swapBodyRefs(body, (r) => ids[r]);
  }

  // ── the queue ────────────────────────────────────────────────────────────

  static Future<Directory> _dir() async {
    final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'field_ops_queue'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// Deleted by the sign-out wipe (after its last sending attempt).
  static Future<void> deleteQueue() async {
    try {
      final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'field_ops_queue'));
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
    queued.value = 0;
  }

  static Future<File> _enqueue(String kind, String path, Map<String, dynamic> body, List<(String, String, FoPhoto)> photos, {String? label, bool tried = true}) async {
    final d = await _dir();
    // v10.8: a CRM lead / contact saved offline is kept even when it looks like a duplicate (the office sees both)
    if (kind == 'crm_lead' || kind == 'crm_contact') body = {...body, 'allowDuplicate': true};
    final stamp = DateTime.now().microsecondsSinceEpoch.toString().padLeft(20, '0');
    final ref = '${body['clientRef']}';
    final ph = <Map<String, dynamic>>[];
    for (var i = 0; i < photos.length; i++) {
      final (fileKind, field, photo) = photos[i];
      final f = File(p.join(d.path, '${stamp}_$i.jpg'));
      await WfVault.writeFile(f, photo.bytes);   // v10.6 (audit 3): encrypted while waiting
      ph.add({'kind': fileKind, 'field': field, 'file': p.basename(f.path), 'at': photo.at.toUtc().toIso8601String(),
        'lat': photo.lat, 'lng': photo.lng, 'fileId': null});
    }
    final item = {'kind': kind, 'path': path, 'body': body, 'photos': ph, 'employeeId': WfIds.employeeId, 'createdAt': DateTime.now().toUtc().toIso8601String(),
      if (label != null) 'label': label, 'tried': tried};
    final out = File(p.join(d.path, '${stamp}_$ref.json'));
    await _writeAtomic(out, jsonEncode(item));   // Audit 23 Oct (SA-01)
    await count();
    return out;
  }

  /// Items waiting on this phone (for the hub and WfOutbox.pendingCounts).
  static Future<int> count() async {
    try {
      final d = await _dir();
      final n = await d.list().where((e) => e is File && e.path.endsWith('.json')).length;
      queued.value = n;
      return n;
    } catch (_) {
      return 0;
    }
  }

  /// What was made offline, newest first (My visits shows them as "Waiting to send").
  static Future<List<Map<String, dynamic>>> queuedItems() async {
    final out = <Map<String, dynamic>>[];
    try {
      final d = await _dir();
      final files = await d.list().where((e) => e is File && e.path.endsWith('.json')).cast<File>().toList();
      files.sort((a, b) => b.path.compareTo(a.path));
      for (final f in files) {
        out.add(Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
      }
    } catch (_) {}
    return out;
  }

  /// v10.10: the photos of queued items whose path matches [pathTest], decrypted for showing
  /// ("waiting" thumbnails); photos already uploaded (fileId set) are skipped.
  static Future<List<Uint8List>> queuedPhotos(bool Function(String path) pathTest) async {
    final out = <Uint8List>[];
    try {
      final d = await _dir();
      for (final q in (await queuedItems()).reversed) {
        if (!pathTest('${q['path'] ?? ''}')) continue;
        for (final ph in ((q['photos'] as List?) ?? const [])) {
          if (ph is! Map || ph['fileId'] != null) continue;
          final f = File(p.join(d.path, '${ph['file']}'));
          if (await f.exists()) out.add(await WfVault.readFile(f));
        }
      }
    } catch (_) {}
    return out;
  }

  /// Messages of queued items the server refused for good (shown once on the hub, then cleared).
  static Future<List<String>> takeRefused() async {
    final prefs = await SharedPreferences.getInstance();
    final l = prefs.getStringList(_kRefused) ?? const [];
    if (l.isNotEmpty) await prefs.remove(_kRefused);
    return l;
  }

  static bool _syncing = false;

  /// Sends the queue in order. Stops at the first network problem (the rest waits).
  static Future<void> syncQueue() async {
    // v10.1: at a sign-out the outbox capture runs this too — uploads and requests are then
    // written to the encrypted send-only store (placeholder file ids) and leave this queue.
    if (_syncing && WfOutbox.capturing) {
      // a normal send is still running: let it finish so nothing is left out of the store
      for (var i = 0; i < 120 && _syncing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    // build 96: a sign-out keeps what is still being sent live — wait for those sends to end (each
    // removes its item on success or leaves it for the store below)
    if (WfOutbox.capturing) {
      for (var i = 0; i < 180 && _inFlight.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    if (_syncing) return;
    _syncing = true;
    try {
      final d = await _dir();
      final files = await d.list().where((e) => e is File && e.path.endsWith('.json')).cast<File>().toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        if (_inFlight.contains(p.basename(f.path))) continue;   // build 96: its live send is still running
        // Audit 23 Oct (SA-01): a damaged file / item is moved aside (kept as .bad, never deleted)
        // so it no longer blocks the oldest-first queue
        late final Map<String, dynamic> item;
        late Map<String, dynamic> body;
        late final List<Map<String, dynamic>> photos;
        try {
          item = Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map);
          body = Map<String, dynamic>.from(item['body'] as Map);
          photos = [for (final e in (item['photos'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
        } catch (e) {
          if (!isDamagedQueueError(e)) rethrow;
          await _setAside(f, e);
          continue;
        }
        if (item['employeeId'] != null && WfIds.employeeId != null && item['employeeId'] != WfIds.employeeId) continue;
        final ref = '${body['clientRef']}';
        // v10.8: a check-out waits for its check-in (sent earlier in this loop, or later); at a sign-out
        // it goes into the send-only store with its {ref:…} and the sender fills in the check-in's id
        final path = await _resolve('${item['path']}') ?? (WfOutbox.capturing ? '${item['path']}' : null);
        if (path == null) continue;
        if (WfOutbox.capturing && !WfOutbox.isCaptured(path)) continue;   // not a send-only route: stays here
        if (path.contains(refusedId)) {
          await _droppedWithParent(item);
          await _remove(d, f, photos);   // its check-in was refused: nothing to check out of
          continue;
        }
        // v10.10 (D-109): a body naming an earlier record by {ref:…} waits for it (at a sign-out the
        // send-only store swaps it); dropped when that record was refused
        final rb = await _resolveBody(body);
        if (rb == null && !WfOutbox.capturing) continue;
        if (rb != null) {
          if (rb.values.contains(refusedId)) {
            await _droppedWithParent(item);
            await _remove(d, f, photos);
            continue;
          }
          body = rb;
        }
        try {
          // 1. photos (each upload is saved, so a later try does not upload it again)
          for (var i = 0; i < photos.length; i++) {
            if (photos[i]['fileId'] != null) continue;
            final file = File(p.join(d.path, '${photos[i]['file']}'));
            final id = await WfApi.uploadFile(await WfVault.readFile(file), kind: '${photos[i]['kind']}',
                seed: '$ref|$i|${DateTime.tryParse('${photos[i]['at']}')?.microsecondsSinceEpoch ?? 0}',
                at: DateTime.tryParse('${photos[i]['at']}'), lat: (photos[i]['lat'] as num?)?.toDouble(), lng: (photos[i]['lng'] as num?)?.toDouble());
            if (id == null) throw const WfApiError(409, 'STORAGE_FULL', 'Your company’s storage is full.');
            photos[i]['fileId'] = id;
            item['photos'] = photos;
            await _writeAtomic(f, jsonEncode(item));   // Audit 23 Oct (SA-01)
          }
          // 2. the request, with the file ids; a visit made offline is sent as offline
          for (final ph in photos) {
            putFileId(body, '${ph['field']}', '${ph['fileId']}');
          }
          // build 96: only when a try failed or it goes > 2 min after it was made (saved-first items)
          if (sendsAsOffline('${item['kind']}') && sendsLate(item, DateTime.now())) body['offline'] = true;   // §20.8: an order booked offline
          // §27.3: Timekeeper marks kept on the phone are sent as offline (never refused for the
          // person's state; the server flags state_conflict)
          if (item['kind'] == 'tk_marks') {
            body['marks'] = [for (final m in (body['marks'] as List? ?? const [])) {...Map<String, dynamic>.from(m as Map), 'offline': true}];
          }
          final r = await WfApi.post(path, body);
          // v10.5 (audit 13): later = auth, frozen, update, rate limit, server errors, consent not yet
          // accepted, module switched off for now; only a validation refusal deletes the item
          final code = WfApi.errorCode(r);
          // Contract (15 Oct): only the documented hold codes (and a bare 403) wait; AFTER_SIGN_OUT and
          // every other coded 4xx (NOT_YOURS, EMPLOYEE_INACTIVE, ALREADY_REQUESTED …) is final.
          // Contract (16 Oct, final): any 403 is a refusal of this item only (listed, dropped below).
          if (WfApi.isHold(r.statusCode, code)) {
            break;
          }
          // §27: NOT_TIMEKEEPER on a write = made after the role ended → refused (dropped below)
          if (r.statusCode >= 400) {
            String msg = 'Refused';
            try { msg = ((jsonDecode(r.body) as Map)['message'] ?? msg).toString(); } catch (_) {}
            await _refuse(item, body, path, ref, r.statusCode, code, msg);
          } else {
            try {
              final ans = Map<String, dynamic>.from(jsonDecode(r.body) as Map);
              await _remember(ref, ans);
              // 16 Oct: a queued CRM complete — its next step's reminder was named by the next clientRef
              final nx = ans['next'], bn = body['next'];
              if (nx is Map && bn is Map && bn['clientRef'] != null) await _remember('${bn['clientRef']}', Map<String, dynamic>.from(nx));
            } catch (_) {}
            // §27.3: one result per mark (never all-or-nothing) — the refused ones are listed;
            // REQUEST_NOT_FOUND (its wager request not on the server yet) stays queued
            if (item['kind'] == 'tk_marks') {
              await _tkRefusedMarks(r.body, body);
              final keep = tkKeep(r.body);
              if (keep.isNotEmpty && await _tkRequeue(f, item, keep)) continue;
            }
          }
          await _remove(d, f, photos);
        } on SocketException {
          break;
        } on TimeoutException {
          break;
        } on WfApiError catch (e) {
          // a photo upload: later unless the server refused the picture itself (validation 4xx)
          if (e.code == 'STORAGE_FULL' || e.status >= 500 || WfApi.isHold(e.status, e.code)) break;
          // audit 16 Oct: never dropped silently — listed as refused, and records naming it are dropped too
          await _refuse(item, body, path, ref, e.status, e.code, WfApi.isTooLarge(e.status, e.code) ? 'The file is too large'
              : e.message.trim().isEmpty ? 'A photo was refused.' : e.message);   // 16 Oct: 413 refused, never retried
          await _remove(d, f, photos);
        } on http.ClientException {
          break;
        } catch (e) {
          debugPrint('⚠️ [FIELD OPS] queue item $ref: $e');
          break;
        }
      }
    } catch (e) {
      debugPrint('⚠️ [FIELD OPS] queue: $e');
    } finally {
      _syncing = false;
      await count();
      // test run 1 #11: the heartbeat runs this after a sign-in — keep the offline copies fresh
      unawaited(warmCache());
    }
  }

  /// A refused queue item: listed for the hub and in Sync details, and its clientRef marked refused
  /// so records that name it by {ref:…} are dropped with it.
  static Future<void> _refuse(Map<String, dynamic> item, Map<String, dynamic> body, String path, String ref,
      int status, String code, String msg) async {
    final prefs = await SharedPreferences.getInstance();
    final l = prefs.getStringList(_kRefused) ?? <String>[];
    final what = '${item['label'] ?? (item['kind'] == 'visit' ? 'Visit' : item['kind'] == 'shop' ? 'Shop "${body['name']}"' : 'Location fix')}';
    final k0 = '${item['kind']}';
    l.add('$what: $msg');
    await prefs.setStringList(_kRefused, l);
    // v10.10 (audit week 1): also in the app-wide list shown in Sync details
    await WfRefused.add(stream: streamOf(k0), what: what, status: status, code: code, message: msg);
    // 28 Oct (§20.2): a saved visit / delivery / order for a shop no longer in my list — the shop list
    // is re-read at once (as on a direct send), so the next pick shows only my shops
    if (code == shopNotInList) unawaited(warmCache(force: true));
    // v10.10 (HD 3): a refused field job step (e.g. 400 recordedAt) is also shown on its job
    final jm = item['kind'] == 'hd_job' ? RegExp(r'^/helpdesk/jobs/([^/]+)/').firstMatch(path) : null;
    if (jm != null) {
      final jl = prefs.getStringList('wf_hd_job_refused') ?? <String>[];
      jl.add(jsonEncode({'jobId': jm.group(1), 'message': '${item['label'] ?? 'Step'}: $msg'}));
      await prefs.setStringList('wf_hd_job_refused', jl);
    }
    await _remember(ref, {'id': refusedId});
  }

  /// v10.10: an item that named a record the server refused (e.g. an order booked on a refused
  /// visit) is dropped too — listed in Sync details so it does not vanish.
  static Future<void> _droppedWithParent(Map<String, dynamic> item) async {
    final k = '${item['kind']}';
    await WfRefused.add(
        stream: streamOf(k),
        what: '${item['label'] ?? k}', status: 0, code: 'PARENT_REFUSED',
        message: 'Not sent: the record it belongs to was not accepted.');
  }

  static Future<void> _remove(Directory d, File f, List<Map<String, dynamic>> photos) async {
    for (final ph in photos) {
      try { await File(p.join(d.path, '${ph['file']}')).delete(); } catch (_) {}
    }
    try { await f.delete(); } catch (_) {}
  }

  // ── geometry (offline nearest-first only; the server measures the real distance) ──

  /// Audit 23 Oct (SA-01), pure: an error that will never pass on a retry (a damaged queue file
  /// or item) — FileSystem / network errors are not, they wait as before.
  static bool isDamagedQueueError(Object e) => e is FormatException || e is TypeError;

  /// Audit 23 Oct (SA-01): renamed to `<name>.bad` (the owner keeps the evidence); out of count().
  static Future<void> _setAside(File f, Object e) async {
    debugPrint('⚠️ [FIELD OPS] damaged queue file ${p.basename(f.path)} set aside: $e');
    try { await f.rename('${f.path}.bad'); } catch (_) {}
  }

  /// Audit 23 Oct (SA-01): written to a temp file then renamed, so a crash never leaves half a file.
  static Future<void> _writeAtomic(File f, String text) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  /// Audit 23 Oct (SC-01/SC-04), pure: a coordinate sent as a number or numeric string, else null.
  static double? coord(Object? v) {
    final d = v is num ? v.toDouble() : v is String ? double.tryParse(v.trim()) : null;
    return d != null && d.isFinite ? d : null;
  }

  static double distanceM(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
    final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(a.clamp(0, 1)));
  }
}

/// Field Ops (16 Oct): pure helpers for the plan map's road route (kept here so they are testable).
class FoPlanRoute {
  FoPlanRoute._();

  /// POST /geo/directions takes 2–27 points.
  static const int maxPoints = 27;

  /// Field Ops (16 Oct): the stops in route order, cut to the first 27 the server accepts.
  static List<List<double>> capPoints(List<List<double>> pts) =>
      pts.length <= maxPoints ? List.of(pts) : pts.sublist(0, maxPoints);

  /// Field Ops (16 Oct): one key per stop list (order matters), for the cache and to skip repeat calls.
  static String key(List<List<double>> pts) =>
      pts.map((p) => '${p[0].toStringAsFixed(6)},${p[1].toStringAsFixed(6)}').join(';');

  /// Field Ops (16 Oct): no road geometry (failed call or < 2 points) → dashed straight line.
  static bool useStraightLine(WfRoute? r) => r == null || r.path.length < 2;

  static const String unavailableLabel = 'Route unavailable – straight line';

  /// Field Ops (16 Oct): "≈ 12.4 km · about 35 min (estimate)", only the parts the reply has
  /// (WfGeo.directions turns a missing distanceM/durationS into 0); null = nothing to show.
  static String? estimateLabel(double distanceM, double durationS) {
    final parts = <String>[
      if (distanceM > 0) '≈ ${(distanceM / 1000).toStringAsFixed(1)} km',
      if (durationS > 0) 'about ${_dur(durationS)}',
    ];
    return parts.isEmpty ? null : '${parts.join(' · ')} (estimate)';
  }

  static String _dur(double s) {
    final m = (s / 60).round().clamp(1, 1 << 30);
    if (m < 60) return '$m min';
    final h = m ~/ 60, r = m % 60;
    return r == 0 ? '$h h' : '$h h $r min';
  }
}

/// Field Ops (16 Oct): order line maths for the order detail screen.
class FoOrderMath {
  FoOrderMath._();

  /// remaining = qty_base − delivered_base (missing → 0; never below 0); null when qty_base is missing.
  static double? remaining(Map l) {
    final q = FoQty.parse(l['qty_base']);
    if (q == null) return null;
    final d = FoQty.parse(l['delivered_base']) ?? 0;
    final r = q - d;
    return r < 0 ? 0 : r;
  }

  /// A fulfilment with cancelled_at set was cancelled (shown struck through).
  static bool isCancelled(Map f) => f['cancelled_at'] != null && '${f['cancelled_at']}'.isNotEmpty;
}
