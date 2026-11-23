// ═══════════════════════════════════════════════════════════════════════════
// fo_shop_picker_screen.dart — Log visit, step 1: choose the shop (v10.0, D-98, §20.3)
// v10.1 (D-99): today's planned shops not visited yet first ("Planned today", route order),
// then the others nearest first (GET /field-ops/shops?lat&lng), search by name / code / owner / phone,
// each with its distance and the allowed distance (radius + tolerance). Offline: the
// last downloaded list, sorted by distance on the phone.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import '../../Services/wf_usage.dart';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_add_shop_screen.dart';
import 'fo_visit_form_screen.dart';
import 'fo_widgets.dart';

class FoShopPickerScreen extends StatefulWidget {
  const FoShopPickerScreen({super.key});
  @override
  State<FoShopPickerScreen> createState() => _FoShopPickerScreenState();
}

class _FoShopPickerScreenState extends State<FoShopPickerScreen> with WfRefreshOnChange<FoShopPickerScreen> {
  // server 1.15.1 (§20.2 shop visibility): the office changed who sees which shop, or a beat
  @override
  Set<String> get refreshTopics => const {'fieldops'};
  @override
  void onServerChange() => _load();

  FoFix? _fix;
  String _q = '';
  List<Map<String, dynamic>>? _rows;
  List<Map> _planned = const [];   // v10.1: today's plan, not visited yet
  Object? _error;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      _fix = await FoFix.take();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
    await _load();
  }

  Future<void> _load() async {
    try {
      final plan = await WfFieldOps.plan().catchError((_) => <String, dynamic>{});
      final planned = ((plan['shops'] as List?) ?? const []).cast<Map>().where((p) => p['visited'] != true).toList();
      final r = await WfFieldOps.shops(lat: _fix?.lat, lng: _fix?.lng, q: _q);
      if (mounted) setState(() { _rows = r; _planned = planned; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Set<String> get _plannedIds => {for (final p in _planned) '${p['shop_id']}'};

  /// Planned shops (route order) as picker rows; the server row is used when the list has it (distance, last visit).
  List<Map<String, dynamic>> _plannedShown(List<Map<String, dynamic>> rows) {
    final byId = {for (final r in rows) '${r['id']}': r};
    final q = _q.toLowerCase();
    return [
      for (final p in _planned)
        if (q.isEmpty || '${p['name']} ${p['code']}'.toLowerCase().contains(q))
          {...WfFieldOps.planShop(p), ...?byId['${p['shop_id']}'], 'plan_position': p['position']},
    ];
  }

  Future<void> _visit(Map<String, dynamic> s) async {
    WfUsage.note('shop_pick');   // Phase D (28 Oct)
    final done = await Get.to(() => FoVisitFormScreen(shop: s), preventDuplicates: false);
    if (done == true && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'LOG VISIT', title: 'Choose the shop',
          subtitle: _fix == null ? 'Getting your location…' : 'Nearest first · GPS accuracy ${_fix!.accuracy.round()} m'),
      onRefresh: _start,
      children: [
        TextField(
          onChanged: (v) {
            _q = v.trim();
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 350), _load);
          },
          decoration: fieldDecoration('Search shop, owner, phone…', suffix: const Icon(Icons.search_rounded)),
        ),
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet (a GPS problem stays an instruction)
        if (_error is FoFixError && rows == null)
          AppEmptyState(icon: Icons.location_off_rounded, title: 'Location needed', message: '$_error',
              actionLabel: 'Try again', onAction: _start)
        else if (_error != null && rows == null)
          FoNoData(error: _error, what: 'the shops', onRefresh: _start)
        else if (rows == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          AppEmptyState(icon: Icons.storefront_rounded, title: 'No shop found', message: 'Add the shop first, then log the visit.',
              actionLabel: 'Add shop', onAction: () async { await Get.to(() => const FoAddShopScreen()); _load(); })
        else ...[
          // v10.1 (D-99): planned today, not done yet, in route order (matching the search)
          if (_plannedShown(rows).isNotEmpty) ...[
            Text('PLANNED TODAY', style: AppUi.overline),
            for (final s in _plannedShown(rows)) _ShopTile(s: s, planned: true, accuracy: _fix?.accuracy, onTap: () => _visit(s)),
            Text('OTHER SHOPS · NEAREST FIRST', style: AppUi.overline),
          ],
          for (final s in rows.where((r) => !_plannedIds.contains('${r['id']}'))) _ShopTile(s: s, accuracy: _fix?.accuracy, onTap: () => _visit(s)),
        ],
      ],
    );
  }
}

class _ShopTile extends StatelessWidget {
  final Map<String, dynamic> s;
  final VoidCallback onTap;
  final bool planned;
  final double? accuracy;   // build 97: this fix's accuracy (the allowed distance as the server judges it)
  const _ShopTile({required this.s, required this.onTap, this.planned = false, this.accuracy});
  @override
  Widget build(BuildContext context) {
    final d = (s['distance_m'] as num?)?.toDouble();
    final allowed = foListAllowed(s, accuracy);
    final inside = d != null && allowed != null && d <= allowed;
    return AppCard(
      onTap: onTap,
      child: Row(children: [
        if (planned)
          Container(
            width: 40, height: 40, alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.warningBg, borderRadius: BorderRadius.circular(12)),
            child: Text('${s['plan_position'] ?? ''}', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.warning)),
          )
        else
        IconTile(icon: Icons.storefront_rounded, size: 40,
            color: s['status'] == 'pending' ? AppColors.warning : AppColors.tealLight,
            background: s['status'] == 'pending' ? AppColors.warningBg : AppColors.tealSurface),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(foName(s), maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.title),
          Text([s['code'], s['area_name'], s['owner_name']].where((e) => e != null && '$e'.isNotEmpty).join(' · '),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.caption),
          if (s['my_last_visit'] != null) Text('My last visit ${foWhen(s['my_last_visit'])}', style: AppUi.caption.copyWith(fontSize: 11.5)),
          if (s['status'] == 'pending') const Padding(padding: EdgeInsets.only(top: 4),
              child: StatusChip(label: 'Waiting for approval', tone: ChipTone.warning, icon: Icons.hourglass_top_rounded)),
        ])),
        if (d != null) ...[
          const SizedBox(width: 10),
          // Fixed-width trailing column: the left text ellipsizes and never runs into it.
          SizedBox(
            width: 86,
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(foDistance(d), maxLines: 1,
                    style: AppUi.mono.copyWith(fontSize: 14, color: inside ? AppColors.success : AppColors.warning)),
              ),
              if (allowed != null)
                // F10: "allowed", not "within" (a shop 950 km away is not within 130 m)
                Text('allowed ${foDistance(allowed)}', maxLines: 1, overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right, style: AppUi.caption.copyWith(fontSize: 11)),
            ]),
          ),
        ],
      ]),
    );
  }
}
