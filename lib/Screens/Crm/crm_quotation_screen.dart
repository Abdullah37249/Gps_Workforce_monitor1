// ═══════════════════════════════════════════════════════════════════════════
// crm_quotation_screen.dart — A quotation (v10.9, CRM 2, MOBILE_API.md §25.8)
//   status, lines and totals of the latest version, validity and terms, earlier versions; "PDF"
//   opens it with the phone's viewer (a draft prints "DRAFT"); "Mark as sent" freezes the version
//   the customer receives. The customer's answer (accepted / rejected) is recorded in the portal.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_widgets.dart';

class CrmQuotationScreen extends StatefulWidget {
  final String id;
  const CrmQuotationScreen({super.key, required this.id});
  @override
  State<CrmQuotationScreen> createState() => _CrmQuotationScreenState();
}

class _CrmQuotationScreenState extends State<CrmQuotationScreen> {
  Map<String, dynamic>? _q;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final q = await WfCrm.quotation(widget.id);
      if (mounted) setState(() { _q = q; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _send() async {
    // v10.12 (P1 feedback): busy set before the dialog + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Mark as sent?'),
      content: const Text('This version is then fixed: it is what the customer receives. Changes after that need a new version (in the portal).'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Back')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Mark as sent')),
      ],
    ));
      if (ok != true || !mounted) return;
      await WfWait.run(context, () => WfCrm.sendQuotation(widget.id), what: WfWait.sending);
      if (mounted) showDone(context, 'Marked as sent');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _q;
    final cur = q?['currency'];
    final versions = [for (final v in (q?['versions'] as List? ?? const [])) Map<String, dynamic>.from(v as Map)];
    versions.sort((a, b) => WfCrm.num0(b['version_no']).compareTo(WfCrm.num0(a['version_no'])));
    final latest = versions.isEmpty ? null : versions.first;
    final lines = [for (final l in (latest?['items'] as List? ?? const [])) l as Map];
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'QUOTATION ${q?['code'] ?? ''}', title: '${q?['title'] ?? 'Quotation'}',
          subtitle: q == null ? null : '${crmMoney(q['total'], cur)} · ${q['deal_title'] ?? q['deal_code'] ?? ''}'),
      onRefresh: _load,
      bottomBar: q == null ? null : AppBottomBar(child: Row(children: [
        Expanded(child: AppButton(label: 'PDF', icon: Icons.picture_as_pdf_rounded, kind: AppButtonKind.ghost, height: 48,
            onPressed: () => openDocument(context, () => WfCrm.quotationPdf(widget.id)))),
        if (q['status'] == 'draft') ...[
          const SizedBox(width: 8),
          // v10.10 (CRM rules): sending needs at least one line and a total above 0
          Expanded(child: AppButton(label: 'Mark as sent', icon: Icons.send_rounded, height: 48, loading: _busy,
              onPressed: lines.isNotEmpty && WfCrm.num0(latest?['total'] ?? q['total']) > 0 ? _send : null)),
        ],
      ])),
      children: [
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        // (a refusal such as "not found" is explained neutrally)
        if (_error != null && q == null)
          _error is WfApiError && !isPassingProblem(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(_error!))
              : AppNoDataYet(what: 'this quotation', onRefresh: _load)
        else if (q == null)
          const AppLoadingList(count: 3)
        else ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            crmQuoteChip(q['status']?.toString()),
            StatusChip(label: 'Version ${q['current_version'] ?? 1}', tone: ChipTone.neutral),
            if (q['valid_until'] != null) StatusChip(label: 'Valid until ${niceDate(q['valid_until'])}', tone: ChipTone.info, icon: Icons.event_rounded),
          ]),
          const SizedBox(height: 10),
          SectionCard(title: 'Lines', children: [
            if (lines.isEmpty) Text('No lines.', style: AppUi.caption),
            for (final l in lines) ...[
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${l['description'] ?? ''}', style: AppUi.body),
                  Text(WfCrm.quoteLineCaption(l, (v) => crmMoney(v, cur)), style: AppUi.caption),
                ])),
                Text(crmMoney(l['total'] ?? l['net'], cur), style: AppUi.body),
              ]),
              const Divider(height: 14),
            ],
            InfoRow('Subtotal', crmMoney(latest?['subtotal'] ?? q['subtotal'], cur)),
            InfoRow('Tax', crmMoney(latest?['tax_total'] ?? q['tax_total'], cur)),
            InfoRow('Total', crmMoney(latest?['total'] ?? q['total'], cur), color: AppColors.tealLight),
          ]),
          if ((latest?['terms'] ?? '').toString().isNotEmpty || (latest?['notes'] ?? '').toString().isNotEmpty)
            SectionCard(title: 'Terms', children: [
              if ((latest?['terms'] ?? '').toString().isNotEmpty) Text('${latest!['terms']}', style: AppUi.caption),
              if ((latest?['notes'] ?? '').toString().isNotEmpty) InfoRow('Notes', '${latest!['notes']}'),
            ]),
          SectionCard(title: 'Details', children: [
            if (q['contact_name'] != null) InfoRow('Customer', '${q['contact_name']}'),
            if (q['company_name'] != null) InfoRow('Company', '${q['company_name']}'),
            if (q['sent_at'] != null) InfoRow('Sent', niceDate(q['sent_at'], withTime: true)),
            if (q['decided_at'] != null) InfoRow(WfCrm.quoteStatusLabel(q['status']?.toString()), niceDate(q['decided_at'], withTime: true)),
            if ((q['reject_reason'] ?? q['cancel_reason']) != null) InfoRow('Reason', '${q['reject_reason'] ?? q['cancel_reason']}', color: AppColors.error),
          ]),
          if (versions.length > 1) ...[
            Text('Earlier versions', style: AppUi.title),
            const SizedBox(height: 6),
            for (final v in versions.skip(1))
              Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(
                'Version ${v['version_no']} · ${crmMoney(v['total'], cur)}${v['sent_at'] == null ? '' : ' · sent ${niceDate(v['sent_at'])}'}', style: AppUi.caption)),
          ],
        ],
      ],
    );
  }
}
