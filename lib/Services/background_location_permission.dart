// ═════════════════════════════════════════════════════════════════════════════
// v9.5: "Allow all the time" location — asked ONLY when the company uses tracking
// (/config.features.tracking), after a clear explanation. Android itself later shows
// "Review app with background location access" for any app that holds this permission;
// apps cannot suppress that reminder. The app records locations only while clocked in
// (or on a break) — never in the background otherwise.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import 'wf_api.dart';

import '../ui/app_ui.dart';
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
      content: const Text(
        'Your company tracks visits and routes while you are clocked in. To keep recording when the '
        'screen is off, choose "Allow all the time" on the next screen.\n\n'
        '• Locations are recorded ONLY between Clock in and Clock out (and on breaks).\n'
        // Phase 0 (17 Oct audit H3): what really runs — the notice said "nothing runs"
        '• When you are clocked out, your location is not recorded. While you are signed in, the app '
        'still sends records waiting on this phone and notes changes to the phone\'s date, time and '
        'permissions. After you sign out, nothing runs.\n'
        '• Android may later show "Review app with background location access" — that is a normal '
        'Android reminder for every app with this permission.',
      ),
      actions: [
        Row(children: [
          Expanded(child: AppButton(label: 'Not now', kind: AppButtonKind.secondary, height: 48, onPressed: () => Get.back(result: false))),
          const SizedBox(width: 10),
          Expanded(child: AppButton(label: 'Continue', height: 48, onPressed: () => Get.back(result: true))),
        ]),
      ],
    ));
    if (go != true) return false;
    if (!(await Permission.location.request()).isGranted) return false;
    final s = await Permission.locationAlways.request();
    if (s.isPermanentlyDenied) await openAppSettings();
    return s.isGranted;
  }
}
