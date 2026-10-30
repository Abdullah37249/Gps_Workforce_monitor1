import 'dart:io';

import 'dart:async';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../AppColors.dart';
import '../../Services/background_location_permission.dart';
import '../../Services/wf_health.dart';
import '../../Services/wf_net_monitor.dart';
import '../device_health_screen.dart';

import '../../ui/app_ui.dart';
class DeviceHealthWidget extends StatefulWidget {
  const DeviceHealthWidget({super.key});

  @override
  State<DeviceHealthWidget> createState() => _DeviceHealthWidgetState();
}

class _DeviceHealthWidgetState extends State<DeviceHealthWidget>
    with WidgetsBindingObserver {

  bool _gpsEnabled        = false;
  bool _gpsPermitted      = false;
  bool _bgLocationAllowed = false;
  bool _batteryOptGood    = false;
  bool _isOnline          = false;
  bool _loading           = true;
  // v10.12 (P1 health): the extra checks (network, internet, server, live link, time, notifications, storage)
  List<HealthCheck> _extra = const [];

  StreamSubscription<geo.ServiceStatus>? _gpsServiceSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _pollTimer;

  static const _channel = MethodChannel(
      'com.metaxperts.GPS_Workforce_Monitor/location_monitor');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initAll();
  }

  @override
  void dispose() {
    _gpsServiceSub?.cancel();
    _connectivitySub?.cancel();
    _pollTimer?.cancel();
    WfNetMonitor.view.removeListener(_onNet);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkGpsPermission();
      _checkBgLocation();
      _checkBatteryOptimization();
      _refreshExtra();
    }
  }

  DateTime _lastNetRefresh = DateTime.fromMillisecondsSinceEpoch(0);
  void _onNet() {
    final now = DateTime.now();
    if (now.difference(_lastNetRefresh).inSeconds < 3) return;
    _lastNetRefresh = now;
    _refreshExtra();
  }

  static const _shownInGrid = {'location_permission', 'background_location', 'battery_optimisation', 'gps_on'};

  Future<void> _refreshExtra() async {
    try {
      await WfStorageGuard.check();
      final all = await WfHealth.gather();
      if (mounted) setState(() => _extra = all.where((c) => !_shownInGrid.contains(c.key)).toList());
    } catch (_) {}
  }

  // v10.12 (P3): the fixes live in device_health_screen.dart, shared with the full screen
  Future<void> _runFix(HealthFix f) => runHealthFix(context, f, onRetry: _refreshExtra);

  void _openScreen() => Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => const DeviceHealthScreen()))
      .then((_) => _refreshExtra());

  Future<void> _initAll() async {
    await Future.wait([
      _checkGpsService(),
      _checkGpsPermission(),
      _checkBgLocation(),
      _checkBatteryOptimization(),
      _checkInternet(),
    ]);
    if (mounted) setState(() => _loading = false);
    _refreshExtra();

    _gpsServiceSub = geo.Geolocator.getServiceStatusStream().listen((status) {
      if (mounted) setState(() => _gpsEnabled = status == geo.ServiceStatus.enabled);
      _checkGpsPermission();
    });

    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      if (mounted) {
        setState(() {
          _isOnline = results.any((r) => r != ConnectivityResult.none);
        });
      }
    });

    // v10.5 (audit MEDIUM): only while the app is in front (resume re-checks at once); was every
    // 2 s also in the background
    _pollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      _checkGpsPermission();
      _checkBgLocation();
      _checkBatteryOptimization();
    });
    WfNetMonitor.view.addListener(_onNet);
  }

  Future<void> _checkGpsService() async {
    final enabled = await geo.Geolocator.isLocationServiceEnabled();
    if (mounted) setState(() => _gpsEnabled = enabled);
  }

  Future<void> _checkGpsPermission() async {
    final perm = await geo.Geolocator.checkPermission();
    final ok = perm == geo.LocationPermission.always ||
        perm == geo.LocationPermission.whileInUse;
    if (mounted) setState(() => _gpsPermitted = ok);
  }

  Future<void> _checkBgLocation() async {
    // v9.5: "Allow all the time" matters only when the company tracks routes
    if (!await BackgroundLocationPermission.needed()) {
      if (mounted) setState(() => _bgLocationAllowed = true);
      return;
    }
    final perm = await geo.Geolocator.checkPermission();
    if (mounted) setState(() => _bgLocationAllowed = perm == geo.LocationPermission.always);
  }

  Future<void> _checkBatteryOptimization() async {
    bool good = false;
    try {
      final result = await _channel.invokeMethod<bool>('isBatteryOptimizationIgnored');
      good = result ?? false;
    } catch (_) {
      final status = await Permission.ignoreBatteryOptimizations.status;
      good = status.isGranted;
    }
    if (mounted) setState(() => _batteryOptGood = good);
  }

  Future<void> _checkInternet() async {
    final result = await Connectivity().checkConnectivity();
    // v10.5: a LIST of results (comparing the list with `none` was always true)
    if (mounted) setState(() => _isOnline = result.any((r) => r != ConnectivityResult.none));
  }

  bool get _gpsGood => _gpsEnabled && _gpsPermitted;

  String get _gpsSubtitle {
    if (!_gpsEnabled) return 'Location Off';
    if (!_gpsPermitted) return 'Denied';
    return 'Allowed';
  }

  String get _bgSubtitle       => _bgLocationAllowed ? 'Allowed' : 'Not Allowed';
  String get _batterySubtitle  => _batteryOptGood ? 'Disabled' : 'Enabled';
  String get _internetSubtitle => _isOnline ? 'Connected' : 'Disconnected';

  Future<void> _openLocationSettings() async {
    if (!_gpsEnabled && defaultTargetPlatform != TargetPlatform.iOS) {
      const AndroidIntent(action: 'android.settings.LOCATION_SOURCE_SETTINGS').launch();
    } else {
      await openAppSettings();
    }
  }

  /// Run 1 (A4): the system "Allow / Deny" dialog for this app first
  /// (ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS with package:<this app>, sent by
  /// permission_handler). Infinix XOS answers that intent with the generic App info page (its
  /// Battery row greyed), so when the setting is still on afterwards the app does not send the
  /// same intent again (that only re-opened App info): it explains, then opens the
  /// "Battery optimisation" list where the app can be set to "Don't optimise". App info last.
  Future<void> _openBatterySettings() async {
    await openBatteryFix(context);   // v10.12 (P3): shared with the Health Check screen
    await _checkBatteryOptimization();
  }

  /// Run 1 (A9): "Details ›" opened Android App info with no word of why. It now explains
  /// each item in the app first; App info is one button away.
  void _showDetails() {
    String line(String title, bool good, String goodText, String badText) =>
        '• $title: ${good ? goodText : badText}';
    showDialog(
      context: context,
      builder: (ctx) => AppDialog(
        icon: Icons.phone_android_rounded,
        title: 'Device health',
        message: 'These phone settings keep your attendance and route tracking working.\n\n'
            '${line('GPS permission', _gpsGood, 'OK', _gpsEnabled ? 'allow Location for this app' : 'turn on Location')}\n'
            '${line('Background location', _bgLocationAllowed, 'OK', Platform.isIOS ? 'choose "Always" so the route is recorded with the screen off' : 'choose "Allow all the time" so the route is recorded with the screen off')}\n'
            // 22 Oct (iPhone): battery optimisation is an Android setting
            '${Platform.isIOS ? '' : '${line('Battery optimisation', _batteryOptGood, 'off (good)', 'on — the phone may stop tracking in the background; tap the tile to turn it off')}\n'}'
            '${line('Internet', _isOnline, 'connected', 'offline — records are kept and sent later')}\n\n'
            '${Platform.isIOS ? 'Tap a red tile to fix it, or open this app\'s settings.' : 'Tap a red tile to fix it, or open this app\'s Android settings.'}',
        actions: [
          AppButton(label: 'Close', kind: AppButtonKind.secondary, height: 48, onPressed: () => Navigator.of(ctx).pop()),
          AppButton(
            label: 'App settings',
            height: 48,
            onPressed: () {
              Navigator.of(ctx).pop();
              openAppSettings();
            },
          ),
        ],
      ),
    );
  }

  void _showBatteryInfoDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AppDialog(
        icon: Icons.battery_charging_full_rounded,
        title: 'Battery optimisation',
        message: 'If battery optimization is enabled, your phone may stop background tracking.\nPlease disable it for better tracking.',
        actions: [
          AppButton(label: 'Got it', height: 48, onPressed: () => Navigator.of(ctx).pop()),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header ───────────────────────────────────────────────────────
          Row(
            children: [
              Container(
                width: 30, height: 30,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
                    begin: Alignment.topLeft, end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.phone_android_rounded, size: 16, color: Colors.white),
              ),
              const SizedBox(width: 10),
              // owner (17 Oct): the title gives way, never the links (no Spacer — it squeezed "Details ›")
              Expanded(
                child: Row(children: [
                  // DS-BD3 test (30 Oct): "Device he…" at Larger text — the title shrinks, never cut
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text('Device health',
                          maxLines: 1,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary)),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: _showBatteryInfoDialog,
                    child: Icon(Icons.info_outline_rounded, size: 15, color: AppColors.tealLight),
                  ),
                ]),
              ),
              const SizedBox(width: 8),
              // v10.12 (P3): the full Device Health Check screen
              GestureDetector(
                onTap: _openScreen,
                child: Text('See all',
                    style: TextStyle(fontSize: 12, color: AppColors.tealLight, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 12),
              GestureDetector(
                onTap: _showDetails,
                child: Text('Details ›',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(fontSize: 12, color: AppColors.tealLight, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // ── 2 × 2 grid of checks ─────────────────────────────────────────
          _loading
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: SizedBox(
                      width: 22, height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.tealLight),
                    ),
                  ),
                )
              : Column(
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _healthRow(
                              icon: Icons.gps_fixed_rounded,
                              iconBg: const Color(0xFF0B6B57),
                              title: 'GPS Permission',
                              subtitle: _gpsSubtitle,
                              isGood: _gpsGood,
                              onTap: _gpsGood ? null : _openLocationSettings,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _healthRow(
                              icon: Icons.share_location_rounded,
                              iconBg: const Color(0xFF0B6B57),
                              title: 'Background Location',
                              subtitle: _bgSubtitle,
                              isGood: _bgLocationAllowed,
                              onTap: _bgLocationAllowed ? null : () => openAppSettings(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 22 Oct (iPhone): battery optimisation is Android only — iOS shows Location on/off
                          if (Platform.isIOS) Expanded(
                            child: _healthRow(
                              icon: Icons.location_on_rounded,
                              iconBg: const Color(0xFF0B6B57),
                              title: 'Location',
                              subtitle: _gpsEnabled ? 'On' : 'Off · turn it on',
                              isGood: _gpsEnabled,
                              onTap: _gpsEnabled ? null : _openLocationSettings,
                            ),
                          ) else Expanded(
                            child: _healthRow(
                              icon: Icons.battery_charging_full_rounded,
                              iconBg: AppColors.warning,
                              title: 'Battery Optimization',
                              subtitle: _batterySubtitle,
                              isGood: _batteryOptGood,
                              showInfoIcon: true,
                              onInfoTap: _showBatteryInfoDialog,
                              onTap: _batteryOptGood ? null : _openBatterySettings,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _healthRow(
                              icon: Icons.wifi_rounded,
                              iconBg: const Color(0xFF0B6B57),
                              title: 'Internet',
                              subtitle: _internetSubtitle,
                              isGood: _isOnline,
                              onTap: null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
          // v10.12 (P1 health): under 200 MB free — unsent records are kept, the user frees space
          ValueListenableBuilder<bool>(
            valueListenable: WfStorageGuard.warn,
            builder: (_, warn, __) => !warn
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Material(
                      color: AppColors.errorBg,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => _runFix(HealthFix.storageSettings),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(children: [
                            Icon(Icons.sd_storage_rounded, size: 20, color: AppColors.error),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Phone storage is almost full (${WfStorageGuard.freeMbNow.value ?? '?'} MB free). '
                                'Your unsent records are protected and will not be deleted. '
                                'Please free some space (photos, videos, unused apps). Tap to open Storage.',
                                style: TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w600, color: AppColors.error),
                              ),
                            ),
                          ]),
                        ),
                      ),
                    ),
                  ),
          ),
          if (!_loading && _extra.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (final c in _extra) _checkLine(c),
          ],
        ],
      ),
    );
  }

  // v10.12 (P1 health): one line per extra check: status dot, title, plain-English text, fix button.
  Widget _checkLine(HealthCheck c) {
    final Color fg = c.ok == null ? AppColors.textSecondary : (c.ok! ? AppColors.success : AppColors.error);
    final canFix = c.ok == false && c.fix != HealthFix.none;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Container(width: 8, height: 8, decoration: BoxDecoration(color: fg, shape: BoxShape.circle)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
            const SizedBox(height: 2),
            Text(c.explain, style: TextStyle(fontSize: 11.5, height: 1.3, color: AppColors.textSecondary)),
          ]),
        ),
        if (canFix)
          TextButton(
            onPressed: () => _runFix(c.fix),
            child: Text(c.fix == HealthFix.retry ? 'Retry' : 'Fix',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.tealLight)),
          ),
      ]),
    );
  }

  // One check tile: tinted icon + status dot, title, coloured status line.
  Widget _healthRow({
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    required bool isGood,
    bool showInfoIcon = false,
    VoidCallback? onInfoTap,
    VoidCallback? onTap,
  }) {
    final Color statusFg = isGood ? AppColors.success : AppColors.error;
    final Color tint = isGood ? AppColors.tealSurface : AppColors.errorBg;
    final Color iconFg = isGood ? iconBg : AppColors.error;
    return Material(
      color: isGood ? AppColors.tileBg : AppColors.errorBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: isGood ? AppColors.divider : AppColors.error.withOpacity(0.25)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        splashColor: AppColors.tealSurface,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36, height: 36,
                    decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(12)),
                    child: Icon(icon, size: 19, color: iconFg),
                  ),
                  const SizedBox(width: 6),
                  // owner (17 Oct): the pill shrinks on a narrow card instead of overflowing
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: isGood ? AppColors.successBg : AppColors.errorBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Container(width: 6, height: 6, decoration: BoxDecoration(color: statusFg, shape: BoxShape.circle)),
                            const SizedBox(width: 5),
                            Text(isGood ? 'Good' : 'Fix',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: statusFg)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(children: [
                Flexible(
                  child: Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.2, color: AppColors.textPrimary)),
                ),
                if (showInfoIcon) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: onInfoTap,
                    child: Icon(Icons.info_outline_rounded, size: 14, color: AppColors.tealLight),
                  ),
                ],
              ]),
              const SizedBox(height: 3),
              Row(children: [
                Flexible(
                  child: Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: isGood ? AppColors.success : AppColors.error)),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.chevron_right_rounded, size: 15, color: AppColors.error),
                ],
              ]),
            ],
          ),
        ),
      ),
    );
  }
}