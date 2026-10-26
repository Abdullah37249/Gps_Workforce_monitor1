// ═══════════════════════════════════════════════════════════════════════════
// fleet_trips_screen.dart — my trips of a day (Fleet §29, GET /fleet/trips?day=yyyy-MM-dd)
// Totals header (trips, km, driving minutes) and one card per trip. Offline: saved day + banner.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fleet.dart';
import '../../ui/app_date_fmt.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData;
import 'fleet_widgets.dart';

class FleetTripsScreen extends StatefulWidget {
  const FleetTripsScreen({super.key});
  @override
  State<FleetTripsScreen> createState() => _FleetTripsScreenState();
}

class _FleetTripsScreenState extends State<FleetTripsScreen> {
  DateTime _day = DateTime.now();
  bool _picked = false;   // 26 Oct (stale-data audit): today (not picked) moves on with the date
  Map<String, dynamic>? _data;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _day = WfFleet.rollToday(_day, DateTime.now(), picked: _picked);
    final day = WfFieldOps.day(_day);
    setState(() { _data = null; _error = null; });
    try {
      final j = await WfFleet.trips(day);
      if (mounted && day == WfFieldOps.day(_day)) setState(() => _data = j);
    } catch (e) {
      if (mounted && day == WfFieldOps.day(_day)) setState(() => _error = e);
    }
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: _day, firstDate: now.subtract(const Duration(days: 365)), lastDate: now);
    if (d != null && mounted) { _day = d; _picked = WfFieldOps.day(d) != WfFieldOps.day(DateTime.now()); _load(); }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final trips = WfFleet.list(d?['trips']);
    final t = d?['totals'] is Map ? d!['totals'] as Map : const {};
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FLEET', title: 'My trips', subtitle: AppDateFmt.date(_day),
          action: IconButton(icon: const Icon(Icons.calendar_month_rounded, color: AppColors.textOnDark), onPressed: _pickDay)),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; outside the plan said neutrally
        if (_error != null)
          WfFleet.disabled(_error!)
              ? const AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not in your plan', message: 'Fleet is not in your company’s plan.')
              : FoNoData(error: _error, what: 'your trips', onRefresh: _load)
        else if (d == null)
          const AppLoadingList(count: 3)
        else ...[
          if (d['_cached'] == true) const FleetCachedBanner(),
          StatStrip(items: [
            StatItem('${t['trips'] ?? trips.length}', 'Trips'),
            StatItem(WfFleet.toNum(t['km'])?.toStringAsFixed(1) ?? '0', 'km'),
            StatItem('${t['drivingMinutes'] ?? 0}', 'Driving min'),
          ]),
          if (trips.isEmpty)
            const AppEmptyState(icon: Icons.route_rounded, title: 'No trips', message: 'No trips recorded on this day.')
          else
            for (final x in trips) _trip(x),
        ],
      ],
    );
  }

  String _time(dynamic iso) {
    final d = DateTime.tryParse('${iso ?? ''}');
    return d == null ? '…' : AppDateFmt.time(d);
  }

  Widget _trip(Map<String, dynamic> x) {
    final over = (WfFleet.toNum(x['overspeed_count']) ?? 0).toInt();
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${_time(x['started_at'])} – ${_time(x['ended_at'])}', style: AppUi.title)),
          Text(WfFleet.km(x['distance_m']), style: AppUi.title),
        ]),
        const SizedBox(height: 4),
        Text('${x['start_place'] ?? 'Unknown'} → ${x['end_place'] ?? 'Unknown'}', style: AppUi.body),
        Text([x['vehicle_code'], x['plate']].where((e) => '${e ?? ''}'.isNotEmpty).join(' · '), style: AppUi.caption),
        const SizedBox(height: 4),
        Text('Moving ${WfFleet.duration(x['moving_seconds'])} · Idle ${WfFleet.duration(x['idle_seconds'])} · Max ${x['max_speed_kmh'] ?? 0} km/h',
            style: AppUi.caption),
        if (over > 0) ...[
          const SizedBox(height: 6),
          StatusChip(label: over == 1 ? '1 overspeed' : '$over overspeeds', tone: ChipTone.danger, icon: Icons.speed_rounded),
        ],
      ]),
    );
  }
}
