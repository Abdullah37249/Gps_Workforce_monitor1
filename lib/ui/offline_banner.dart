// v10.10 (spec V2): slim amber "No connection" bar + "Saved copy, as of <time>" label helper.
import 'dart:async';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_net_monitor.dart' show WfNetMonitor, netOfflineLabel;

class OfflineBanner extends StatefulWidget {
  const OfflineBanner({super.key});

  @override
  State<OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<OfflineBanner> {
  final Connectivity _conn = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  bool _offline = false;

  static bool _isOffline(List<ConnectivityResult> r) => r.isEmpty || r.every((e) => e == ConnectivityResult.none);

  @override
  void initState() {
    super.initState();
    _conn.checkConnectivity().then((r) {
      if (mounted) setState(() => _offline = _isOffline(r));
    }).catchError((_) {});
    _sub = _conn.onConnectivityChanged.listen((r) {
      if (mounted) setState(() => _offline = _isOffline(r));
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      child: !_offline
          ? const SizedBox(width: double.infinity)
          : Semantics(
              liveRegion: true,
              child: Container(
                width: double.infinity,
                color: AppColors.warningBg,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                child: Row(children: [
                  Icon(Icons.cloud_off_rounded, size: 16, color: AppColors.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    // owner (30 Oct): names the switch ("Airplane mode on — …"), like the header pill
                    child: ValueListenableBuilder(
                      valueListenable: WfNetMonitor.view,
                      builder: (_, __, ___) => Text(
                      '${netOfflineLabel()} — your attendance is saved on this phone and will be sent by itself',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.warning, height: 1.3),
                    ),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }
}

/// v10.10 (spec V2): "Saved copy, as of 02:05 PM" (today) / "Saved copy, as of 03 Oct 2026, 02:05 PM".
String savedCopyLabel(DateTime asOf, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final local = asOf.toLocal();
  final sameDay = local.year == n.year && local.month == n.month && local.day == n.day;
  final t = sameDay ? AppDateFmt.time(local) : AppDateFmt.dateTime(local);
  return 'Saved copy, as of $t';
}

/// v10.10 (spec V2): small muted label widget for [savedCopyLabel].
class SavedCopyLabel extends StatelessWidget {
  final DateTime asOf;
  const SavedCopyLabel(this.asOf, {super.key});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.history_rounded, size: 13, color: AppColors.textMuted),
        const SizedBox(width: 4),
        Text(savedCopyLabel(asOf), style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
      ]);
}
