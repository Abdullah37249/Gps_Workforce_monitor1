
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../AppColors.dart';
import '../../Services/background_location_permission.dart';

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
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkGpsPermission();
      _checkBgLocation();
      _checkBatteryOptimization();
    }
  }

  Future<void> _initAll() async {
    await Future.wait([
      _checkGpsService(),
      _checkGpsPermission(),
      _checkBgLocation(),
      _checkBatteryOptimization(),
      _checkInternet(),
    ]);
    if (mounted) setState(() => _loading = false);

    _gpsServiceSub = geo.Geolocator.getServiceStatusStream().listen((status) {
      if (mounted) setState(() => _gpsEnabled = status == geo.ServiceStatus.enabled);
      _checkGpsPermission();
    });

    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      if (mounted) setState(() {
        _isOnline = results.any((r) => r != ConnectivityResult.none);
      });
    });

    // v10.5 (audit MEDIUM): only while the app is in front (resume re-checks at once); was every
    // 2 s also in the background
    _pollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      _checkGpsPermission();
      _checkBgLocation();
      _checkBatteryOptimization();
    });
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
    if (!_gpsEnabled) {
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
    try {
      final st = await Permission.ignoreBatteryOptimizations.request();
      await _checkBatteryOptimization();
      if (st.isGranted || _batteryOptGood) return;
    } catch (_) {
      // permission_handler could not ask: send the intent ourselves
      try {
        const req = AndroidIntent(
          action: 'android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
          data: 'package:com.metaxperts.GPS_Workforce_Monitor',
        );
        if (await req.canResolveActivity() == true) {
          await req.launch();
          return; // re-checked when the app comes back (didChangeAppLifecycleState)
        }
      } catch (_) {}
    }
    if (!mounted) return;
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
            '${line('Background location', _bgLocationAllowed, 'OK', 'choose "Allow all the time" so the route is recorded with the screen off')}\n'
            '${line('Battery optimisation', _batteryOptGood, 'off (good)', 'on — the phone may stop tracking in the background; tap the tile to turn it off')}\n'
            '${line('Internet', _isOnline, 'connected', 'offline — records are kept and sent later')}\n\n'
            'Tap a red tile to fix it, or open this app\'s Android settings.',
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
              Text('Device health',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary)),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: _showBatteryInfoDialog,
                child: Icon(Icons.info_outline_rounded, size: 15, color: AppColors.tealLight),
              ),
              const Spacer(),
              Flexible(
                child: GestureDetector(
                  onTap: _showDetails,
                  child: Text('Details ›',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AppColors.tealLight, fontWeight: FontWeight.w700)),
                ),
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
                          Expanded(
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
        ],
      ),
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
                  const Spacer(),
                  Container(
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