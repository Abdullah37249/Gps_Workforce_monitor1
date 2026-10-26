// ═══════════════════════════════════════════════════════════════════════════
// field_ops_hub_screen.dart — Field Operations (v10.0, D-98, MOBILE_API.md §20.1)
//
// The ONE menu entry of the module (the owner: the menu is long enough). It opens this
// page of cards; every Field Operations screen opens from here:
//   Today's plan (v10.1, D-99) · Log visit · Add shop · My visits · Shops near me / on map ·
//   My shops · My summary
// Badges from GET /field-ops/home (counts); items made offline are sent from here too.
// ═══════════════════════════════════════════════════════════════════════════
import '../../Services/wf_api.dart';
import '../../Services/wf_refresh.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fo_stock.dart';
import '../../ui/app_ui.dart';
import 'fo_add_shop_screen.dart';
import 'fo_my_shops_screen.dart';
import 'fo_my_visits_screen.dart';
import 'fo_orders_screen.dart';
import 'fo_plan_screen.dart';
import 'fo_shop_picker_screen.dart';
import 'fo_shops_map_screen.dart';
import 'fo_stock_screen.dart';
import 'fo_summary_screen.dart';
import 'fo_widgets.dart';
import '../../ui/nav_guard.dart';

class FieldOpsHubScreen extends StatefulWidget {
  const FieldOpsHubScreen({super.key});
  @override
  State<FieldOpsHubScreen> createState() => _FieldOpsHubScreenState();
}

class _FieldOpsHubScreenState extends State<FieldOpsHubScreen> with WfRefreshOnChange<FieldOpsHubScreen>, WidgetsBindingObserver {
  // Owner (17 Oct): reloads when HR changes this; closes when the company switches Field operations off
  @override
  Set<String> get refreshTopics => const {'fieldops', 'features'};
  @override
  void onServerChange() async {
    if (!(await WfFeatures.on('fieldOps'))) {
      if (mounted) WfRefresh.closeTurnedOff(context, 'Field operations');
      return;
    }
    if (mounted) _load();
  }

  Map<String, dynamic>? _home;
  Object? _error;
  List<String> _refused = const [];
  bool _stockOn = false, _ordersOn = false;   // v10.10 (§20.6–20.8)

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

  // 26 Oct (stale-data audit): back to the app (e.g. the next morning) → today's counts and date again
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) _load();
  }

  Future<void> _load() async {
    // what was made offline goes first, so the counts include it
    await WfFieldOps.syncQueue();
    final refused = await WfFieldOps.takeRefused();
    try {
      final h = await WfFieldOps.home();
      final st = await WfFoStock.stockOn();
      final or = await WfFoStock.ordersOn();
      if (mounted) setState(() { _home = h; _stockOn = st; _ordersOn = or; _error = null; if (refused.isNotEmpty) _refused = refused; });
      // test run 1 #11: shops, plan, catalogue and stock saved now, so the first visit works offline
      if (h['offline'] != true) unawaited(WfFieldOps.warmCache(force: true, homeFresh: true));
    } catch (e) {
      // 26 Oct (stale-data audit): the saved copy only offline, and marked so; a refusal shows the quiet
      // "Not available" / "No data yet" (FoNoData) instead of old counts as if all were normal
      final cached = WfFieldOps.isOffline(e) ? await WfFieldOps.cachedHome() : null;
      final st = await WfFoStock.stockOn();
      final or = await WfFoStock.ordersOn();
      if (mounted) {
        setState(() {
          _stockOn = st; _ordersOn = or;
          if (cached != null) _home = {...cached, 'offline': true};
          _error = cached == null ? e : null;
          if (refused.isNotEmpty) _refused = refused;
        });
      }
    }
  }

  Future<void> _open(Widget screen) async {
    final r = NavGuard.to(() => screen, key: screen.runtimeType.toString());
    if (r == null) return;   // double tap: already opening
    await r;
    _load();
  }

  int _n(String k) => int.tryParse('${(_home?['counts'] as Map?)?[k] ?? 0}') ?? 0;
  String? get _planOff {
    final v = (_home?['counts'] as Map?)?['plan_off'];
    return v == null || '$v'.isEmpty ? null : '$v';
  }

  @override
  Widget build(BuildContext context) {
    final h = _home;
    final offline = h?['offline'] == true;
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'FIELD OPERATIONS',
        title: 'Shops & visits',
        subtitle: h == null ? null : 'Today · ${foDay(foToday())}',
        leading: const BannerBackButton(),
      ),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — saved copy, AppNoDataYet, or a neutral "Not available"
        if (_error != null)
          FoNoData(error: _error, what: 'your shops and visits', onRefresh: _load)
        else if (h == null)
          const AppLoadingList(count: 3)
        else ...[
          StatStrip(items: [
            StatItem('${_n('visits_today')}', 'Visits today'),
            StatItem('${_n('shops_today')}', 'Shops today'),
            StatItem('${_n('flagged_today')}', 'Flagged', color: _n('flagged_today') > 0 ? AppColors.warning : null),
          ]),
          if (offline)
            const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
                message: 'You are offline. Visits and shops you save now are kept on this phone and sent when you are online.'),
          ValueListenableBuilder<int>(
            valueListenable: WfFieldOps.queued,
            builder: (_, n, __) => n == 0
                ? const SizedBox.shrink()
                : AppInfoBanner(icon: Icons.schedule_send_rounded, tone: InfoTone.info,
                    message: n == 1 ? '1 item is waiting to be sent.' : '$n items are waiting to be sent.',
                    actionLabel: 'Send now', onAction: _load),
          ),
          for (final m in _refused)
            AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: 'Not accepted: $m'),
          _grid([
            // v10.1 (D-99): first card — badge "visited / planned", or why nothing is planned
            _HubCard(icon: Icons.route_rounded, title: "Today's plan",
                caption: _planOff != null ? _planOff! : _n('plan_planned') == 0 ? 'No shops planned today' : 'Shops to visit in order',
                badgeText: _planOff != null ? 'Off' : _n('plan_planned') > 0 ? '${_n('plan_visited')}/${_n('plan_planned')}' : null,
                warn: _planOff == null && _n('plan_planned') > 0 && _n('plan_visited') < _n('plan_planned'),
                onTap: () => _open(const FoPlanScreen())),
            _HubCard(icon: Icons.add_location_alt_rounded, title: 'Log visit', caption: 'Pick the shop, take the photo',
                badge: _n('visits_today'), onTap: () => _open(const FoShopPickerScreen())),
            _HubCard(icon: Icons.add_business_rounded, title: 'Add shop', caption: 'Register a new shop',
                badge: _n('added_today'), onTap: () => _open(const FoAddShopScreen())),
            _HubCard(icon: Icons.fact_check_rounded, title: 'My visits', caption: 'By date, with flags',
                badge: _n('flagged_today'), warn: true, onTap: () => _open(const FoMyVisitsScreen())),
            _HubCard(icon: Icons.map_rounded, title: 'Shops near me', caption: 'On the map, nearest first',
                onTap: () => _open(const FoShopsMapScreen())),
            _HubCard(icon: Icons.storefront_rounded, title: 'My shops', caption: 'Shops I added, approvals',
                badge: _n('my_pending'), warn: true, onTap: () => _open(const FoMyShopsScreen())),
            if (_stockOn)
              _HubCard(icon: Icons.inventory_2_rounded, title: 'My stock', caption: 'What I hold, stock on its way',
                  badge: _n('stock_to_receive'), warn: true, onTap: () => _open(const FoStockScreen())),
            if (_ordersOn)
              _HubCard(icon: Icons.receipt_long_rounded, title: 'My orders', caption: 'Orders I booked',
                  badge: _n('orders_waiting'), onTap: () => _open(const FoMyOrdersScreen())),
            _HubCard(icon: Icons.insights_rounded, title: 'My summary', caption: 'This period vs before',
                onTap: () => _open(const FoSummaryScreen())),
          ]),
          // Room so the last card clears the lifted list edge and the system bar.
          const SizedBox(height: 48),
        ],
      ],
    );
  }

  // Owner (17 Oct): tiles as tall as their content on every phone, never width-sized
  Widget _grid(List<Widget> cards) => AppGrid(columns: 2, children: cards);
}

class _HubCard extends StatelessWidget {
  final IconData icon;
  final String title, caption;
  final int badge;
  final String? badgeText;   // v10.1: e.g. "3/8" (wins over [badge])
  final bool warn;
  final VoidCallback onTap;
  const _HubCard({required this.icon, required this.title, required this.caption, required this.onTap, this.badge = 0, this.badgeText, this.warn = false});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          IconTile(icon: icon, size: 50),
          const SizedBox(width: 6),
          // owner (17 Oct): the badge shrinks on a narrow tile instead of overflowing
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: badgeText != null || badge > 0
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(color: warn ? AppColors.warningBg : AppColors.tealDarkLt, borderRadius: BorderRadius.circular(999)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 6, height: 6, decoration: BoxDecoration(color: warn ? AppColors.warning : AppColors.tealLight, shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      Text(badgeText ?? '$badge', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: warn ? AppColors.warning : AppColors.mintText)),
                    ]),
                  ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ]),
        const Spacer(),
        Text(title, style: AppUi.title.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.2)),
        const SizedBox(height: 2),
        Text(caption, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption.copyWith(fontSize: 11.5)),
      ]),
    );
  }
}
