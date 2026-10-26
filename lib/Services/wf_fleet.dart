// ═════════════════════════════════════════════════════════════════════════════
// WfFleet — Fleet on our server (SERVER_CONTRACT 15 Oct, Fleet §29)
//
// Shown only when /config.features.fleet is true; a 403 MODULE_DISABLED / FEATURE_NOT_ENTITLED
// means "not in your plan" (the hub says so and hides its actions).
//
//   • home()            GET  /fleet/home         licence, vehicle, checkout, poolVehicles, fuelCards,
//                                                checklist{checkout,checkin}, rules, features (kept offline)
//   • checkout(…)       POST /fleet/checkout     odometer photo kind fleet_odometer, damage fleet_damage
//   • checkin(…)        POST /fleet/checkin      → workOrderId when a defect was reported
//   • fuel(…)           POST /fleet/fuel         receipt kind fleet_fuel_receipt → lPer100km
//   • fuelHistory(days) GET  /fleet/fuel?days=   (kept offline per days)
//   • defect(…)         POST /fleet/defects      photos kind fleet_damage → code
//   • trips(day)        GET  /fleet/trips?day=   (kept offline per day)
//
// Writes use the Field Operations queue (one clientRef per draft, replay-safe) with the shared body
// clientRef, at, lat, lng, offline. Photos go first through POST /files with their `kind`.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_field_ops.dart';

/// A form check: [error] blocks saving, [warning] is shown but does not block.
class FleetCheck {
  final String? error, warning;
  const FleetCheck({this.error, this.warning});
  bool get ok => error == null;
}

class WfFleet {
  WfFleet._();

  static const String _base = '/fleet';
  static const String _kHome = 'wf_fleet_home';

  static const int maxDamagePhotos = 10;
  static const int photoMaxBytes = 2 * 1024 * 1024;     // fleet_odometer, fleet_damage
  static const int receiptMaxBytes = 5 * 1024 * 1024;  // fleet_fuel_receipt

  /// /config.features.fleet (menu entries are hidden when false).
  static Future<bool> enabled() async => WfFeatures.on('fleet');

  /// A module / plan 403 → "not in your plan". Coded refusals (POOL_OFF …) are not.
  static bool disabled(Object e) =>
      e is WfApiError && e.status == 403 && const {'MODULE_DISABLED', 'FEATURE_NOT_ENTITLED', 'HTTP_403'}.contains(e.code);

  static Map<String, dynamic> _json(http.Response r) => WfFieldOps.decode(r, module: 'Fleet');

  static bool _isOffline(Object e) => e is SocketException || e is TimeoutException || e is http.ClientException;

  static Map<String, dynamic>? _saved(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null) return null;
    try { return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true}; } catch (_) { return null; }
  }

  /// GET [path], kept under [key]; offline → the saved copy with '_cached': true.
  static Future<Map<String, dynamic>> _read(String path, String key) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get(path));
      await prefs.setString(key, jsonEncode(j));
      return j;
    } on Exception catch (e) {
      if (!_isOffline(e)) rethrow;
      return _saved(prefs, key) ?? (throw const SocketException('offline'));
    }
  }

  // ── reads ────────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> home() => _read('$_base/home', _kHome);

  static Future<Map<String, dynamic>?> cachedHome() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kHome);
    if (raw == null) return null;
    try { return Map<String, dynamic>.from(jsonDecode(raw) as Map); } catch (_) { return null; }
  }

  /// [days] 1..90.
  static Future<Map<String, dynamic>> fuelHistory(int days) {
    final d = days.clamp(1, 90);
    return _read('$_base/fuel?days=$d', 'wf_fleet_fuel_$d');
  }

  /// Pure (26 Oct, stale-data audit): the day shown — today again when the screen opened on an
  /// earlier day that the user did not pick ([picked] false) and the date has changed since.
  static DateTime rollToday(DateTime shown, DateTime now, {required bool picked}) =>
      picked || WfFieldOps.day(shown) == WfFieldOps.day(now) ? shown : now;

  /// [day] yyyy-MM-dd.
  static Future<Map<String, dynamic>> trips(String day) =>
      _read('$_base/trips?day=${Uri.encodeQueryComponent(day)}', 'wf_fleet_trips_$day');

  // ── writes (queued when offline) ─────────────────────────────────────────

  static Future<bool> _offlineNow() async {
    try {
      final c = await Connectivity().checkConnectivity();
      return c.isEmpty || c.every((e) => e == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  /// Shared body: clientRef, at, lat, lng, offline.
  static Future<Map<String, dynamic>> _shared(Map<String, dynamic> body, {required String clientRef, double? lat, double? lng}) async => {
        ...body,
        'clientRef': clientRef,
        'at': WfApi.utcIso(DateTime.now()),
        if (lat != null && lng != null) 'lat': lat,
        if (lat != null && lng != null) 'lng': lng,
        if (await _offlineNow()) 'offline': true,
      };

  /// Damage photos go to a LIST field (`damageFileIds`). Online they are uploaded here first (so
  /// every id is kept); when that fails for the network the whole record is queued with them.
  static Future<FoResult> _submitWithDamage(String kind, String path, Map<String, dynamic> body,
      FoPhoto? odometer, List<FoPhoto> damage, String label) async {
    final ref = '${body['clientRef']}';
    final photos = <(String, String, FoPhoto)>[if (odometer != null) ('fleet_odometer', 'photoFileId', odometer)];
    if (damage.isNotEmpty) {
      try {
        final ids = <String>[];
        for (var i = 0; i < damage.length && i < maxDamagePhotos; i++) {
          final p = damage[i];
          final id = await WfApi.uploadFile(p.bytes, kind: 'fleet_damage', seed: '$ref|d$i|${p.at.microsecondsSinceEpoch}', at: p.at, lat: p.lat, lng: p.lng);
          if (id == null) throw const WfApiError(409, 'STORAGE_FULL', 'Your company’s storage is full. Please tell your HR.');
          ids.add(id);
        }
        body = {...body, 'damageFileIds': ids};
      } on Exception catch (e) {
        if (!_isOffline(e)) rethrow;
        for (final p in damage.take(maxDamagePhotos)) { photos.add(('fleet_damage', 'damageFileIds', p)); }
      }
    }
    return WfFieldOps.submitQueued(kind, path, body, photos, label: label);
  }

  /// POST /fleet/checkout {vehicleId, odometerKm, fuelPct?, photoFileId?, answers?, defects?,
  /// damageFileIds?, purpose?}.
  static Future<FoResult> checkout(Map<String, dynamic> body,
      {required String clientRef, FoPhoto? odometerPhoto, List<FoPhoto> damage = const [], double? lat, double? lng}) async =>
      _submitWithDamage('fleet_checkout', '$_base/checkout', await _shared(body, clientRef: clientRef, lat: lat, lng: lng),
          odometerPhoto, damage, 'Vehicle check-out');

  /// POST /fleet/checkin {checkoutId?, odometerKm, fuelPct?, photoFileId?, answers?, defects?,
  /// damageFileIds?, reportDefect?}.
  static Future<FoResult> checkin(Map<String, dynamic> body,
      {required String clientRef, FoPhoto? odometerPhoto, List<FoPhoto> damage = const [], double? lat, double? lng}) async =>
      _submitWithDamage('fleet_checkin', '$_base/checkin', await _shared(body, clientRef: clientRef, lat: lat, lng: lng),
          odometerPhoto, damage, 'Vehicle check-in');

  /// POST /fleet/fuel {vehicleId?, litres, amount, paidBy, fullTank, odometerKm?, station?,
  /// fuelCardId?, receiptFileId?, note?}.
  static Future<FoResult> fuel(Map<String, dynamic> body,
      {required String clientRef, FoPhoto? receipt, double? lat, double? lng}) async =>
      WfFieldOps.submitQueued('fleet_fuel', '$_base/fuel', await _shared(body, clientRef: clientRef, lat: lat, lng: lng),
          [if (receipt != null) ('fleet_fuel_receipt', 'receiptFileId', receipt)], label: 'Fuel ${body['litres']} L');

  /// POST /fleet/defects {vehicleId?, kind, title, description?, odometerKm?, photoFileIds?}.
  static Future<FoResult> defect(Map<String, dynamic> body,
      {required String clientRef, List<FoPhoto> photos = const [], double? lat, double? lng}) async =>
      WfFieldOps.submitQueued('fleet_defect', '$_base/defects', await _shared(body, clientRef: clientRef, lat: lat, lng: lng),
          [for (final p in photos.take(maxDamagePhotos)) ('fleet_damage', 'photoFileIds', p)], label: 'Defect "${body['title']}"');

  /// A camera photo as JPEG within [maxBytes] (quality, then size, stepped down).
  static Future<Uint8List> compress(Uint8List bytes, {int maxBytes = photoMaxBytes}) async {
    var out = bytes;
    var quality = 80, side = 1600;
    for (var i = 0; i < 6; i++) {
      try {
        out = await FlutterImageCompress.compressWithList(bytes, quality: quality, minWidth: side, minHeight: side, format: CompressFormat.jpeg);
      } catch (_) {
        return bytes;
      }
      if (out.length <= maxBytes) return out;
      quality = (quality - 12).clamp(30, 95);
      side = (side * 0.8).round();
    }
    return out;
  }

  // ── pure helpers ─────────────────────────────────────────────────────────

  static num? number(String? s) => num.tryParse((s ?? '').trim().replaceAll(',', ''));

  static num? toNum(dynamic v) => v is num ? v : num.tryParse('${v ?? ''}');

  /// Odometer: a number ≥ 0. Lower than [currentKm] is a warning only (the server flags it).
  static FleetCheck odometer(String? text, {num? currentKm, bool required = true}) {
    final t = (text ?? '').trim();
    if (t.isEmpty) return required ? const FleetCheck(error: 'Enter the odometer reading') : const FleetCheck();
    final n = number(t);
    if (n == null || n < 0) return const FleetCheck(error: 'Enter a valid number of km');
    if (n > 9999999) return const FleetCheck(error: 'This reading is too high');
    if (currentKm != null && n < currentKm) {
      return FleetCheck(warning: 'Lower than the last reading ($currentKm km) — you can still save');
    }
    return const FleetCheck();
  }

  /// Litres: more than 0, at most 5000.
  static FleetCheck litres(String? text) {
    final n = number(text);
    if ((text ?? '').trim().isEmpty) return const FleetCheck(error: 'Enter the litres');
    if (n == null || n <= 0) return const FleetCheck(error: 'Enter a valid amount of litres');
    if (n > 5000) return const FleetCheck(error: 'At most 5000 litres');
    return const FleetCheck();
  }

  /// Amount paid: a number ≥ 0.
  static FleetCheck amount(String? text) {
    final n = number(text);
    if ((text ?? '').trim().isEmpty) return const FleetCheck(error: 'Enter the amount');
    if (n == null || n < 0) return const FleetCheck(error: 'Enter a valid amount');
    return const FleetCheck();
  }

  /// Defect title: 3..200 characters.
  static FleetCheck title(String? text) {
    final t = (text ?? '').trim();
    if (t.length < 3) return const FleetCheck(error: 'At least 3 characters');
    if (t.length > 200) return const FleetCheck(error: 'At most 200 characters');
    return const FleetCheck();
  }

  /// Server flag → words.
  static String flagText(String flag) => switch (flag) {
        'offline' => 'saved offline',
        'no_photo' || 'no_photo_in' => 'no odometer photo',
        'failed_items' || 'failed_items_in' => 'some checks not OK',
        'checks_missing' => 'some checks not answered',
        'odometer_below' => 'odometer lower than last reading',
        _ => flag.replaceAll('_', ' '),
      };

  /// "Saved — odometer lower than last reading, …" (just [prefix] when there are no flags).
  static String savedMessage(String prefix, dynamic flags) {
    final l = flags is List ? [for (final f in flags) flagText('$f')] : const <String>[];
    return l.isEmpty ? prefix : '$prefix — ${l.join(', ')}';
  }

  /// Ids of [items] with required: true that have no ok/not-ok answer in [answers] (itemId → ok).
  static List<String> missingRequired(List<Map> items, Map<String, bool?> answers) => [
        for (final i in items)
          if (i['required'] == true && answers['${i['id']}'] == null) '${i['id']}',
      ];

  /// Licence state: none | expired | valid. Uses the server's `valid`, else expires_on vs [today].
  static String licenceState(Map? licence, DateTime today) {
    if (licence == null) return 'none';
    if (licence['valid'] == false) return 'expired';
    final e = DateTime.tryParse('${licence['expires_on'] ?? ''}');
    if (e != null && DateTime(e.year, e.month, e.day).isBefore(DateTime(today.year, today.month, today.day))) return 'expired';
    return 'valid';
  }

  /// distance_m → "12.4 km".
  static String km(dynamic meters) {
    final m = toNum(meters) ?? 0;
    return '${(m / 1000).toStringAsFixed(1)} km';
  }

  /// seconds → "1 h 05 min" / "12 min".
  static String duration(dynamic seconds) {
    final s = (toNum(seconds) ?? 0).round();
    final h = s ~/ 3600, m = (s % 3600) ~/ 60;
    return h > 0 ? '$h h ${m.toString().padLeft(2, '0')} min' : '$m min';
  }

  static List<Map<String, dynamic>> list(dynamic v) =>
      v is List ? [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)] : const [];
}
