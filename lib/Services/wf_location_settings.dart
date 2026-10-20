// ═══════════════════════════════════════════════════════════════════════════
// wf_location_settings.dart — device audit 20 Oct (Infinix X663, Android 12).
//
// With Wi-Fi turned off on a phone whose "Wi-Fi scanning" is also off, geolocator's fused client
// runs Google's location-settings check on EVERY request and, while the app has an activity,
// opens Google's "Location Accuracy — turn on Wi-Fi scanning" prompt (startResolutionForResult).
// The prompt came back every tick (also over the home screen), and while it was open the request
// never returned: every tracker point was saved "weak" with no position, and a clock-in fix
// would ask every 3 s.
//
// Without a Wi-Fi connection the fused provider gains nothing from Wi-Fi anyway, so then the
// request goes straight to Android's LocationManager — no settings check, no prompt.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

class WfLocationSettings {
  WfLocationSettings._();

  /// True when the request must skip the fused client (Android, no Wi-Fi connection).
  @visibleForTesting
  static bool useLocationManager({required bool android, required List<ConnectivityResult> net}) =>
      android && !net.contains(ConnectivityResult.wifi);

  /// The settings for one request / stream.
  static Future<LocationSettings> get({
    LocationAccuracy accuracy = LocationAccuracy.high,
    int distanceFilter = 0,
    Duration? timeLimit,
  }) async {
    var direct = false;
    try {
      direct = useLocationManager(android: Platform.isAndroid, net: await Connectivity().checkConnectivity());
    } catch (_) {}
    if (!direct) return LocationSettings(accuracy: accuracy, distanceFilter: distanceFilter, timeLimit: timeLimit);
    return AndroidSettings(
        accuracy: accuracy, distanceFilter: distanceFilter, timeLimit: timeLimit, forceLocationManager: true);
  }
}
