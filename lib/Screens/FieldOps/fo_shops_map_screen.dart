// ═══════════════════════════════════════════════════════════════════════════
// fo_shops_map_screen.dart — Shops near me / on the map (v10.0, D-98, MOBILE_API.md §20.2)
// Shop pins with their names and radius circles (green = approved, amber = waiting),
// my position, a list view nearest first; tapping a shop shows a card → shop details.
// The map: POST /maps/open once, flutter_map with our server's OpenStreetMap tiles (v10.4:
// OpenStreetMap only, §23.2).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:get/get.dart';
import 'package:latlong2/latlong.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import 'fo_shop_detail_screen.dart';
import 'fo_visit_form_screen.dart';
import 'fo_widgets.dart';

// UI (15 Oct): map-specific colours kept as named local constants (AppColors is not edited).
const Color _kMapNoteText = Color(0xDD000000); // map-tile attribution note text

class FoShopsMapScreen extends StatefulWidget {
  const FoShopsMapScreen({super.key});
  @override
  State<FoShopsMapScreen> createState() => _FoShopsMapScreenState();
}

class _FoShopsMapScreenState extends State<FoShopsMapScreen> with WfRefreshOnChange<FoShopsMapScreen> {
  // server 1.15.1 (§20.2 shop visibility): the office changed who sees which shop, or a beat
  @override
  Set<String> get refreshTopics => const {'fieldops'};
  @override
  void onServerChange() => _load();

  MapController _map = MapController();
  WfMapSession? _session;
  FoFix? _fix;
  List<Map<String, dynamic>>? _shops;
  Map<String, dynamic>? _selected;
  Object? _error;
  bool _noFix = false;   // Audit (15 Oct): GPS failed — the list is not sorted by distance
  bool _list = false;
  // F1 (test run 1): the map stayed blank until "my location" was tapped (no camera move after the
  // map was ready), or never loaded. Now: centred once ready and again when the position comes;
  // a map with no tile after [_tileWait] offers "Try again" (new map session) and the list.
  int _mapGen = 0;
  bool _mapReady = false, _tilesOk = false, _mapStuck = false;
  Timer? _watch;
  static const Duration _tileWait = Duration(seconds: 15);

  @override
  void initState() {
    super.initState();
    _openMap();
    _load();
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  void _openMap() {
    _watch?.cancel();
    setState(() { _session = null; _mapReady = false; _tilesOk = false; _mapStuck = false; _mapGen++; _map = MapController(); });
    WfMaps.open().then((m) {
      if (!mounted) return;
      setState(() => _session = m);
      _watch = Timer(_tileWait, () { if (mounted && !_tilesOk && !_list) setState(() => _mapStuck = true); });
    });
  }

  Future<void> _load() async {
    try {
      _fix = await FoFix.take();
      _noFix = false;
      if (_mapReady) _recenter();
    } catch (_) {
      _noFix = true;
    }
    try {
      final r = await WfFieldOps.shops(lat: _fix?.lat, lng: _fix?.lng, limit: 1000);
      if (mounted) setState(() { _shops = r; _error = null; });
      if (_mapReady && _fix == null) _recenter();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Refresh: the shops and, when the map is not showing, a new map session.
  Future<void> _refresh() async {
    if (!_tilesOk) _openMap();
    await _load();
  }

  LatLng get _center {
    if (_fix != null) return LatLng(_fix!.lat, _fix!.lng);
    final s = _shops?.where((s) => _pt(s) != null).firstOrNull;
    if (s != null) return _pt(s)!;
    return LatLng(_session?.homeLat ?? 31.5204, _session?.homeLng ?? 74.3587);
  }

  void _recenter() {
    final c = _center;
    try { _map.move(c, 15); } catch (_) {}
  }

  Color _color(Map s) => s['status'] == 'pending' ? AppColors.warning : AppColors.tealLight;

  // Audit 23 Oct (SC-04): coordinates parsed safely; an unlocated shop gets no pin
  static LatLng? _pt(Map s) {
    final la = WfFieldOps.coord(s['latitude']), ln = WfFieldOps.coord(s['longitude']);
    return la == null || ln == null ? null : LatLng(la, ln);
  }

  Widget _osmMap(List<Map<String, dynamic>> allShops) {
    final shops = [for (final s in allShops) if (_pt(s) != null) s];
    // F12: pins at (almost) the same place are shifted so each name can be read
    final steps = foPinSteps([for (final s in shops) (_pt(s)!.latitude, _pt(s)!.longitude)]);
    return FlutterMap(
      key: ValueKey('fo-map-$_mapGen'),
      mapController: _map,
      options: MapOptions(backgroundColor: Colors.transparent, initialCenter: _center, initialZoom: 15,
          onMapReady: () {
            _mapReady = true;
            WidgetsBinding.instance.addPostFrameCallback((_) => _recenter());
          },
          onTap: (_, __) => setState(() => _selected = null)),
      children: [
        TileLayer(
          urlTemplate: _session!.tileUrl,
          tileProvider: NetworkTileProvider(headers: _session!.headers, silenceExceptions: true),
          userAgentPackageName: 'com.metaxperts.gps_workforce',
          maxZoom: 19,
          tileBuilder: (context, tileWidget, tile) {
            if (!_tilesOk && tile.loadFinishedAt != null && !tile.loadError) {
              _tilesOk = true;
              if (_mapStuck) WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) setState(() => _mapStuck = false); });
            }
            return tileWidget;
          },
        ),
        CircleLayer(circles: [
          for (final s in shops)
            CircleMarker(
              point: _pt(s)!,
              radius: (s['radius_m'] as num?)?.toDouble() ?? 100,
              useRadiusInMeter: true,
              color: _color(s).withValues(alpha: 0.10),
              borderColor: _color(s).withValues(alpha: 0.8),
              borderStrokeWidth: 1.5,
            ),
        ]),
        MarkerLayer(markers: [
          for (final (i, s) in shops.indexed)
            Marker(
              point: _pt(s)!,
              width: 150, height: 58, alignment: Alignment.topCenter,
              child: Transform.translate(
                offset: Offset(steps[i] * 18.0, steps[i] * -26.0),
                child: GestureDetector(
                onTap: () => setState(() => _selected = s),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: _color(s), borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.textOnDark, width: 1.5)),
                    child: Text(foName(s), maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: AppColors.textOnDark, fontSize: 10.5, fontWeight: FontWeight.w800)),
                  ),
                  Icon(Icons.location_on_rounded, color: _color(s), size: 30),
                ]),
              )),
            ),
          if (_fix != null)
            Marker(point: LatLng(_fix!.lat, _fix!.lng), width: 22, height: 22,
                child: Container(decoration: BoxDecoration(color: AppColors.info, shape: BoxShape.circle, border: Border.all(color: AppColors.textOnDark, width: 3)))),
        ]),
        if (_session?.note != null)
          Align(alignment: Alignment.bottomLeft, child: Container(
            margin: const EdgeInsets.all(8), padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: AppColors.textOnDark.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(6)),
            child: Text(_session!.note!, style: const TextStyle(fontSize: 11, color: _kMapNoteText)),
          )),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final shops = _shops ?? const <Map<String, dynamic>>[];
    final sel = _selected;
    return Scaffold(
      // v10.11 (run 1 F19): a full-screen map leaves no room for the tall AppBanner, so this is a
      // compact header in the banner's style — brand gradient, 28 px curve and shadow, eyebrow +
      // title, and the banner's frosted buttons — instead of a plain AppBar.
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(76),
        child: Container(
          decoration: BoxDecoration(
            gradient: AppColors.brandGradient,
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
            boxShadow: [BoxShadow(color: AppColors.bannerEnd.withValues(alpha: 0.55), blurRadius: 30, spreadRadius: -22, offset: const Offset(0, 14))],
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
              child: Row(children: [
                const BannerBackButton(),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('FIELD OPS', style: AppUi.eyebrow, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text('Shops near me', style: AppUi.bannerTitle.copyWith(fontSize: 18), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ]),
                ),
                BannerIconButton(icon: _list ? Icons.map_rounded : Icons.list_rounded, tooltip: _list ? 'Map' : 'List',
                    onTap: () => setState(() => _list = !_list)),
                const SizedBox(width: 8),
                BannerIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh', onTap: _refresh),
              ]),
            ),
          ),
        ),
      ),
      body: _list
          ? RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                if (_noFix && _shops != null)
                  const Padding(padding: EdgeInsets.only(bottom: 10), child: AppInfoBanner(icon: Icons.location_off_rounded, tone: InfoTone.warning,
                      message: 'Location unavailable — shops not sorted by distance')),
                // Owner (17 Oct): never an error — saved copy or AppNoDataYet
                if (_error != null && _shops == null)
                  FoNoData(error: _error, what: 'the shops near you', onRefresh: _load)
                else if (_shops == null)
                  const AppLoadingList(count: 4)
                else
                  for (final s in shops) Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppCard(
                      onTap: () async {
                        await Get.to(() => FoShopDetailScreen(shopId: '${s['id']}'));
                        if (mounted) _load();   // 26 Oct (stale-data audit)
                      },
                      child: Row(children: [
                        Icon(Icons.storefront_rounded, color: _color(s)),
                        const SizedBox(width: 10),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(foName(s), style: AppUi.title),
                          Text([s['code'], s['area_name']].where((e) => e != null).join(' · '), style: AppUi.caption),
                        ])),
                        if (s['distance_m'] != null) Text(foDistance(s['distance_m']), style: AppUi.mono.copyWith(fontSize: 13)),
                      ]),
                    ),
                  ),
              ]),
            )
          : Stack(children: [
              const Positioned.fill(child: FoMapLoadingUnderlay()),
              if (_session != null) _osmMap(shops),
              Positioned(top: 12, right: 12, child: FloatingActionButton.small(
                heroTag: 'fo-recenter', backgroundColor: AppColors.cardBg, onPressed: _recenter,
                child: Icon(Icons.my_location_rounded, color: AppColors.tealLight))),
              if (_shops == null && _error == null) const Positioned(top: 70, left: 0, right: 0, child: Center(child: CircularProgressIndicator())),
              if (_mapStuck && sel == null)
                Positioned(left: 12, right: 12, bottom: 16, child: AppCard(
                  lifted: true,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('The map is not showing', style: AppUi.title.copyWith(fontSize: 16)),
                    Text('The internet may be slow. Try again, or see the shops as a list (nearest first).', style: AppUi.caption),
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(child: AppButton(label: 'Show list', kind: AppButtonKind.secondary, height: 44,
                          onPressed: () => setState(() { _list = true; _mapStuck = false; }))),
                      const SizedBox(width: 10),
                      Expanded(child: AppButton(label: 'Try again', icon: Icons.refresh_rounded, height: 44, onPressed: _openMap)),
                    ]),
                  ]),
                )),
              if (sel != null)
                Positioned(left: 12, right: 12, bottom: 16, child: AppCard(
                  lifted: true,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(foName(sel), style: AppUi.title.copyWith(fontSize: 16)),
                    Text([sel['code'], sel['area_name'], if (sel['distance_m'] != null) '${foDistance(sel['distance_m'])} away'].where((e) => e != null).join(' · '),
                        style: AppUi.caption),
                    Text(sel['last_visit'] == null ? 'Never visited' : 'Last visit ${foWhen(sel['last_visit'])}', style: AppUi.caption),
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(child: AppButton(label: 'Details', kind: AppButtonKind.secondary, height: 44,
                          onPressed: () async {
                            await Get.to(() => FoShopDetailScreen(shopId: '${sel['id']}'), preventDuplicates: false);
                            if (mounted) _load();   // 26 Oct (stale-data audit)
                          })),
                      const SizedBox(width: 10),
                      Expanded(child: AppButton(label: 'Log visit', icon: Icons.add_location_alt_rounded, height: 44,
                          onPressed: () async { final ok = await Get.to(() => FoVisitFormScreen(shop: sel), preventDuplicates: false); if (ok == true) _load(); })),
                    ]),
                  ]),
                )),
            ]),
    );
  }
}
