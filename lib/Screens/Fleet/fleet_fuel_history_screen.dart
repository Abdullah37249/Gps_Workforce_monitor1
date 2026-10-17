// ═══════════════════════════════════════════════════════════════════════════
// fleet_fuel_history_screen.dart — my fuel fills (Fleet §29, GET /fleet/fuel?days=7|30|90)
// Offline: the saved list for that period with a banner.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../Services/wf_fleet.dart';
import '../../ui/app_date_fmt.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData;
import 'fleet_widgets.dart';

class FleetFuelHistoryScreen extends StatefulWidget {
  const FleetFuelHistoryScreen({super.key});
  @override
  State<FleetFuelHistoryScreen> createState() => _FleetFuelHistoryScreenState();
}

class _FleetFuelHistoryScreenState extends State<FleetFuelHistoryScreen> {
  int _days = 30;
  Map<String, dynamic>? _data;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final days = _days;
    setState(() { _data = null; _error = null; });
    try {
      final j = await WfFleet.fuelHistory(days);
      if (mounted && days == _days) setState(() => _data = j);
    } catch (e) {
      if (mounted && days == _days) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final rows = WfFleet.list(d?['rows']);
    final currency = '${d?['currency'] ?? ''}';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FLEET', title: 'Fuel history', subtitle: 'Last $_days days'),
      onRefresh: _load,
      children: [
        Wrap(spacing: 8, children: [
          for (final n in const [7, 30, 90])
            ChoiceChip(label: Text('$n days'), selected: _days == n, onSelected: (_) { if (_days != n) { _days = n; _load(); } }),
        ]),
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; outside the plan said neutrally
        if (_error != null)
          WfFleet.disabled(_error!)
              ? const AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not in your plan', message: 'Fuel is not in your company’s plan.')
              : FoNoData(error: _error, what: 'your fuel fills', onRefresh: _load)
        else if (d == null)
          const AppLoadingList(count: 4)
        else ...[
          if (d['_cached'] == true) const FleetCachedBanner(),
          if (rows.isEmpty)
            const AppEmptyState(icon: Icons.local_gas_station_rounded, title: 'No fuel fills', message: 'Nothing recorded in this period.')
          else
            for (final r in rows) _row(r, currency),
        ],
      ],
    );
  }

  Widget _row(Map<String, dynamic> r, String currency) {
    final at = DateTime.tryParse('${r['filledAt'] ?? ''}');
    final lp = WfFleet.toNum(r['lPer100km']);
    final flags = r['flags'] is List ? (r['flags'] as List) : const [];
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${r['litres'] ?? ''} L · ${r['amount'] ?? ''} $currency'.trim(), style: AppUi.title)),
          if (at != null) Text(AppDateFmt.dateTime(at), style: AppUi.caption),
        ]),
        const SizedBox(height: 4),
        Text([r['vehicleCode'], r['plate'], r['station']].where((e) => '${e ?? ''}'.isNotEmpty).join(' · '), style: AppUi.caption),
        Text([
          'Paid by ${r['paidBy'] ?? ''}',
          if (r['fullTank'] == true) 'full tank',
          if (r['odometerKm'] != null) '${r['odometerKm']} km',
          if (lp != null) '${lp.toStringAsFixed(1)} L/100 km',
        ].join(' · '), style: AppUi.caption),
        if (flags.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final f in flags) StatusChip(label: WfFleet.flagText('$f'), tone: ChipTone.warning),
          ]),
        ],
      ]),
    );
  }
}
