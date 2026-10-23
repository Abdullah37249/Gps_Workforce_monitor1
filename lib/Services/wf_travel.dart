// ═════════════════════════════════════════════════════════════════════════════
// WfTravel — Start Travel / End Travel (v10.2, D-100, MOBILE_API.md §21.3)
//
// With geo-fencing on (/config.travel.required) leaving the clock-in location without
// Start Travel is a violation. Travel is NOT attendance: it never clocks out or in.
//   • start(reason, destination?, destinationLocationId?)  POST /travel/start
//   • end()                                                POST /travel/end → endLocation
//   • GET /travel and /config.travel.current tell the app what the server has running.
// Offline: start / end are queued (pref `wf_travel_queue`, counted as "not sent yet") with
// their phone time `at` and the same clientRef, sent in order by the heartbeat, the outbox
// (also in the send-only pass after a sign-out) and when the card opens. The banner shows
// the travel at once, even before the server has it.
// Clock-out ends a running travel on the server by itself; markClockedOut() clears it here.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'wf_location_settings.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_queue_lock.dart';
import 'wf_read_cache.dart';
import 'wf_api.dart';
import 'wf_refused.dart';
import 'wf_status.dart';
import 'wf_errors.dart';

/// English / Arabic for the travel screens (the app shows Arabic when the phone runs in Arabic).
// UI (15 Oct): English is the default. Arabic only when the app locale is explicitly Arabic;
// a null/unknown locale (or any non-Arabic phone) always gets English.
String trT(String en, String ar) {
  final code = Get.locale?.languageCode;
  return (code != null && code.toLowerCase() == 'ar') ? ar : en;
}

class WfTravelResult {
  final bool queued;
  final String? endLocation;
  const WfTravelResult({this.queued = false, this.endLocation});
}

class WfTravel {
  WfTravel._();

  static const String _kCurrent = 'wf_travel_current';
  static const String kQueue = 'wf_travel_queue';

  /// The running travel: {clientRef, id?, startedAt (UTC ISO), reason, destination, pending}.
  static final ValueNotifier<Map<String, dynamic>?> current = ValueNotifier<Map<String, dynamic>?>(null);

  /// {required, reasons[], current} from the cached /config.
  static Future<Map<String, dynamic>> config() async {
    final cfg = await WfConfig.cached();
    final t = cfg?['travel'];
    return t is Map ? Map<String, dynamic>.from(t) : const {'required': false, 'reasons': <String>[]};
  }

  /// Locations allocated today (for "destination"), from the cached /config.
  static Future<List<Map<String, dynamic>>> locations() async {
    final cfg = await WfConfig.cached();
    return [for (final l in (cfg?['locations'] as List? ?? const [])) if (l is Map) Map<String, dynamic>.from(l)];
  }

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCurrent);
    current.value = raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  static Future<void> _save(Map<String, dynamic>? v) async {
    final prefs = await SharedPreferences.getInstance();
    v == null ? await prefs.remove(_kCurrent) : await prefs.setString(_kCurrent, jsonEncode(v));
    current.value = v;
    unawaited(WfStatus.refresh());   // v10.3: "Travelling · <reason>" in the notification
  }

  /// What the server has (GET /travel or /config.travel.current) — used when nothing is waiting here.
  static Future<void> applyServer(dynamic cur) async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getStringList(kQueue) ?? const []).isNotEmpty) return;   // ours are not sent yet: they win
    if (cur is Map && cur['id'] != null) {
      // Audit 2 (16 Oct): camelCase (clientRef, startedAt, destinationLocationId) or the old snake_case
      await _save({'id': cur['id'], 'clientRef': cur['clientRef'] ?? cur['client_ref'] ?? current.value?['clientRef'],
        'startedAt': cur['startedAt'] ?? cur['started_at'], 'reason': cur['reason'],
        'destination': cur['destination'] ?? cur['destination_location'],
        if ((cur['destinationLocationId'] ?? cur['destination_location_id']) != null)
          'destinationLocationId': cur['destinationLocationId'] ?? cur['destination_location_id'],
        'pending': false});
    } else if (current.value != null && current.value!['pending'] != true) {
      await _save(null);
    }
  }

  /// Audit (15 Oct): true when the last refresh() could not reach the server,
  /// so the shown travel status may be stale.
  static bool lastRefreshFailed = false;

  static Future<void> refresh() async {
    try {
      final r = await WfApi.get('/travel');
      if (r.statusCode == 200 && WfReadCache.cachedAtOf(r) != null) {
        // Audit 23 Oct (F10-01): an old kept copy (offline) is not the server's state now
        lastRefreshFailed = true;
      } else if (r.statusCode == 200) {
        await applyServer(r.body.isEmpty ? null : jsonDecode(r.body));
        lastRefreshFailed = false;
      } else {
        lastRefreshFailed = true;
      }
    } catch (e) {
      lastRefreshFailed = true;
      debugPrint('⚠️ [WfTravel] refresh: $e');
    }
  }

  static Future<Position?> _fix() async {
    try {
      return await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(timeLimit: const Duration(seconds: 15)));
    } catch (_) {
      return Geolocator.getLastKnownPosition();
    }
  }

  static Future<WfTravelResult> start({required String reason, String? destination, String? destinationLocationId}) async {
    final pos = await _fix();
    final body = {
      'clientRef': WfApi.newRef(), 'at': WfApi.utcIso(DateTime.now()), 'lat': pos?.latitude, 'lng': pos?.longitude, 'reason': reason,
      'destination': (destination ?? '').trim().isEmpty ? null : destination!.trim(), 'destinationLocationId': destinationLocationId,
    };
    final local = {'clientRef': body['clientRef'], 'startedAt': body['at'], 'reason': reason, 'destination': body['destination'], 'pending': true};
    try {
      final r = await WfApi.post('/travel/start', body);
      final j = _json(r);
      await _save({...local, 'id': j['id'], 'pending': false});
      return const WfTravelResult();
    } on SocketException {
      await _enqueue('/travel/start', body);
      await _save(local);
      return const WfTravelResult(queued: true);
    } on TimeoutException {
      await _enqueue('/travel/start', body);
      await _save(local);
      return const WfTravelResult(queued: true);
    }
  }

  static Future<WfTravelResult> end() async {
    final pos = await _fix();
    final body = {'clientRef': WfApi.newRef(), 'at': WfApi.utcIso(DateTime.now()), 'lat': pos?.latitude, 'lng': pos?.longitude};
    final prefs = await SharedPreferences.getInstance();
    final waiting = prefs.getStringList(kQueue) ?? const [];
    if (waiting.isNotEmpty) {
      // the start is not on the server yet: the end waits behind it
      await _enqueue('/travel/end', body);
      await _save(null);
      return const WfTravelResult(queued: true);
    }
    try {
      final r = await WfApi.post('/travel/end', body);
      if (r.statusCode == 409 && WfApi.errorCode(r) == 'NO_TRAVEL') {
        await _save(null);
        return const WfTravelResult();
      }
      final j = _json(r);
      await _save(null);
      return WfTravelResult(endLocation: j['endLocation']?.toString());
    } on SocketException {
      await _enqueue('/travel/end', body);
      await _save(null);
      return const WfTravelResult(queued: true);
    } on TimeoutException {
      await _enqueue('/travel/end', body);
      await _save(null);
      return const WfTravelResult(queued: true);
    }
  }

  /// Clock-out (every path, markClockedOut): the server ends the travel by itself.
  static Future<void> endLocally() => _save(null);

  static Map<String, dynamic> _json(http.Response r) {
    dynamic j;
    try { j = r.body.isEmpty ? {} : jsonDecode(r.body); } catch (_) { j = {}; }
    if (r.statusCode >= 200 && r.statusCode < 300) return j is Map ? Map<String, dynamic>.from(j) : {};
    throw WfApiError(r.statusCode, j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}',
        j is Map && j['message'] != null ? '${j['message']}' : trT('Something went wrong. Please try again.', 'حدث خطأ. يرجى المحاولة مرة أخرى.'), fromServer: true, referenceId: WfErrors.referenceIn(j));
  }

  static Future<void> _enqueue(String path, Map<String, dynamic> body) async {
    await WfQueueLock.append(kQueue, jsonEncode({'path': path, 'body': body}));   // sync audit (20 Oct, risk 1)
  }

  static bool _syncing = false;

  /// Sends queued starts / ends in order. Stops at the first network problem.
  static Future<void> syncQueue() async {
    if (_syncing) return;
    _syncing = true;
    try {
      while (true) {
        final l = await WfQueueLock.read(kQueue);
        if (l.isEmpty) break;
        final Map<String, dynamic> item;
        try {
          item = Map<String, dynamic>.from(jsonDecode(l.first) as Map);
          if (item['path'] is! String || item['body'] is! Map) throw const FormatException();
        } catch (_) {
          // sync audit (20 Oct, risk 4): a damaged item no longer blocks every travel after it
          await WfRefused.add(stream: 'Travel', what: 'A travel record', message: 'Damaged on the phone');
          await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, l.first));
          continue;
        }
        final r = await WfApi.post('${item['path']}', item['body']);
        // v10.10 (audit week 1): a module switched off / consent not yet accepted keeps it too
        if (WfApi.isHold(r.statusCode, WfApi.codeOf(r.body))) break;   // later
        if (r.statusCode >= 400) {
          await WfRefused.add(stream: 'Travel', what: item['path'] == '/travel/start' ? 'Travel start' : 'Travel end',
              status: r.statusCode, code: WfApi.codeOf(r.body), message: WfApi.messageOf(r.body));
        }
        // 2xx, or refused for good (NOT_CLOCKED_IN, TRAVEL_OPEN, NO_TRAVEL, AFTER_SIGN_OUT …): leaves the queue
        if (r.statusCode >= 200 && r.statusCode < 300 && item['path'] == '/travel/start' && current.value?['clientRef'] == (item['body'] as Map)['clientRef']) {
          try { await _save({...current.value!, 'id': (jsonDecode(r.body) as Map)['id'], 'pending': false}); } catch (_) {}
        }
        // audit (20 Oct): only the item just sent leaves (two runs at once removed an unsent one)
        await WfQueueLock.edit(kQueue, (now) => WfApi.afterSent(now, l.first));
      }
    } on SocketException {
      // offline: stays queued
    } catch (e) {
      debugPrint('⚠️ [TRAVEL] queue: $e');
    } finally {
      _syncing = false;
    }
  }
}
