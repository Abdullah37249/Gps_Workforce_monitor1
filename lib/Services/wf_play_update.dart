// ═════════════════════════════════════════════════════════════════════════════
// WfPlayUpdate — forced update from Google Play (owner, 28 Oct)
//
// "Whenever a new version is available on the Play Store and an employee is using an outdated
// version, the app must force them to update before they can continue." Before, the app only
// blocked when the server's minimum build was raised by hand (426 / app.minimumBuild).
// Now, on every open and every return to the app, Google Play itself is asked (In-App Updates).
// A newer version → Play's full-screen update at once. Closed or failed → [blocked] stays on and
// the app shows only the update screen ([WfUpdateGate]) until the update is installed.
// Updating keeps the app's data (queued records, the running shift); the app restarts after it.
// Not from Play (debug / sideloaded) or no Play services: nothing happens; the server's minimum
// build still applies.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart';
import 'update_check_service.dart';

class WfPlayUpdate {
  WfPlayUpdate._();

  /// True while Play has a newer version this phone has not installed: the app is blocked.
  static final ValueNotifier<bool> blocked = ValueNotifier<bool>(false);

  static AppLifecycleListener? _life;
  static Future<void>? _checking;

  /// Pure: what to do with Play's answer — 'none', 'update' (start the full-screen update).
  /// Owner 5 Nov (tenants stuck on "Update" after updating): Play's answer can be stale right after
  /// an update or during a rollout — it is trusted only when its version is really higher than
  /// the installed one. An update already under way is always resumed.
  static String decide({required UpdateAvailability availability, int? availableCode, int? installedCode}) {
    if (availability == UpdateAvailability.developerTriggeredUpdateInProgress) return 'update';
    if (availability != UpdateAvailability.updateAvailable) return 'none';
    if (availableCode != null && installedCode != null && availableCode <= installedCode) return 'none';
    return 'update';
  }

  /// Checks now and on every return to the app (called once from main after runApp).
  static void start() {
    if (!Platform.isAndroid || kDebugMode) return;
    _life ??= AppLifecycleListener(onResume: () => unawaited(check()));
    unawaited(check());
  }

  static Future<void> check() => _checking ??= _check().whenComplete(() => _checking = null);

  static Future<void> _check() async {
    try {
      final info = await InAppUpdate.checkForUpdate();
      int? installed;
      try { installed = int.tryParse((await PackageInfo.fromPlatform()).buildNumber); } catch (_) {}
      if (decide(availability: info.updateAvailability, availableCode: info.availableVersionCode, installedCode: installed) == 'none') {
        blocked.value = false;
        return;
      }
      blocked.value = true;
      if (info.immediateUpdateAllowed) await update();
    } catch (e) {
      debugPrint('⚠️ [play-update] check failed (not from Play?): ${e.runtimeType}');
    }
  }

  /// Play's full-screen update; on any failure the store page.
  static Future<void> update() async {
    try {
      final r = await InAppUpdate.performImmediateUpdate();
      if (r == AppUpdateResult.success) return;   // Play installs and restarts the app
      if (r == AppUpdateResult.userDeniedUpdate) return;   // stays blocked; the button asks again
    } catch (_) {}
    try {
      final uri = Uri.parse(UpdateCheckService.playStoreUrlOr());
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
}

/// Over every screen (MaterialApp.builder): only the update screen while [WfPlayUpdate.blocked].
class WfUpdateGate extends StatelessWidget {
  final Widget child;
  const WfUpdateGate({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: WfPlayUpdate.blocked,
        builder: (context, blocked, _) => Stack(children: [
          child,
          if (blocked) const Positioned.fill(child: _UpdateScreen()),
        ]),
      );
}

class _UpdateScreen extends StatefulWidget {
  const _UpdateScreen();
  @override
  State<_UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends State<_UpdateScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: Material(
          color: AppColors.surface,
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.system_update_alt_rounded, size: 56, color: AppColors.primaryMid),
                    const SizedBox(height: 16),
                    Text('Update required', textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                    const SizedBox(height: 8),
                    Text('A new version of the app is available. Please update to continue. Your saved data stays on the phone.',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: AppColors.textSecondary)),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: AppButton(
                        label: 'Update Now',
                        icon: Icons.open_in_new_rounded,
                        loading: _busy,
                        onPressed: _busy
                            ? null
                            : () async {
                                setState(() => _busy = true);
                                await WfPlayUpdate.update();
                                if (mounted) setState(() => _busy = false);
                              },
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}
