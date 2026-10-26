// ═══════════════════════════════════════════════════════════════════════════
// crm_target_screen.dart — My target (v10.9, CRM 2, MOBILE_API.md §25.8)
//   this month's target against what I did (new leads, activities, visits, deals won, won value,
//   conversion %), achievement per metric and the weighted score. Targets are set in the portal.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../Services/wf_crm.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_widgets.dart';

class CrmTargetScreen extends StatefulWidget {
  const CrmTargetScreen({super.key});
  @override
  State<CrmTargetScreen> createState() => _CrmTargetScreenState();
}

class _CrmTargetScreenState extends State<CrmTargetScreen> {
  Map<String, dynamic>? _perf;
  bool _none = false;   // audit 2: the server replied null (no target this month)
  dynamic _currency;
  Object? _error;

  @override
  void initState() {
    super.initState();
    // 26 Oct (stale-data audit): the kept currency at once, then the fresh /crm/home's
    crmHomeLive((h) { if (mounted && h != null) setState(() => _currency = h['currency'] ?? _currency); });
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await WfCrm.performance();
      if (mounted) setState(() { _perf = p; _none = p == null; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _perf;
    final actual = (p?['actual'] as Map?) ?? const {};
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'My target', subtitle: 'This month'),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; with nothing
        // saved yet, AppNoDataYet (a feature outside the plan is explained neutrally)
        if (_error != null && p == null && !_none)
          WfCrm.notEntitled(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not enabled', message: errorText(_error!))
              : AppNoDataYet(what: 'your target', onRefresh: _load)
        else if (_none)
          const AppEmptyState(icon: Icons.flag_outlined, title: 'No target', message: 'No target is set for you this month.')
        else if (p == null)
          const AppLoadingList(count: 3)
        else ...[
          CrmTargetCard(p, currency: _currency),
          SectionCard(title: 'What I did this month', children: [
            for (final m in WfCrm.targetMetrics)
              InfoRow(m.$2, m.$3 ? crmMoney(actual[m.$1], _currency) : '${actual[m.$1] ?? 0}${m.$1 == 'conversion_pct' ? '%' : ''}'),
          ]),
        ],
      ],
    );
  }
}
