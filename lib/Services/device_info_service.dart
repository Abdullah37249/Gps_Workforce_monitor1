// v7 (owner 2026-09-30): device identity and details go ONLY to our server.
//
//   • Sign-in sends them in `device` (WfAuth._deviceBlock → identity()).
//   • POST /mobile/device sends them again at app start, at most once a day,
//     and whenever something changed (Android version, app build, storage …).
//
// deviceId = the Android ID (Settings.Secure.ANDROID_ID, read natively). The
// server authorizes phones by it: the same phone signs in again after a
// sign-out or a reinstall; another phone waits until the administrator
// authorizes it.

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_auth.dart';

class DeviceInfoService {
  static const String _lastSyncKey = 'flutter.device_info_last_sync';
  static const String _lastHashKey = 'flutter.device_info_last_hash';

  static const MethodChannel _storageChannel = MethodChannel('metaxperts/storage_info');

  static String? _androidIdCache;
  static const String _kAndroidId = 'wf_android_id';

  /// The Android ID of this phone (null when it cannot be read).
  static Future<String?> androidId() async {
    if (_androidIdCache != null) return _androidIdCache;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // iPhone: identifierForVendor stands in for the Android ID.
      try {
        final v = (await DeviceInfoPlugin().iosInfo.timeout(const Duration(seconds: 3))).identifierForVendor;
        if (v != null && v.trim().length >= 4) _androidIdCache = v.trim();
      } catch (e) {
        debugPrint('[DeviceInfo] identifierForVendor not available: $e');
      }
      return _androidIdCache;
    }
    // Run 2 (F39): the channel lives on the screen's engine only; the background engine got
    // MissingPluginException every time. The id is kept in prefs once read and used from there.
    SharedPreferences? prefs;
    try { prefs = await SharedPreferences.getInstance(); } catch (_) {}
    try {
      final id = await _storageChannel.invokeMethod<String>('getAndroidId').timeout(const Duration(seconds: 3));
      if (id != null && id.trim().length >= 4) {
        _androidIdCache = id.trim();
        await prefs?.setString(_kAndroidId, _androidIdCache!);
      }
    } on MissingPluginException {
      final saved = prefs?.getString(_kAndroidId);
      if (saved != null && saved.isNotEmpty) _androidIdCache = saved;
    } catch (e) {
      debugPrint('[DeviceInfo] Android ID not available: $e');
    }
    return _androidIdCache;
  }

  /// Storage + RAM from the native side (StorageStatsManager / ActivityManager).
  static Future<Map<String, Object>> _hardware() async {
    try {
      final Map<dynamic, dynamic>? r = await _storageChannel.invokeMethod<Map>('getStorageInfo').timeout(const Duration(seconds: 5));
      if (r == null) return {};
      String gb(dynamic v) => (v is num ? v.toDouble() : 0.0).toStringAsFixed(2);
      return {
        'total_storage_gb': gb(r['total_gb']),
        'free_storage_gb': gb(r['free_gb']),
        'used_storage_gb': gb(r['used_gb']),
        'total_ram_gb': gb(r['total_ram_gb']),
        'free_ram_gb': gb(r['free_ram_gb']),
      };
    } catch (e) {
      debugPrint('[DeviceInfo] storage / RAM not available: $e');
      return {};
    }
  }

  /// Pure: the `os` value the server gets ('ios' on iPhone, else 'android').
  static String osName({required bool ios}) => ios ? 'ios' : 'android';

  /// Pure: the iPhone's identity fields. deviceId = identifierForVendor (same
  /// phone after a reinstall while another app of ours stays); no SDK level on iOS.
  static Map<String, dynamic> iosFields({
    required String model, required String osVersion, required bool isPhysicalDevice,
    String? identifierForVendor,
  }) => {
        'model': model,
        'brand': 'Apple',
        'manufacturer': 'Apple',
        'osVersion': osVersion,
        'sdkInt': null,
        'androidSdk': null,
        if (identifierForVendor != null && identifierForVendor.trim().length >= 4) 'deviceId': identifierForVendor.trim(),
      };

  static String _cut(Object? v, [int n = 300]) {
    final s = (v ?? '').toString();
    return s.length > n ? s.substring(0, n) : s;
  }

  /// Everything the server keeps about this phone (Mobile API §4.2 `device`,
  /// POST /device). `details` holds at most 60 plain values.
  static Future<Map<String, dynamic>> identity() async {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final out = <String, dynamic>{'os': osName(ios: ios)};
    try {
      final info = await PackageInfo.fromPlatform();
      out['appVersion'] = info.version;
      out['appBuild'] = int.tryParse(info.buildNumber) ?? 0;
    } catch (_) {}
    final details = <String, Object>{};
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final a = await DeviceInfoPlugin().androidInfo.timeout(const Duration(seconds: 5));
        out['model'] = a.model;
        out['brand'] = a.brand;
        out['manufacturer'] = a.manufacturer;
        out['osVersion'] = a.version.release;
        out['sdkInt'] = a.version.sdkInt;
        details.addAll({
          'device': _cut(a.device), 'product': _cut(a.product), 'hardware': _cut(a.hardware), 'board': _cut(a.board),
          'build_id': _cut(a.id), 'security_patch': _cut(a.version.securityPatch), 'is_physical_device': a.isPhysicalDevice,
          'abis': _cut(a.supportedAbis.join(',')), 'fingerprint': _cut(a.fingerprint),
        });
      } else if (ios) {
        final i = await DeviceInfoPlugin().iosInfo.timeout(const Duration(seconds: 5));
        final f = iosFields(
            model: i.utsname.machine, osVersion: i.systemVersion, isPhysicalDevice: i.isPhysicalDevice,
            identifierForVendor: i.identifierForVendor);
        out.addAll(f);
        details['is_physical_device'] = i.isPhysicalDevice;
      }
    } catch (e) {
      debugPrint('[DeviceInfo] device_info_plus: $e');
    }
    if (!out.containsKey('deviceId')) {
      final id = await androidId();
      if (id != null) out['deviceId'] = id;
    }
    details.addAll(await _hardware());
    try {
      final v = ui.PlatformDispatcher.instance.views.first;
      details['screen'] = '${v.physicalSize.width.toInt()}x${v.physicalSize.height.toInt()}';
      details['screen_density'] = double.parse(v.devicePixelRatio.toStringAsFixed(2));
    } catch (_) {}
    try {
      details['locale'] = ui.PlatformDispatcher.instance.locale.toLanguageTag();
    } catch (_) {}
    out['details'] = details;
    return out;
  }

  /// App start: sends the details to our server at most once a day, or at once
  /// when something changed. Silent when offline or signed out.
  static Future<void> syncDeviceInfoIfNeeded({bool force = false}) async {
    try {
      if (await WfAuth.token() == null) return;
      final c = await Connectivity().checkConnectivity();
      if (c.contains(ConnectivityResult.none) && c.length == 1) return;
      final id = await identity();
      // storage / RAM change all the time: they do not count as "changed"
      final stableDetails = Map<String, dynamic>.from(id['details'] as Map)
        ..removeWhere((k, _) => k.startsWith('free_') || k.startsWith('used_'));
      final stable = Map<String, dynamic>.from(id);
      stable['details'] = stableDetails;
      final hash = jsonEncode(stable);   // what was last sent (without the changing storage / RAM values)
      final prefs = await SharedPreferences.getInstance();
      final last = DateTime.tryParse(prefs.getString(_lastSyncKey) ?? '');
      final changed = prefs.getString(_lastHashKey) != hash;
      if (!force && !changed && last != null && DateTime.now().difference(last).inHours < 24) return;
      // v10.12 (P1 send): checks[] go to POST /device/health instead (WfHealth.sendIfDue, reliabilityV1)
      final r = await WfApi.post('/device', id).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        await prefs.setString(_lastSyncKey, DateTime.now().toIso8601String());
        await prefs.setString(_lastHashKey, hash);
        debugPrint('[DeviceInfo] ✅ sent to our server');
      } else {
        debugPrint('[DeviceInfo] ❌ ${r.statusCode} ${r.body}');
      }
    } catch (e) {
      debugPrint('[DeviceInfo] syncDeviceInfoIfNeeded: $e');
    }
  }
}
