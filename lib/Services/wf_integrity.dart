// ═════════════════════════════════════════════════════════════════════════════
// WfIntegrity — phone tests for clock-in / clock-out `checks` (Contract, 15 Oct).
// root / emulator / clone come from the native WfIntegrity.kt (best-effort). Nothing here
// blocks the employee: the server judges, the phone only reports. ROOT / EMULATOR / CLONE
// are sent as state events only when they change (like DEV_OPTIONS).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'wf_api.dart';

class WfIntegrity {
  WfIntegrity._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/net_monitor');

  static Map<String, dynamic>? _cache;
  static DateTime? _cachedAt;

  /// The native answer {root, emulator, clone, androidSdk, signatureOk, installer, *Signals}; null off Android / on error.
  /// Cached 5 minutes (the tests read files and package lists).
  static Future<Map<String, dynamic>?> read() async {
    if (Platform.isIOS) return _readIos();
    if (!Platform.isAndroid) return null;
    final at = _cachedAt;
    if (_cache != null && at != null && DateTime.now().difference(at) < const Duration(minutes: 5)) return _cache;
    try {
      final r = await _ch.invokeMethod<dynamic>('integrity').timeout(const Duration(seconds: 3));
      if (r is Map) {
        _cache = Map<String, dynamic>.from(r);
        _cachedAt = DateTime.now();
      }
    } catch (e) {
      debugPrint('⚠️ [INTEGRITY] $e');
    }
    return _cache;
  }

  static const List<String> _jailbreakPaths = [
    '/Applications/Cydia.app', '/Applications/Sileo.app', '/var/jb', '/bin/bash',
    '/usr/sbin/sshd', '/etc/apt', '/private/var/lib/apt/', '/Library/MobileSubstrate/MobileSubstrate.dylib',
  ];

  /// iPhone: cheap jailbreak file test (root) and simulator (emulator). Clone is not sent.
  static Future<Map<String, dynamic>?> _readIos() async {
    final at = _cachedAt;
    if (_cache != null && at != null && DateTime.now().difference(at) < const Duration(minutes: 5)) return _cache;
    try {
      final info = await DeviceInfoPlugin().iosInfo.timeout(const Duration(seconds: 3));
      final found = <String>[];
      for (final p in _jailbreakPaths) {
        try {
          if (FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound) found.add(p);
        } catch (_) {}
      }
      _cache = iosAnswer(isPhysicalDevice: info.isPhysicalDevice, jailbreakSignals: found);
      _cachedAt = DateTime.now();
    } catch (e) {
      debugPrint('⚠️ [INTEGRITY] ios: $e');
    }
    return _cache;
  }

  /// Pure: the iPhone's answer in the native shape (no clone, no androidSdk).
  static Map<String, dynamic> iosAnswer({required bool isPhysicalDevice, required List<String> jailbreakSignals}) => {
        'root': jailbreakSignals.isNotEmpty,
        'rootSignals': jailbreakSignals,
        'emulator': !isPhysicalDevice,
        'emulatorSignals': isPhysicalDevice ? const <String>[] : const ['simulator'],
      };

  /// Pure: the contract's `checks` fields from the native answer and the punch's own fix.
  /// Only known tests are sent (the server judges only what it gets).
  static Map<String, dynamic> checksBody(Map<String, dynamic>? n, {bool? mock, int? satellites, double? accuracyM}) => {
        if (n?['root'] is bool) 'root': n!['root'],
        if (n?['emulator'] is bool) 'emulator': n!['emulator'],
        if (n?['clone'] is bool) 'clone': n!['clone'],
        if (n?['androidSdk'] is int) 'androidSdk': n!['androidSdk'],
        // D-173 (§7.1): own release signature and the installing app; null = not known, left out
        if (n?['signatureOk'] is bool) 'signatureOk': n!['signatureOk'],
        if (n?['installer'] is String && (n!['installer'] as String).isNotEmpty) 'installer': n['installer'],
        if (mock != null) 'mock': mock,
        if (satellites != null && satellites >= 0) 'satellites': satellites,
        if (accuracyM != null && accuracyM > 0) 'accuracyM': accuracyM,
      };

  /// Pure: the ROOT / EMULATOR / CLONE state bodies ({detected, signals}) of a native answer.
  static Map<String, Map<String, dynamic>> stateBodies(Map<String, dynamic> n) => {
        for (final e in const {'ROOT': 'root', 'EMULATOR': 'emulator', 'CLONE': 'clone'}.entries)
          if (n[e.value] is bool)
            e.key: {
              'detected': n[e.value],
              'signals': [for (final s in (n['${e.value}Signals'] as List? ?? const [])) '$s'],
            },
      };

  /// Sends ROOT / EMULATOR / CLONE when changed (WfApi keeps the last state sent). Never throws.
  static Future<void> reportChanges() async {
    try {
      final n = await read();
      if (n == null) return;
      for (final e in stateBodies(n).entries) {
        await WfApi.eventPostQueued(e.key, e.value);
      }
    } catch (e) {
      debugPrint('⚠️ [INTEGRITY] report: $e');
    }
  }
}
