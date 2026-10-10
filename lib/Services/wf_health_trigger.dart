// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P3): when the Device Health Check screen opens by itself.
//
// It opens once, and only when something needs attention, after:
//   • the first sign-in (nothing stored yet),
//   • an app update (the build number changed),
//   • an OS update (SDK_INT or the release changed),
//   • a permission change (location or notification permission differs from the stored value).
// Never while a dialog (clock-in etc.) is on screen: the caller then waits and asks again.
//
// Pure part (tested in test/v1012_p3_health_screen_test.dart): healthAutoReason(),
// shouldAutoShowHealth(), DeviceStamp.toJson/fromJson.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the phone looked like the last time the auto check ran. null field = could not be read.
class DeviceStamp {
  final String? build;
  final int? sdk;
  final String? release;
  final String? location;      // 'always' | 'whileInUse' | 'denied' | 'deniedForever'
  final bool? notifications;
  const DeviceStamp({this.build, this.sdk, this.release, this.location, this.notifications});

  Map<String, dynamic> toJson() =>
      {'build': build, 'sdk': sdk, 'release': release, 'location': location, 'notifications': notifications};

  static DeviceStamp? fromJson(String? raw) {
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw) as Map;
      return DeviceStamp(
        build: m['build'] as String?,
        sdk: (m['sdk'] as num?)?.toInt(),
        release: m['release'] as String?,
        location: m['location'] as String?,
        notifications: m['notifications'] as bool?,
      );
    } catch (_) {
      return null;
    }
  }
}

enum HealthAutoReason { firstSignIn, appUpdate, osUpdate, permissionChange }

/// A value that could not be read (null on either side) never counts as a change.
bool _changed<T>(T? a, T? b) => a != null && b != null && a != b;

/// v10.12 (P3): why the screen should be considered now, or null for no reason.
HealthAutoReason? healthAutoReason(DeviceStamp? last, DeviceStamp now) {
  if (last == null) return HealthAutoReason.firstSignIn;
  if (_changed(last.build, now.build)) return HealthAutoReason.appUpdate;
  if (_changed(last.sdk, now.sdk) || _changed(last.release, now.release)) return HealthAutoReason.osUpdate;
  if (_changed(last.location, now.location) || _changed(last.notifications, now.notifications)) {
    return HealthAutoReason.permissionChange;
  }
  return null;
}

enum HealthAutoAction {
  /// nothing to do; keep the stored stamp
  none,
  /// a reason, but all is well: store the new stamp, do not show
  record,
  /// show the screen now, then store the new stamp
  show,
  /// a dialog is on screen: ask again later, store nothing
  wait,
}

/// v10.12 (P3): the whole decision. [needsAttention] = number of checks that are not ok.
HealthAutoAction shouldAutoShowHealth({
  required HealthAutoReason? reason,
  required int needsAttention,
  required bool busy,
}) {
  if (reason == null) return HealthAutoAction.none;
  if (needsAttention <= 0) return HealthAutoAction.record;
  return busy ? HealthAutoAction.wait : HealthAutoAction.show;
}

class WfHealthTrigger {
  WfHealthTrigger._();
  static const String kStamp = 'wf_health_stamp';

  static Future<DeviceStamp> current() async {
    String? build, release;
    int? sdk;
    String? loc;
    bool? notif;
    try { build = (await PackageInfo.fromPlatform()).buildNumber; } catch (_) {}
    try {
      if (Platform.isAndroid) {
        final a = await DeviceInfoPlugin().androidInfo;
        sdk = a.version.sdkInt;
        release = a.version.release;
      } else if (Platform.isIOS) {
        release = (await DeviceInfoPlugin().iosInfo).systemVersion;
      }
    } catch (_) {}
    try { loc = (await geo.Geolocator.checkPermission()).name; } catch (_) {}
    try { notif = (await Permission.notification.status).isGranted; } catch (_) {}
    return DeviceStamp(build: build, sdk: sdk, release: release, location: loc, notifications: notif);
  }

  static Future<DeviceStamp?> stored() async {
    try { return DeviceStamp.fromJson((await SharedPreferences.getInstance()).getString(kStamp)); } catch (_) { return null; }
  }

  static Future<void> store(DeviceStamp s) async {
    try { await (await SharedPreferences.getInstance()).setString(kStamp, jsonEncode(s.toJson())); } catch (_) {}
  }

  /// Sign-out: the next sign-in counts as a first sign-in again.
  static Future<void> clear() async {
    try { await (await SharedPreferences.getInstance()).remove(kStamp); } catch (_) {}
  }
}
