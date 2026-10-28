import 'dart:io';
import '../Services/wf_permission_request.dart';
// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P3): Device Health Check screen.
//
// Every check from WfHealth.gather() (buildHealthChecks) with its real result, a plain
// explanation and a one-tap fix (the same fixes the Home "Device health" card offers, see
// runHealthFix). "Check again" only re-reads the phone; it sends nothing.
// Opened from the card ("See all") or by itself (WfHealthTrigger, see maybeAutoShowHealth).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../AppColors.dart';
import '../Services/wf_health.dart';
import '../Services/wf_health_trigger.dart';
import '../Services/wf_recovery.dart';
import '../Services/wf_policy.dart';
import 'my_timeline_screen.dart';
import '../ui/app_ui.dart';
import '../ui/keep_running_guide.dart'; // v10.12 (P1 keep running)

const MethodChannel _locCh = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');

/// v10.12 (P3): pure — how many checks need attention (ok == false; unknown is not counted).
int healthNeedsAttention(List<HealthCheck> checks) => checks.where((c) => c.ok == false).length;

/// v10.12 (P3): pure — the overall line at the top of the screen.
String healthSummary(List<HealthCheck> checks) {
  final n = healthNeedsAttention(checks);
  if (n == 0) return 'All good';
  return n == 1 ? '1 thing needs attention' : '$n things need attention';
}

String healthFixLabel(HealthFix f) => switch (f) {
      HealthFix.retry => 'Retry',
      HealthFix.wifiSettings => 'Open Wi-Fi',
      HealthFix.locationSettings => 'Turn on',
      HealthFix.dateSettings => 'Open Date & time',
      HealthFix.storageSettings => 'Open Storage',
      HealthFix.notificationSettings => 'Allow',
      HealthFix.batterySettings => 'Turn off',
      HealthFix.appSettings => 'Allow',
      HealthFix.none => '',
    };

Future<bool> _batteryOptOff() async {
  try {
    return (await _locCh.invokeMethod<bool>('isBatteryOptimizationIgnored')) ?? false;
  } catch (_) {
    return (await Permission.ignoreBatteryOptimizations.status).isGranted;
  }
}

/// v10.12 (P3): the one-tap fixes, shared by the Home card and the Health Check screen.
/// [onRetry] runs for HealthFix.retry (re-read the phone).
Future<void> runHealthFix(BuildContext context, HealthFix f, {Future<void> Function()? onRetry}) async {
  String? action;
  switch (f) {
    case HealthFix.wifiSettings: action = 'android.settings.WIFI_SETTINGS'; break;
    case HealthFix.locationSettings: action = 'android.settings.LOCATION_SOURCE_SETTINGS'; break;
    case HealthFix.dateSettings: action = 'android.settings.DATE_SETTINGS'; break;
    case HealthFix.storageSettings: action = 'android.settings.INTERNAL_STORAGE_SETTINGS'; break;
    case HealthFix.notificationSettings:
      try {
        await const AndroidIntent(
          action: 'android.settings.APP_NOTIFICATION_SETTINGS',
          arguments: {'android.provider.extra.APP_PACKAGE': 'com.metaxperts.GPS_Workforce_Monitor'},
        ).launch();
        return;
      } catch (_) {}
      await openAppSettings();
      return;
    case HealthFix.batterySettings: await openBatteryFix(context); return;
    case HealthFix.appSettings: await openAppSettings(); return;
    case HealthFix.retry: if (onRetry != null) await onRetry(); return;
    case HealthFix.none: return;
  }
  try {
    await AndroidIntent(action: action).launch();
  } catch (_) {
    await openAppSettings();
  }
}

/// Run 1 (A4), moved here in v10.12 (P3) so the card and the screen share it: the system
/// "Allow / Deny" dialog first; Infinix XOS answers that with App info, so when the setting is
/// still on it explains and opens the "Battery optimisation" list. App info last.
Future<void> openBatteryFix(BuildContext context) async {
  try {
    final st = await Permission.ignoreBatteryOptimizations.requestOnce();
    if (st.isGranted || await _batteryOptOff()) return;
  } catch (_) {
    try {
      const req = AndroidIntent(
        action: 'android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
        data: 'package:com.metaxperts.GPS_Workforce_Monitor',
      );
      if (await req.canResolveActivity() == true) {
        await req.launch();
        return;
      }
    } catch (_) {}
  }
  if (!context.mounted) return;
  final open = await showDialog<bool>(
    context: context,
    builder: (ctx) => AppDialog(
      icon: Icons.battery_alert_rounded,
      tone: ChipTone.warning,
      title: 'Battery optimisation is still on',
      message: 'On some phones the allow window does not open.\n\n'
          'Open the battery list, find this app and choose "Don\'t optimise" (or "Allow" / "No restrictions").',
      actions: [
        AppButton(label: 'Not now', kind: AppButtonKind.secondary, height: 48, onPressed: () => Navigator.of(ctx).pop(false)),
        AppButton(label: 'Open list', height: 48, onPressed: () => Navigator.of(ctx).pop(true)),
      ],
    ),
  );
  if (open != true) return;
  try {
    const list = AndroidIntent(action: 'android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS');
    if (await list.canResolveActivity() == true) {
      await list.launch();
      return;
    }
  } catch (_) {}
  await openAppSettings();
}

class DeviceHealthScreen extends StatefulWidget {
  /// Checks already read (auto open); null = read them now.
  final List<HealthCheck>? initial;
  /// Test hook: replaces WfHealth.gather().
  final Future<List<HealthCheck>> Function()? gather;
  const DeviceHealthScreen({super.key, this.initial, this.gather});

  @override
  State<DeviceHealthScreen> createState() => _DeviceHealthScreenState();
}

class _DeviceHealthScreenState extends State<DeviceHealthScreen> with WidgetsBindingObserver {
  List<HealthCheck>? _checks;
  bool _reading = false;
  String? _readError;   // Audit (15 Oct): the check itself failed

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checks = widget.initial;
    if (_checks == null) _read();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _read(); // back from a settings page
  }

  /// Re-reads the phone's state only. Nothing is sent.
  Future<void> _read() async {
    if (_reading) return;
    setState(() => _reading = true);
    try {
      final c = await (widget.gather ?? WfHealth.gather)();
      if (mounted) setState(() { _checks = c; _readError = null; });
    } catch (e) {
      debugPrint('⚠️ [DeviceHealth] gather: $e');
      if (mounted) setState(() => _readError = 'Could not read this phone\'s state. Tap "Check again".');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 22 Oct (iPhone): battery optimisation is an Android setting — still reported, not shown on iOS
    final checks = Platform.isIOS ? _checks?.where((c) => c.key != 'battery_optimisation').toList() : _checks;
    final bad = checks == null ? 0 : healthNeedsAttention(checks);
    final sorted = checks == null
        ? const <HealthCheck>[]
        : ([...checks]..sort((a, b) => _rank(a).compareTo(_rank(b))));
    // UI (15 Oct): banner layout; "Check again" moves to the app bottom bar.
    return BannerScaffold(
      banner: const AppBanner(
        eyebrow: 'Settings',
        title: 'Device health check',
        subtitle: 'What your phone needs for accurate tracking',
        leading: BannerBackButton(),
      ),
      bottomBar: AppBottomBar(
        child: AppButton(
          label: _reading ? 'Checking…' : 'Check again',
          height: 50,
          onPressed: _reading ? null : _read,
        ),
      ),
      body: Column(children: [
          Expanded(
            child: checks == null
                ? (_readError != null && !_reading
                    ? ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
                        AppCard(child: AppEmptyState(icon: Icons.health_and_safety_outlined, title: 'Couldn\'t check this phone', message: _readError!)),
                      ])
                    : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: const [AppLoadingList()]))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      if (_readError != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: _banner(_readError!)),
                      _summary(checks, bad),
                      ValueListenableBuilder<List<RecoveryAlert>>(
                        valueListenable: WfRecovery.alerts,
                        builder: (_, alerts, __) => Column(children: [
                          for (final a in alerts)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: _banner(recoveryAlertText(a)),
                            ),
                        ]),
                      ),
                      // v10.12 (§18.16): the employee's own day, with gaps they can explain
                      if (WfPolicy.reliabilityV1) ...[const SizedBox(height: 10), _timelineLink()],
                      const SizedBox(height: 12),
                      for (final c in sorted) _row(c),
                      const SizedBox(height: 6),
                      // v10.12 (P1 keep running): brand steps + the battery-optimisation fix
                      KeepRunningSection(onBatteryFix: () => openBatteryFix(context)),
                    ],
                  ),
          ),
        ]),
    );
  }

  Widget _timelineLink() => Material(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyTimelineScreen())),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.divider)),
            child: Row(children: [
              Icon(Icons.timeline_rounded, color: AppColors.tealLight),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('My timeline', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                  Text('Your day as your manager sees it. Explain any gaps.',
                      style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
                ]),
              ),
              Icon(Icons.chevron_right_rounded, color: AppColors.textSecondary),
            ]),
          ),
        ),
      );

  static int _rank(HealthCheck c) => c.ok == false ? 0 : (c.ok == null ? 2 : 1);

  Widget _summary(List<HealthCheck> checks, int bad) {
    final good = bad == 0;
    final fg = good ? AppColors.success : AppColors.error;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: good ? AppColors.successBg : AppColors.errorBg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(children: [
        Icon(good ? Icons.verified_rounded : Icons.error_outline_rounded, color: fg, size: 30),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(healthSummary(checks), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: fg)),
            const SizedBox(height: 2),
            Text(
              good
                  ? 'This phone is set up to record attendance and your route.'
                  : 'Tap a button below to fix each item. Your records are kept safe on the phone.',
              style: TextStyle(fontSize: 12.5, height: 1.3, color: AppColors.textSecondary),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _banner(String text) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.warningBg, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Icon(Icons.info_outline_rounded, size: 18, color: AppColors.warning),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w600, color: AppColors.warning))),
        ]),
      );

  Widget _row(HealthCheck c) {
    final fg = c.ok == null ? AppColors.textSecondary : (c.ok! ? AppColors.success : AppColors.error);
    final canFix = c.ok == false && c.fix != HealthFix.none;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.ok == false ? AppColors.error.withValues(alpha: 0.3) : AppColors.divider),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            c.ok == null ? Icons.help_outline_rounded : (c.ok! ? Icons.check_circle_rounded : Icons.cancel_rounded),
            size: 20,
            color: fg,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
            const SizedBox(height: 3),
            Text(c.explain, style: TextStyle(fontSize: 12.5, height: 1.35, color: AppColors.textSecondary)),
          ]),
        ),
        if (canFix)
          TextButton(
            onPressed: () => runHealthFix(context, c.fix, onRetry: _read),
            child: Text(healthFixLabel(c.fix),
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.tealLight)),
          ),
      ]),
    );
  }
}

/// v10.12 (P3): after sign-in / app update / OS update / permission change, opens the screen
/// once when something needs attention. [busy] = a dialog (clock-in etc.) is on screen; then it
/// asks again a few times, 15 s apart, and otherwise leaves it for the next app start.
Future<void> maybeAutoShowHealth(BuildContext context, {required bool Function() busy, int tries = 8}) async {
  try {
    final now = await WfHealthTrigger.current();
    final reason = healthAutoReason(await WfHealthTrigger.stored(), now);
    if (reason == null) return;
    for (var i = 0; i < tries; i++) {
      if (!context.mounted) return;
      final checks = await WfHealth.gather();
      final act = shouldAutoShowHealth(reason: reason, needsAttention: healthNeedsAttention(checks), busy: busy());
      switch (act) {
        case HealthAutoAction.none:
          return;
        case HealthAutoAction.record:
          await WfHealthTrigger.store(now);
          return;
        case HealthAutoAction.show:
          await WfHealthTrigger.store(now);
          if (!context.mounted) return;
          debugPrint('🩺 [HEALTH] auto check (${reason.name}): ${healthNeedsAttention(checks)} to fix');
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DeviceHealthScreen(initial: checks)));
          return;
        case HealthAutoAction.wait:
          await Future.delayed(const Duration(seconds: 15));
      }
    }
  } catch (_) {}
}
