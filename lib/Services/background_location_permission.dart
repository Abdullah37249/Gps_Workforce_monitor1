// ═════════════════════════════════════════════════════════════════════════════
// v9.5: "Allow all the time" location — asked ONLY when the company uses tracking
// (/config.features.tracking), after a clear explanation. Android itself later shows
// "Review app with background location access" for any app that holds this permission;
// apps cannot suppress that reminder. The app records locations only while clocked in
// (or on a break) — never in the background otherwise.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'wf_permission_request.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import 'wf_api.dart';

import '../ui/app_ui.dart';
bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;

/// What to choose for location "all the time", in the phone's own words.
String bgChoiceText() => _ios
    ? 'choose "Change to Always Allow" when the iPhone asks (or "Always" in Settings › Location)'
    : 'choose "Allow all the time" on the next screen';

class BackgroundLocationPermission {
  BackgroundLocationPermission._();

  static bool _askedThisRun = false;

  /// Does the company use tracking? (from /config; false until the first /config after sign-in)
  static Future<bool> needed() => WfFeatures.on('tracking');

  /// Explains, then asks for "Allow all the time". Returns true when granted (or not needed).
  static Future<bool> ensure({bool force = false}) async {
    if (!await needed()) return true;
    if (await Permission.locationAlways.isGranted) return true;
    if (_askedThisRun && !force) return false;
    _askedThisRun = true;
    final go = await Get.dialog<bool>(AlertDialog(
      title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconTile(icon: Icons.location_on_rounded, size: 56),
        SizedBox(height: 12),
        Text('Location while you are on duty'),
      ]),
      // owner (19 Oct): longer notice — scrolls on a small phone / large text instead of overflowing
      // iPhone test (30 Oct): the iPhone's own words ("Change to Always Allow"), no Android reminder
      // line — App Review refuses an iPhone app that talks about Android
      content: SingleChildScrollView(child: Text(
        'Your company tracks visits and routes while you are clocked in. To keep recording when the '
        'screen is off, ${bgChoiceText()}.\n\n'
        '• Locations are recorded ONLY between Clock in and Clock out (and on breaks).\n'
        // owner (19 Oct, MASVS privacy): what really runs, on and off shift and after sign-out
        '• While clocked in, the app also notes battery level, network changes, phone '
        'settings changes, and when the screen turns on or off.\n'
        '• When you are clocked out, your location is not recorded. The app only notes changes to '
        'the phone\'s date, time, time zone and location access.\n'
        '• After you sign out, nothing new is recorded. Records not yet sent are still sent.'
        '${_ios ? '' : '\n• Android may later show "Review app with background location access" — that is a normal '
            'Android reminder for every app with this permission.'}',
      )),
      actions: [
        Row(children: [
          Expanded(child: AppButton(label: 'Not now', kind: AppButtonKind.secondary, height: 48, onPressed: () => Get.back(result: false))),
          const SizedBox(width: 10),
          Expanded(child: AppButton(label: 'Continue', height: 48, onPressed: () => Get.back(result: true))),
        ]),
      ],
    ));
    if (go != true) return false;
    if (!(await Permission.location.requestOnce()).isGranted) return false;
    final s = await Permission.locationAlways.requestOnce();
    if (s.isPermanentlyDenied) await openAppSettings();
    return s.isGranted;
  }
}
