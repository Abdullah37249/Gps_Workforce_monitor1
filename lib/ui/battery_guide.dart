// owner (20 Oct): battery-optimisation guide. At the first clock-in, and later whenever the
// restriction is found again, a phone that is battery-optimised or background-restricted gets a
// friendly sheet: allow the app to run in the background, a button to the right settings
// screen, and the brand's own steps (KeepRunningSection: Infinix / Tecno / itel, Xiaomi,
// Samsung, Oppo / Vivo / Realme … picked by Build.MANUFACTURER). Shown at most once a week
// while still restricted. It never blocks clock-in: it opens after the clock-in is done and
// only when nothing else is on top.
import 'dart:io';
import '../Services/wf_permission_request.dart';

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../Services/wf_diagnostics.dart';
import 'app_ui.dart';
import 'keep_running_guide.dart';

const String prefBatteryGuideShownAt = 'wf_battery_guide_shown_at';

class BatteryGuide {
  BatteryGuide._();

  static const Duration every = Duration(days: 7);
  static const String message =
      'To record your attendance correctly, allow GPS WorkForce Monitor to run in the background.';

  /// Pure: show the guide now? Only while restricted, and at most once per [every].
  static bool shouldShow({required bool restricted, DateTime? lastShown, required DateTime now}) =>
      restricted && (lastShown == null || now.difference(lastShown) >= every);

  static bool _open = false;

  /// Checks the phone and shows the guide when due. [busy] = something else is on top (a
  /// dialog, another screen): then it waits a little, else it tries again next time. Never throws.
  static Future<void> maybeShow(BuildContext context, {required bool Function() busy}) async {
    if (!Platform.isAndroid || _open) return;
    try {
      final optimised = await WfDiagnostics.batteryOptimised();
      final bg = await WfDiagnostics.backgroundRestricted();
      final prefs = await SharedPreferences.getInstance();
      final last = DateTime.tryParse(prefs.getString(prefBatteryGuideShownAt) ?? '');
      if (!shouldShow(restricted: optimised == true || bg == true, lastShown: last, now: DateTime.now())) return;
      for (var i = 0; i < 6 && busy(); i++) {
        await Future.delayed(const Duration(seconds: 10));
      }
      if (!context.mounted || busy() || _open) return;
      await prefs.setString(prefBatteryGuideShownAt, DateTime.now().toIso8601String());
      if (!context.mounted) return;
      _open = true;
      try {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: AppColors.surface,
          builder: (ctx) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: BatteryGuideBody(backgroundRestricted: bg == true, close: () => Navigator.of(ctx).maybePop()),
            ),
          ),
        );
      } finally {
        _open = false;
      }
    } catch (_) {}
  }

  /// "Allow": the system's "Stop optimising battery usage?" question
  /// (ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS); when background use is restricted, or the
  /// question cannot be shown, the app's own App info page.
  static Future<void> openSettings({required bool backgroundRestricted}) async {
    if (!backgroundRestricted) {
      try {
        final st = await Permission.ignoreBatteryOptimizations.requestOnce();
        if (st.isGranted) return;
      } catch (_) {}
    }
    try {
      const details = AndroidIntent(
        action: 'android.settings.APPLICATION_DETAILS_SETTINGS',
        data: 'package:com.metaxperts.GPS_Workforce_Monitor',
      );
      if (await details.canResolveActivity() == true) {
        await details.launch();
        return;
      }
    } catch (_) {}
    try { await openAppSettings(); } catch (_) {}
  }
}

class BatteryGuideBody extends StatelessWidget {
  final bool backgroundRestricted;
  final VoidCallback close;
  const BatteryGuideBody({super.key, required this.backgroundRestricted, required this.close});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconTile(icon: Icons.battery_alert_rounded, color: AppColors.warning, background: AppColors.warningBg, size: 48),
        const SizedBox(width: 12),
        Expanded(
          child: Text('Let the app run in the background',
              style: AppUi.title.copyWith(fontSize: 16, fontWeight: FontWeight.w800)),
        ),
      ]),
      const SizedBox(height: 10),
      Text(BatteryGuide.message, style: TextStyle(fontSize: 13.5, height: 1.45, color: AppColors.textSecondary)),
      const SizedBox(height: 14),
      AppButton(
        label: 'Allow',
        icon: Icons.battery_charging_full_rounded,
        height: 48,
        onPressed: () => BatteryGuide.openSettings(backgroundRestricted: backgroundRestricted),
      ),
      const SizedBox(height: 14),
      // the brand's own steps (auto-start, never-sleeping apps …) with its settings button
      KeepRunningSection(onDone: close),
      TextButton(onPressed: close, child: const Text('Later')),
    ]);
  }
}
