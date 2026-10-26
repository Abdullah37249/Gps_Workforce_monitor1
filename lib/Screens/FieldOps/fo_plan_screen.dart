// ═══════════════════════════════════════════════════════════════════════════
// fo_plan_screen.dart — Today's plan (v10.1, D-99, MOBILE_API.md §20.5)
//
// GET /field-ops/plan?date= : the shops of my beats for the day in route order. Done shops
// are ticked with the visit time; the others show their distance and "Log visit" (the visit
// form for that shop). The date goes back in time only (no future dates). "Show on map":
// numbered pins in route order joined by a line (OpenStreetMap only, v10.4). On a weekly off, holiday or leave the plan is empty with the reason.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:get/get.dart';
import 'package:latlong2/latlong.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_my_visits_screen.dart';
import 'fo_shop_detail_screen.dart';
import 'fo_stock_widgets.dart';
import 'fo_visit_form_screen.dart';
import 'fo_widgets.dart';

class FoPlanScreen extends StatefulWidget {
  const FoPlanScreen({super.key});
  @override
  State<FoPlanScreen> createState() => _FoPlanScreenState();
}

class _FoPlanScreenState extends State<FoPlanScreen> with WfRefreshOnChange<FoPlanScreen> {
  // server batch: fo_beat_assigned / changed / ended refresh the beats
  @override
  Set<String> get refreshTopics => const {'fieldops'};
  @override
  void onServerChange() => _load();

  DateTime _date = foToday();
  // 26 Oct (stale-data audit): follows the new day (app open overnight) until the employee picks a date
  bool _followToday = true;
  Map<String, dynamic>? _r;
  FoFix? _fix;
  Object? _error;
  bool _loading = true;

  bool get _isToday => _date == foToday();

  @override
  void initState() {
    super.initState();
    _load();
    () async {
      try {
        final f = await FoFix.take();
        if (mounted) setState(() => _fix = f);
      } catch (_) {}
    }();
  }

  int _gen = 0;   // Audit 23 Oct (F1-02): only the newest date's reply is shown

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() { _loading = true; if (_followToday) _date = foToday(); });
    try {
      final r = await WfFieldOps.plan(_isToday ? null : _date);
      if (mounted && gen == _gen) setState(() { _r = r; _error = null; _loading = false; });
    } catch (e) {
      if (mounted && gen == _gen) setState(() { _error = e; _loading = false; });
    }
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(foToday().year - 1), lastDate: foToday());
    if (d == null) return;
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() { _date = d; _followToday = d == foToday(); _r = null; });
    _load();
  }

  // Audit (15 Oct): a shop without coordinates shows no distance instead of crashing
  double? _dist(Map p) {
    final la = p['latitude'], lo = p['longitude'];
    if (_fix == null || la is! num || lo is! num) return null;
    return WfFieldOps.distanceM(_fix!.lat, _fix!.lng, la.toDouble(), lo.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final shops = ((r?['shops'] as List?) ?? const []).cast<Map>();
    final off = r?['off']?.toString();
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: _isToday ? "Today's plan" : 'Plan', subtitle: foDay(_date),
          action: BannerIconButton(icon: Icons.calendar_month_rounded, tooltip: 'Choose a day', onTap: _pickDate)),
      onRefresh: _load,
      bottomBar: shops.isEmpty ? null : AppBottomBar(child: AppButton(label: 'Show on map', icon: Icons.route_rounded, kind: AppButtonKind.secondary,
          onPressed: () => Get.to(() => FoPlanMapScreen(shops: shops, date: _date), preventDuplicates: false))),
      children: [
        StatStrip(items: [
          StatItem('${r?['planned'] ?? '–'}', 'Planned'),
          StatItem('${r?['visited'] ?? '–'}', 'Visited', color: AppColors.success),
          StatItem(r?['coverage'] == null ? '–' : '${r!['coverage']}%', 'Coverage'),
          StatItem('${r?['unplanned'] ?? '–'}', 'Unplanned'),
        ]),
        if (r?['offline'] == true)
          AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning, message: '${netOfflineLabel()} — showing the plan as last downloaded.'),
        // F14: unplanned visits are not plan rows — they open in My visits for this day
        if ((int.tryParse('${r?['unplanned'] ?? 0}') ?? 0) > 0)
          AppInfoBanner(icon: Icons.fact_check_rounded, tone: InfoTone.info,
              message: '${foCount(r!['unplanned'], 'visit')} to shops outside the plan on this day.',
              actionLabel: 'See them',
              onAction: () => Get.to(() => FoMyVisitsScreen(from: _date, to: _date), preventDuplicates: false)),
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && r == null)
          FoNoData(error: _error, what: 'your plan', onRefresh: _load)
        else if (_loading && r == null)
          const AppLoadingList(count: 4)
        else if (off != null && off.isNotEmpty)
          AppEmptyState(icon: Icons.beach_access_rounded, title: 'No visits planned', message: off)
        else if (shops.isEmpty)
          const AppEmptyState(icon: Icons.route_rounded, title: 'No plan for this day', message: 'Your office has not planned shops for you on this day.')
        else
          for (final p in shops) _PlanTile(p: p, distance: _isToday ? _dist(p) : null, canVisit: _isToday, onVisit: () async {
            final ok = await Get.to(() => FoVisitFormScreen(shop: WfFieldOps.planShop(p)), preventDuplicates: false);
            if (ok == true) _load();
          }, onOpen: () async {
            // 26 Oct (stale-data audit): a visit logged from the shop page ticks the plan on return
            await Get.to(() => FoShopDetailScreen(shopId: '${p['shop_id']}'));
            if (mounted) _load();
          }),
      ],
    );
  }
}

class _PlanTile extends StatelessWidget {
  final Map p;
  final double? distance;
  final bool canVisit;
  final VoidCallback onVisit, onOpen;
  const _PlanTile({required this.p, required this.distance, required this.canVisit, required this.onVisit, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final done = p['visited'] == true;
    return AppCard(
      onTap: onOpen,
      color: done ? AppColors.successBg.withValues(alpha: 0.5) : null,
      child: Row(children: [
        Container(
          width: 30, height: 30, alignment: Alignment.center,
          decoration: BoxDecoration(color: done ? AppColors.success : AppColors.tealSurface, shape: BoxShape.circle),
          child: done
              ? const Icon(Icons.check_rounded, color: Colors.white, size: 18)
              : Text('${p['position'] ?? ''}', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.tealLight)),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // F14: two lines before the text is cut (the full text is on the shop page)
          Text(foName(p), maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.title),
          Text([p['code'], p['area_name'], p['beat_name']].where((e) => e != null && '$e'.isNotEmpty).join(' · '),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption),
          if (done) Text('Visited ${foWhen(p['visitedAt'])}', style: AppUi.caption.copyWith(color: AppColors.success, fontWeight: FontWeight.w700)),
          // Distance on its own line under the address, so nothing is squeezed.
          if (!done && distance != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.near_me_rounded, size: 13, color: AppColors.tealLight),
                const SizedBox(width: 4),
                Text(foDistance(distance), style: AppUi.mono.copyWith(fontSize: 12.5, color: AppColors.tealLight)),
              ]),
            ),
        ])),
        if (!done && canVisit) ...[
          const SizedBox(width: 10),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.tealLight, shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(horizontal: 14), visualDensity: VisualDensity.compact),
            onPressed: onVisit, child: const Text('Log visit')),
        ],
      ]),
    );
  }
}

/// The plan on the map: numbered pins in route order joined by a line.
class FoPlanMapScreen extends StatefulWidget {
  final List<Map> shops;
  final DateTime date;
  const FoPlanMapScreen({super.key, required this.shops, required this.date});
  @override
  State<FoPlanMapScreen> createState() => _FoPlanMapScreenState();
}

class _FoPlanMapScreenState extends State<FoPlanMapScreen> {
  final MapController _map = MapController();
  WfMapSession? _session;
  // Field Ops (16 Oct): road route from our server (OSM routing), cached per stop list.
  static final Map<String, WfRoute> _routeCache = {};
  WfRoute? _route;
  bool _routeFailed = false;
  String? _routeKey;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _openMap();
    _scheduleRoute();
  }

  @override
  void didUpdateWidget(covariant FoPlanMapScreen old) {
    super.didUpdateWidget(old);
    _scheduleRoute();   // Field Ops (16 Oct): stops or their order changed → new route (same key = no call)
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  // Field Ops (16 Oct): debounced so a burst of changes makes one call; the key stops repeats.
  void _scheduleRoute() {
    final pts = FoPlanRoute.capPoints(_pts);
    final key = FoPlanRoute.key(pts);
    if (key == _routeKey) return;
    _routeKey = key;
    _debounce?.cancel();
    final cached = _routeCache[key];
    if (cached != null || pts.length < 2) {
      _route = cached;   // called from initState/didUpdateWidget: a build follows anyway
      _routeFailed = false;
      return;
    }
    _route = null;
    _routeFailed = false;
    _debounce = Timer(const Duration(milliseconds: 600), () => _fetchRoute(pts, key));
  }

  Future<void> _fetchRoute(List<List<double>> pts, String key) async {
    WfRoute? r;
    try {
      // Field Ops (16 Oct): our server's /geo/directions only, never Google or public OSRM.
      r = await WfGeo.directions(pts, mode: 'driving');
    } catch (e) {
      debugPrint('⚠️ [FoPlanMap] directions: $e');
    }
    if (!mounted || key != _routeKey) return;   // a newer stop list took over
    final failed = FoPlanRoute.useStraightLine(r);
    if (!failed) _routeCache[key] = r!;
    setState(() { _route = failed ? null : r; _routeFailed = failed; });
  }

  void _openMap() {
    setState(() => _session = null);
    WfMaps.open().then((m) { if (mounted) setState(() => _session = m); });
  }

  // Audit (15 Oct): shops without coordinates are left off the map
  List<Map> get _located => [for (final p in widget.shops) if (p['latitude'] is num && p['longitude'] is num) p];
  List<List<double>> get _pts => [for (final p in _located) [(p['latitude'] as num).toDouble(), (p['longitude'] as num).toDouble()]];

  // Field Ops (16 Oct): estimate only when the reply has it; the fallback says so plainly.
  String? get _routeLabel => _route != null
      ? FoPlanRoute.estimateLabel(_route!.distanceM, _route!.durationS)
      : _routeFailed ? FoPlanRoute.unavailableLabel : null;

  void _fit() {
    final pts = _pts;
    if (pts.isEmpty) return;
    try {
      _map.fitCamera(CameraFit.coordinates(coordinates: [for (final q in pts) LatLng(q[0], q[1])], padding: const EdgeInsets.all(48)));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final pts = _pts;
    return Scaffold(
      appBar: AppBar(title: Text('Plan · ${foDay(widget.date)}'), foregroundColor: Colors.white,
          backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent, elevation: 0, scrolledUnderElevation: 0,
          titleTextStyle: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2),
          flexibleSpace: Container(decoration: const BoxDecoration(
              gradient: AppColors.brandGradient, borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)))),
          actions: [IconButton(tooltip: 'Fit', icon: const Icon(Icons.fit_screen_rounded), onPressed: _fit)]),
      body: Stack(children: [
        const Positioned.fill(child: FoMapLoadingUnderlay()),
        if (_session != null && pts.isEmpty)
          const Center(child: Text('No location for these shops'))
        else if (_session != null)
          FlutterMap(
            mapController: _map,
            options: MapOptions(backgroundColor: Colors.transparent, initialCenter: LatLng(pts.first[0], pts.first[1]), initialZoom: 14,
                onMapReady: () => WidgetsBinding.instance.addPostFrameCallback((_) => _fit())),
            children: [
              TileLayer(urlTemplate: _session!.tileUrl, tileProvider: NetworkTileProvider(headers: _session!.headers, silenceExceptions: true),
                  userAgentPackageName: 'com.metaxperts.gps_workforce', maxZoom: 19),
              PolylineLayer(polylines: [
                // Field Ops (16 Oct): road geometry when we have it, else a dashed straight line through the stops.
                if (_route != null)
                  Polyline(points: [for (final q in _route!.path) LatLng(q[0], q[1])], color: AppColors.tealLight.withValues(alpha: 0.85), strokeWidth: 4)
                else
                  Polyline(points: [for (final q in pts) LatLng(q[0], q[1])], color: AppColors.tealLight.withValues(alpha: 0.8), strokeWidth: 3,
                      pattern: StrokePattern.dashed(segments: const [10, 8])),
              ]),
              MarkerLayer(markers: [
                for (final p in _located)
                  Marker(
                    point: LatLng((p['latitude'] as num).toDouble(), (p['longitude'] as num).toDouble()),
                    width: 150, height: 52, alignment: Alignment.topCenter,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(6), border: Border.all(color: AppColors.border)),
                        child: Text(foName(p), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        width: 26, height: 26, alignment: Alignment.center,
                        decoration: BoxDecoration(color: p['visited'] == true ? AppColors.success : AppColors.warning, shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2)),
                        child: p['visited'] == true
                            ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
                            : Text('${p['position']}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
                      ),
                    ]),
                  ),
              ]),
              if (_routeLabel != null)
                Align(alignment: Alignment.topCenter, child: Container(
                  margin: const EdgeInsets.all(8), padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.94), borderRadius: BorderRadius.circular(8)),
                  child: Text(_routeLabel!, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.black87)),
                )),
              if (_session?.note != null)
                Align(alignment: Alignment.bottomLeft, child: Container(
                  margin: const EdgeInsets.all(8), padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(6)),
                  child: Text(_session!.note!, style: const TextStyle(fontSize: 11, color: Colors.black87)),
                )),
            ],
          ),
      ]),
    );
  }
}
