// ═══════════════════════════════════════════════════════════════════════════
// crm_products_screen.dart — Products (v10.9, CRM 2, MOBILE_API.md §25.8)
//   the company's active products with today's price (company currency decimals); read-only —
//   products and prices are kept in the portal. Kept on the phone for offline look-up.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_crm.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_widgets.dart';

class CrmProductsScreen extends StatefulWidget {
  const CrmProductsScreen({super.key});
  @override
  State<CrmProductsScreen> createState() => _CrmProductsScreenState();
}

class _CrmProductsScreenState extends State<CrmProductsScreen> {
  String _q = '';
  Timer? _debounce;
  Map<String, dynamic>? _data;
  dynamic _currency;
  Object? _error;

  @override
  void initState() {
    super.initState();
    // 26 Oct (stale-data audit): the kept currency at once, then the fresh /crm/home's
    crmHomeLive((h) { if (mounted && h != null) setState(() => _currency = h['currency'] ?? _currency); });
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  int _req = 0;   // Audit (15 Oct): only the latest search/tab answer is shown (a slow older one is ignored)

  Future<void> _load() async {
    final req = ++_req;
    try {
      final d = await WfCrm.products(q: _q);
      if (mounted && req == _req) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _data == null ? const <Map<String, dynamic>>[] : WfCrm.items(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'Products', subtitle: "Today's prices"),
      onRefresh: _load,
      children: [
        TextField(
          decoration: fieldDecoration('Search name, code, SKU…', suffix: const Icon(Icons.search_rounded)),
          onChanged: (v) { _q = v.trim(); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 400), _load); },
        ),
        const SizedBox(height: 10),
        if (_data?['offline'] == true)
          const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning, message: 'You are offline: prices from your last visit to this page.'),
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; with nothing
        // saved yet, AppNoDataYet (a feature outside the plan is explained neutrally)
        if (_error != null && _data == null)
          WfCrm.notEntitled(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not enabled', message: errorText(_error!))
              : AppNoDataYet(what: 'the products', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.inventory_2_rounded, title: 'No products', message: 'Products your company sells show here.')
        else
          for (final p in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const IconTile(icon: Icons.inventory_2_rounded, size: 38),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(foName(p), style: AppUi.title),
                    Text([p['code'], p['sku'], p['category']].where((x) => x != null && '$x'.isNotEmpty).join(' · '), style: AppUi.caption),
                  ])),
                  const SizedBox(width: 8),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(crmMoney(p['price'], _currency), style: AppUi.title.copyWith(color: AppColors.tealLight)),
                    if (p['unit'] != null) Text('per ${p['unit']}', style: AppUi.caption),
                    if (WfCrm.num0(p['taxRate']) > 0) Text('+ tax ${WfCrm.num0(p['taxRate'])}%', style: AppUi.caption),
                  ]),
                ]),
              ),
            ),
        if (rows.isNotEmpty) Text('${rows.length} shown', style: AppUi.caption.copyWith(color: AppColors.textMuted), textAlign: TextAlign.center),
      ],
    );
  }
}
