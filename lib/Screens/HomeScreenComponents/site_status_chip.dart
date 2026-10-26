// ═════════════════════════════════════════════════════════════════════════════
// site_status_chip.dart — owner (17 Oct): before clocking in, a geofenced employee sees whether
// they are inside their work site or how far outside — instead of finding out after the checks
// and the selfie. Tap → the map (SiteMapScreen) with all their allocated sites.
//
// Only while geofencing is on and the employee is not clocked in (the clock card decides); a
// position every 15 s while the Home screen is on screen and the app is in front — never in the
// background.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';

import '../../Services/wf_location_settings.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../Services/wf_api.dart' show WfConfig;
import '../../Services/wf_sites.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/nav_guard.dart';
import '../site_map_screen.dart';

class SiteStatusChip extends StatefulWidget {
  /// Changes when the employee picks another work site (the chip follows it).
  final String selectedName;
  const SiteStatusChip({super.key, required this.selectedName});

  @override
  State<SiteStatusChip> createState() => _SiteStatusChipState();
}

class _SiteStatusChipState extends State<SiteStatusChip> with WidgetsBindingObserver {
  List<Site> _sites = const [];
  String? _selectedId;
  Position? _me;
  Timer? _timer;
  bool _busy = false;
  StreamSubscription<Set<String>>? _wfRefreshSub;   // 26 Oct (stale-data audit)

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _locate());
    // 26 Oct (stale-data audit): a site moved / added / removed by HR shows at once
    _wfRefreshSub = WfRefresh.changes.listen((t) {
      if (mounted && WfRefresh.matches(t, const {'sites', 'config'})) _load();
    });
  }

  @override
  void didUpdateWidget(SiteStatusChip old) {
    super.didUpdateWidget(old);
    if (old.selectedName != widget.selectedName) _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _locate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _wfRefreshSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final sites = await WfSites.mine();
    String? id;
    try {
      id = (await SharedPreferences.getInstance()).getString(WfConfig.kSelectedLocationId);
    } catch (_) {}
    if (!mounted) return;
    setState(() { _sites = sites; _selectedId = id; });
    _locate();
  }

  Future<void> _locate() async {
    if (_busy || !mounted || _sites.isEmpty) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;   // never in the background
    _busy = true;
    try {
      final p = await Geolocator.getCurrentPosition(
          locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 12)));
      if (mounted) setState(() => _me = p);
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  /// The picked site when there is one, else the one that matters most.
  SiteCheck? get _check {
    // only the sites a clock-in is judged against today (Work-Force: eventsToday)
    final checks = [for (final s in _sites) if (s.forToday('clock_in')) WfSites.check(s, _me?.latitude, _me?.longitude, accuracyM: _me?.accuracy)];
    if (checks.isEmpty) return null;
    final picked = checks.where((c) => c.site.id == _selectedId || c.site.name == widget.selectedName);
    return picked.isNotEmpty ? picked.first : WfSites.best(checks);
  }

  @override
  Widget build(BuildContext context) {
    final c = _check;
    if (c == null) return const SizedBox.shrink();
    final (Color dot, String text) = switch (c.state) {
      SiteState.inside => (const Color(0xFF6EE7B7), 'You’re inside ${c.site.name}'),
      SiteState.atEdge => (const Color(0xFF6EE7B7), 'You’re inside ${c.site.name}'),   // owner: plain words
      SiteState.outside => (const Color(0xFFFFC46B), '${distanceText(c.outsideM ?? 0)} away from ${c.site.name}'),
      SiteState.notPrecise => (Colors.white70, 'Waiting for better GPS…'),
      SiteState.unknown => (Colors.white54, 'Finding your position…'),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => NavGuard.to(() => SiteMapScreen(sites: _sites)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(children: [
            Container(width: 9, height: 9, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Colors.white)),
            ),
            const SizedBox(width: 8),
            const Text('View on map', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF8FE3C6))),
            const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFF8FE3C6)),
          ]),
        ),
      ),
    );
  }
}
