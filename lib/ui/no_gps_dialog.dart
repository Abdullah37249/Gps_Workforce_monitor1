// Owner (30 Oct, Infinix offline test): indoors without internet the phone finds no GPS signal —
// the clock-in check failed with only a red row, and a clock-out was saved at "0.000000, 0.000000".
// One popup tells the employee what to do: move to an open area / near a window, then try again.
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import '../Services/wf_net_monitor.dart' show netOnline;
import 'app_ui.dart';
import 'owned_dialog.dart';

class NoGpsDialog {
  NoGpsDialog._();

  static const String title = 'No GPS signal';

  /// Pure: the popup's text. Offline the phone has no internet help to find its position, so it
  /// needs a clear view of the sky.
  static String message({required bool clockOut, required bool offline}) {
    final what = clockOut ? 'clock-out' : 'clock-in';
    final why = offline
        ? 'Your phone cannot find a GPS signal here. Without internet it needs a clear view of the sky.'
        : 'Your phone cannot find a GPS signal here.';
    final ask = 'Move outside or near a window, wait a few seconds, then try again.';
    return clockOut
        ? '$why\n\n$ask\n\nIf you clock out now, your $what is saved without your location.'
        : '$why\n\n$ask Your $what needs your location.';
  }

  // 30 Oct (iPhone): the iPhone has no native network monitor — the OS connectivity answer decides
  static Future<bool> _offline() async {
    var os = true;
    try {
      final r = await Connectivity().checkConnectivity();
      os = r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);
    } catch (_) {}
    return !netOnline(os);
  }

  /// Clock-in: the check failed for want of a fix — one OK; the check sheet keeps "Re-check".
  static Future<void> showForClockIn(BuildContext context) async {
    final offline = await _offline();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AppDialog(
        icon: Icons.gps_off_rounded,
        tone: ChipTone.warning,
        title: title,
        message: message(clockOut: false, offline: offline),
        actions: [AppButton(label: 'OK', height: 48, onPressed: () => closeOwnRoute<void>(d))],
      ),
    );
  }

  /// Clock-out: 'retry', 'without' (clock out without the location) or null (cancel).
  /// A clock-out is never blocked (§7.2) — the employee can always go on without the location.
  static Future<String?> askForClockOut(BuildContext context) async {
    final offline = await _offline();
    if (!context.mounted) return null;
    return showDialog<String>(
      context: context,
      builder: (d) => AppDialog(
        icon: Icons.gps_off_rounded,
        tone: ChipTone.warning,
        title: title,
        message: message(clockOut: true, offline: offline),
        actions: [
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AppButton(label: 'Try again', icon: Icons.gps_fixed_rounded, height: 48,
                onPressed: () => Navigator.pop(d, 'retry')),
            const SizedBox(height: 10),
            AppButton(label: 'Clock out without location', kind: AppButtonKind.secondary, height: 48,
                onPressed: () => Navigator.pop(d, 'without')),
            const SizedBox(height: 10),
            AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 48,
                onPressed: () => Navigator.pop(d)),
          ]),
        ],
      ),
    );
  }
}
