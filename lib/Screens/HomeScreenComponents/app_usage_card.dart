// ═══════════════════════════════════════════════════════════════════════════
// AppUsageCard — "App usage today" on Home (last card).
// Real numbers from AppUsage (lib/Services/app_usage_service.dart), measured on
// this phone since midnight. Refreshes every 30 s and when the app comes back.
// Presentation only.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/app_usage_service.dart';

class AppUsageCard extends StatefulWidget {
  const AppUsageCard({super.key});

  @override
  State<AppUsageCard> createState() => _AppUsageCardState();
}

class _AppUsageCardState extends State<AppUsageCard> with WidgetsBindingObserver {
  Duration? _screen;
  int? _bytes;
  int? _points;
  bool _dataKnown = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final u = AppUsage.instance;
    final results = await Future.wait([u.screenTimeToday(), u.dataUsedToday(), u.pointsToday()]);
    if (!mounted) return;
    setState(() {
      _screen = results[0] as Duration;
      _bytes = results[1] as int?;
      _dataKnown = results[1] != null;
      _points = results[2] as int;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppColors.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header (same as the other Home cards) ─────────────────────────
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  gradient: AppColors.primaryButtonGradient,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.insights_rounded, size: 16, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('App usage today',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary)),
                    const SizedBox(height: 1),
                    Text('Measured on this phone since midnight',
                        style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _row(
            icon: Icons.phone_android_rounded,
            tint: AppColors.tealSurface,
            fg: AppColors.tealLight,
            title: 'Screen time',
            caption: 'Time this app was open on screen',
            value: _screen == null ? '…' : AppUsage.formatDuration(_screen!),
          ),
          _divider(),
          _row(
            icon: Icons.swap_vert_rounded,
            tint: AppColors.warningBg,
            fg: AppColors.warning,
            title: 'Data used',
            caption: _dataKnown ? 'Sent and received by this app' : 'Not available on this phone',
            value: _bytes == null ? (_dataKnown ? '…' : '—') : AppUsage.formatBytes(_bytes),
          ),
          _divider(),
          _row(
            icon: Icons.timeline_rounded,
            tint: AppColors.successBg,
            fg: AppColors.success,
            title: 'Location points recorded',
            caption: 'Route points saved while clocked in',
            value: _points == null ? '…' : '$_points',
          ),
        ],
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required Color tint,
    required Color fg,
    required String title,
    required String caption,
    required String value,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(13)),
            child: Icon(icon, size: 20, color: fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                const SizedBox(height: 2),
                Text(caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, height: 1.3, color: AppColors.textSecondary)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(value,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w300,
                height: 1.1,
                color: AppColors.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
        ],
      ),
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.only(left: 52),
        child: Container(height: 1, color: AppColors.subtleLine),
      );
}
