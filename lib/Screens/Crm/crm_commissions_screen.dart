// ═══════════════════════════════════════════════════════════════════════════
// crm_commissions_screen.dart — My commissions (v10.9, CRM 2, MOBILE_API.md §25.8)
//   totals by status (on hold, approved, in payout, paid, to recover) and the list with status
//   chips; a deal code opens the deal. Own commissions only; approvals and payouts are in the portal.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_crm.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_deal_screen.dart';
import 'crm_widgets.dart';

class CrmCommissionsScreen extends StatefulWidget {
  const CrmCommissionsScreen({super.key});
  @override
  State<CrmCommissionsScreen> createState() => _CrmCommissionsScreenState();
}

class _CrmCommissionsScreenState extends State<CrmCommissionsScreen> {
  Map<String, dynamic>? _data;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await WfCrm.commissions();
      if (mounted) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final cur = d?['currency'];
    final t = (d?['totals'] as Map?) ?? const {};
    final rows = d == null ? const <Map<String, dynamic>>[] : WfCrm.items(d);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'My commissions', subtitle: 'From deals you won'),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; with nothing
        // saved yet, AppNoDataYet (a feature outside the plan is explained neutrally)
        if (_error != null && d == null)
          WfCrm.notEntitled(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not enabled', message: errorText(_error!))
              : AppNoDataYet(what: 'your commissions', onRefresh: _load)
        else if (d == null)
          const AppLoadingList(count: 3)
        else ...[
          SectionCard(title: 'Totals', children: [
            InfoRow('On hold', crmMoney(t['on_hold'], cur)),
            InfoRow('Waiting for approval', crmMoney(t['pending'], cur)),
            InfoRow('Approved', crmMoney(t['approved'], cur), color: AppColors.tealLight),
            InfoRow('In payout', crmMoney(t['in_payout'], cur)),
            InfoRow('Paid', crmMoney(t['paid'], cur), color: AppColors.success),
            if (WfCrm.num0(t['to_recover']) != 0) InfoRow('To recover', crmMoney(t['to_recover'], cur), color: AppColors.error),
          ]),
          const SizedBox(height: 4),
          if (rows.isEmpty)
            const AppEmptyState(icon: Icons.payments_rounded, title: 'No commissions yet', message: 'A commission is made when a deal you own is won.')
          else
            for (final c in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppCard(
                  // Audit (15 Oct): same navigation as the other CRM lists; reloaded on return
                  onTap: c['deal_id'] == null ? null : () async { await Get.to(() => CrmDealScreen(id: '${c['deal_id']}'), preventDuplicates: false); _load(); },
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text('${c['deal_title'] ?? c['deal_code'] ?? ''}', style: AppUi.title)),
                      Text(crmMoney(c['amount'], cur), style: AppUi.title.copyWith(
                          color: c['kind'] == 'clawback' ? AppColors.error : AppColors.tealLight)),
                    ]),
                    Text([c['code'], c['deal_code'], if (c['won_on'] != null) 'won ${niceDate(c['won_on'])}', if (c['payout_code'] != null) 'payout ${c['payout_code']}']
                        .where((x) => x != null && '$x'.isNotEmpty).join(' · '), style: AppUi.caption),
                    if (WfCrm.commissionDecision(c) case (final lbl, final at)) Text('$lbl ${niceDate(at)}', style: AppUi.caption),
                    const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      crmCommissionChip(c['status']?.toString()),
                      if (c['kind'] == 'clawback') const StatusChip(label: 'Deal reversed', tone: ChipTone.danger, icon: Icons.undo_rounded),
                      if (c['status'] == 'on_hold' && c['hold_until'] != null)
                        StatusChip(label: 'Until ${niceDate(c['hold_until'])}', tone: ChipTone.neutral, icon: Icons.hourglass_bottom_rounded),
                    ]),
                  ]),
                ),
              ),
        ],
      ],
    );
  }
}
