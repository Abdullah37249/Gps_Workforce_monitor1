// ═══════════════════════════════════════════════════════════════════════════
// fleet_hub_screen.dart — Fleet (Fleet §29, GET /fleet/home)
//
// The ONE entry of the module (menu "Fleet", and the "More" sheet). Licence card, current vehicle
// card, actions: Check out / Check in, Fuel (features.fuel), Report defect (features.defects),
// My trips, Fuel history. Offline: the saved home with a banner. A plan 403 → "not in your plan".
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fleet.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_date_fmt.dart';
import '../../ui/app_ui.dart';
import '../../ui/nav_guard.dart';
import 'fleet_defect_screen.dart';
import 'fleet_fuel_history_screen.dart';
import 'fleet_fuel_screen.dart';
import 'fleet_trips_screen.dart';
import 'fleet_vehicle_form_screen.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData;
import 'fleet_widgets.dart';

class FleetHubScreen extends StatefulWidget {
  const FleetHubScreen({super.key});
  @override
  State<FleetHubScreen> createState() => _FleetHubScreenState();
}

class _FleetHubScreenState extends State<FleetHubScreen> with WidgetsBindingObserver, WfRefreshOnChange<FleetHubScreen> {
  // 26 Oct (stale-data audit): a vehicle assigned / taken back, or Fuel / Defects switched, shows up
  @override
  Set<String> get refreshTopics => const {'fleet', 'features'};
  @override
  void onServerChange() => _load();

  Map<String, dynamic>? _home;
  Object? _error;
  List<String> _refused = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // 26 Oct (stale-data audit): back on screen → the vehicle / checkout as the server has them now
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    await WfFieldOps.syncQueue();
    final refused = await WfFieldOps.takeRefused();
    try {
      final h = await WfFleet.home();
      if (mounted) setState(() { _home = h; _error = null; if (refused.isNotEmpty) _refused = refused; });
    } catch (e) {
      final cached = WfFleet.disabled(e) ? null : await WfFleet.cachedHome();
      if (mounted) {
        setState(() {
          _home = cached == null ? null : {...cached, '_cached': true};
          _error = cached == null ? e : null;
          if (refused.isNotEmpty) _refused = refused;
        });
      }
    }
  }

  Future<void> _open(Widget screen) async {
    final opened = NavGuard.to(() => screen, key: screen.runtimeType.toString());
    if (opened == null) return;
    await opened;
    _load();
  }

  bool _feature(String k) => (_home?['features'] as Map?)?[k] == true;

  @override
  Widget build(BuildContext context) {
    final h = _home;
    final off = WfFleet.disabled(_error ?? '');
    return BannerScaffold(
      banner: AppBanner(eyebrow: 'FLEET', title: 'My vehicle',
          subtitle: h == null ? null : 'Today · ${AppDateFmt.calendarDate(h['today'])}', leading: const BannerBackButton()),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; outside the plan said neutrally
        if (_error != null)
          off
              ? const AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not in your plan', message: 'Fleet is not in your company’s plan.')
              : FoNoData(error: _error, what: 'your vehicle', onRefresh: _load)
        else if (h == null)
          const AppLoadingList(count: 3)
        else ...[
          if (h['_cached'] == true) const FleetCachedBanner(),
          ValueListenableBuilder<int>(
            valueListenable: WfFieldOps.queued,
            builder: (_, n, __) => n == 0
                ? const SizedBox.shrink()
                : AppInfoBanner(icon: Icons.schedule_send_rounded, tone: InfoTone.info,
                    message: n == 1 ? '1 item is waiting to be sent.' : '$n items are waiting to be sent.', actionLabel: 'Send now', onAction: _load),
          ),
          for (final m in _refused) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: 'Not accepted: $m'),
          _licenceCard(h['licence'] is Map ? h['licence'] as Map : null),
          _vehicleCard(h),
          ..._actions(h),
        ],
      ],
    );
  }

  Widget _licenceCard(Map? l) {
    final state = WfFleet.licenceState(l, DateTime.now());
    final classes = l?['classes'] is List ? (l!['classes'] as List).join(', ') : '';
    return SectionCard(title: 'Driving licence', trailing: switch (state) {
      'valid' => const StatusChip(label: 'Valid', tone: ChipTone.success),
      'expired' => const StatusChip(label: 'Expired', tone: ChipTone.danger),
      _ => const StatusChip(label: 'Not on record', tone: ChipTone.warning),
    }, children: [
      if (l == null)
        Text('No licence on record. Ask your office to add it before you take a vehicle.', style: AppUi.caption)
      else ...[
        FleetKv('Number', '${l['number'] ?? ''}'),
        FleetKv('Expires', AppDateFmt.calendarDate(l['expires_on'])),
        if (classes.isNotEmpty) FleetKv('Classes', classes),
        if (state == 'expired')
          const AppInfoBanner(icon: Icons.warning_amber_rounded, tone: InfoTone.danger,
              message: 'Your licence has expired. You cannot check out a vehicle until it is renewed.'),
      ],
    ]);
  }

  Widget _vehicleCard(Map<String, dynamic> h) {
    final v = h['vehicle'] is Map ? h['vehicle'] as Map : null;
    final out = h['checkout'] is Map;
    if (v == null) {
      return SectionCard(title: 'Vehicle', children: [Text('No vehicle', style: AppUi.caption)]);
    }
    final started = DateTime.tryParse('${v['started_at'] ?? ''}');
    return SectionCard(
      title: 'Vehicle',
      trailing: StatusChip(label: out ? 'Checked out' : (v['kind'] == 'pool' ? 'Pool' : 'Assigned'),
          tone: out ? ChipTone.info : ChipTone.neutral),
      children: [
        Row(children: [
          const IconTile(icon: Icons.local_shipping_rounded, size: 42),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${v['plate'] ?? v['code'] ?? ''}', style: AppUi.title),
            Text([v['code'], v['name']].where((e) => '${e ?? ''}'.isNotEmpty).join(' · '), style: AppUi.caption),
          ])),
        ]),
        Column(children: [
          FleetKv('Type', '${v['type_name'] ?? ''}'),
          FleetKv('Fuel', '${v['fuel_type'] ?? ''}'),
          FleetKv('Odometer', v['currentKm'] == null ? '' : '${v['currentKm']} km'),
          if (started != null) FleetKv('Since', AppDateFmt.dateTime(started)),
        ]),
      ],
    );
  }

  List<Widget> _actions(Map<String, dynamic> h) {
    final out = h['checkout'] is Map;
    return [
      if (!out)
        AppButton(label: 'Check out', icon: Icons.key_rounded,
            onPressed: () => _open(FleetVehicleFormScreen(checkin: false, home: h)))
      else
        AppButton(label: 'Check in', icon: Icons.assignment_turned_in_rounded,
            onPressed: () => _open(FleetVehicleFormScreen(checkin: true, home: h))),
      const SizedBox(height: 10),
      Row(children: [
        if (_feature('fuel'))
          Expanded(child: AppButton(label: 'Fuel', icon: Icons.local_gas_station_rounded, kind: AppButtonKind.secondary,
              onPressed: () => _open(FleetFuelScreen(home: h)))),
        if (_feature('fuel') && _feature('defects')) const SizedBox(width: 10),
        if (_feature('defects'))
          Expanded(child: AppButton(label: 'Report defect', icon: Icons.build_circle_rounded, kind: AppButtonKind.secondary,
              onPressed: () => _open(FleetDefectScreen(home: h)))),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: AppButton(label: 'My trips', icon: Icons.route_rounded, kind: AppButtonKind.ghost,
            onPressed: () => _open(const FleetTripsScreen()))),
        const SizedBox(width: 10),
        Expanded(child: AppButton(label: 'Fuel history', icon: Icons.history_rounded, kind: AppButtonKind.ghost,
            onPressed: () => _open(const FleetFuelHistoryScreen()))),
      ]),
    ];
  }
}
