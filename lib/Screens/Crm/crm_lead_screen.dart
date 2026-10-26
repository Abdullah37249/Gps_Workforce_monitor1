// ═══════════════════════════════════════════════════════════════════════════
// crm_lead_screen.dart — A lead (v10.8, D-104, MOBILE_API.md §25.2)
//   call / WhatsApp / e-mail (then "How did it go?"), status (contacted, qualified, dropped with a
//   reason), convert to a deal (value, pipeline, stage), edit, plan / log activities, timeline.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_deal_screen.dart';
import 'crm_lead_form_screen.dart';
import 'crm_widgets.dart';

class CrmLeadScreen extends StatefulWidget {
  final String id;
  const CrmLeadScreen({super.key, required this.id});
  @override
  State<CrmLeadScreen> createState() => _CrmLeadScreenState();
}

class _CrmLeadScreenState extends State<CrmLeadScreen> {
  Map<String, dynamic>? _l, _home;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadHome();
    _load();
  }

  // 26 Oct (stale-data audit): the kept reasons / pipelines at once, then the fresh /crm/home
  Future<void> _loadHome() => crmHomeLive((h) { if (mounted) setState(() => _home = h ?? _home); });

  Future<void> _refresh() => Future.wait([_load(), _loadHome()]);

  Future<void> _load() async {
    try {
      final l = await WfCrm.lead(widget.id);
      if (mounted) setState(() { _l = l; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Map> _list(String k) => [for (final e in (((_home?['lists'] as Map?)?[k]) as List? ?? const [])) e as Map];

  Future<void> _run(Future<dynamic> Function() f, String done) async {
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      await f();
      if (mounted) showDone(context, done);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _drop() async {
    if (_busy || !await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback)
    if (_home == null) { showError(context, const WfApiError(400, 'VALIDATION', 'The reasons are not on this phone yet — pull to refresh when online')); return; }
    final r = await crmPickReason(context, 'Why is this lead dropped?', _list('disqualifyReasons'));
    if (r == null || !mounted) return;  // v10.10 (audit M13)
    await _run(() => WfCrm.leadStatus(widget.id, 'disqualified', reasonId: r.$1, note: r.$2), 'Lead dropped');
  }

  Future<void> _qualify() async {
    // v10.12 (P1 feedback): busy guard (was missing) + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      final r = await WfCrm.leadStatus(widget.id, 'qualified');
      if (!mounted) return;
      // Contract (16 Oct, final): the reply may be {id, status} without a deal — no "open deal" then
      if (r['dealId'] != null && '${r['dealId']}'.isNotEmpty) {
        showDone(context, 'Qualified — deal ${r['dealCode'] ?? ''} created');
        await _openDeal('${r['dealId']}');
        return;
      }
      showDone(context, 'Qualified');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _convert() async {
    // v10.10 (CRM rules): converting needs a name and a phone or e-mail
    // Audit (15 Oct): a WhatsApp number counts as a way to reach the customer too
    final l = _l!;
    String t(String k) => '${l[k] ?? ''}'.trim();
    if (t('full_name').isEmpty || (t('phone').isEmpty && t('email').isEmpty && t('whatsapp').isEmpty)) {
      showError(context, const WfApiError(400, 'VALIDATION', 'Add the name and a phone, WhatsApp or e-mail (Edit) before making a deal'));
      return;
    }
    if (_busy || !await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback): before the sheet
    if (_home == null) { showError(context, const WfApiError(400, 'VALIDATION', 'The pipelines are not on this phone yet — pull to refresh when online')); return; }
    final pipes = _list('pipelines');
    final out = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (_) => _ConvertSheet(lead: _l!, pipelines: pipes, currency: _home?['currency']),
    );
    if (out == null || _busy || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await WfWait.run(context, () => WfCrm.convert(widget.id, out), what: WfWait.saving);
      if (!mounted) return;
      showDone(context, 'Deal ${r['dealCode'] ?? ''} created');
      // v10.10 (run 1, CR1): the lead is shown as converted at once (its buttons gone), so Back from
      // the deal can never offer "Make deal" again on a stale page
      setState(() => _l = {...?_l, 'status': 'converted', 'converted_deal_id': r['dealId']});
      if (r['dealId'] != null && '${r['dealId']}'.isNotEmpty) await _openDeal('${r['dealId']}');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// v10.10 (run 1, CR1): open the new deal on top of this lead and reload the lead on return
  /// (after Get.off the old lead page could still be reached with its old status and buttons).
  Future<void> _openDeal(String dealId) async {
    // Phase 1 (17 Oct audit): busy is cleared only AFTER the reload — before, the old "Qualified"
    // button was live again while the lead reloaded and a second tap sent a second POST.
    await _load();
    if (!mounted) return;
    setState(() => _busy = false);
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CrmDealScreen(id: dealId)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    // v10.10 (CRM rules): converted / merged are final and an archived lead is read-only (409 ARCHIVED)
    final open = l != null && const {'new', 'contacted', 'qualified'}.contains(l['status']) && l['archived_at'] == null && l['archived'] != true;
    final name = '${l?['full_name'] ?? ''}';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'LEAD ${l?['code'] ?? ''}', title: name.isEmpty ? 'Lead' : name,
          subtitle: l == null ? null : [l['company_name'], l['source_name']].where((x) => x != null && '$x'.isNotEmpty).join(' · ')),
      onRefresh: _refresh,   // 26 Oct (stale-data audit): reasons / pipelines too
      children: [
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        // (a refusal such as "not found" is explained neutrally)
        if (_error != null && l == null)
          _error is WfApiError && !isPassingProblem(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(_error!))
              : AppNoDataYet(what: 'this lead', onRefresh: _load)
        else if (l == null)
          const AppLoadingList(count: 3)
        else ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            crmLeadStatusChip(l['status']?.toString()),
            crmRatingChip(l['rating']?.toString()),
            if (l['response_late'] == true) const StatusChip(label: 'No response yet', tone: ChipTone.danger, icon: Icons.timer_off_rounded),
          ]),
          const SizedBox(height: 10),
          CrmContactButtons(name: name, phone: l['phone']?.toString(), whatsapp: l['whatsapp']?.toString(), email: l['email']?.toString(),
              leadId: widget.id, onLogged: _load),
          const SizedBox(height: 10),
          if ((l['duplicates'] as List?)?.isNotEmpty == true)
            AppInfoBanner(icon: Icons.content_copy_rounded, tone: InfoTone.warning,
                message: 'Looks like: ${[for (final d in (l['duplicates'] as List).take(3)) '${(d as Map)['code']} ${d['name']}'].join(', ')}. Your office can merge them.'),
          SectionCard(title: 'Details', trailing: open ? IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_rounded), onPressed: () async {
            if (await Get.to(() => CrmLeadFormScreen(lead: l), preventDuplicates: false) == true) _load();
          }) : null, children: [
            for (final (k, label) in const [('phone', 'Phone'), ('whatsapp', 'WhatsApp'), ('email', 'E-mail'), ('title', 'Job title'), ('city', 'City'),
                ('address', 'Address'), ('timeline', 'Timeline'), ('owner_name', 'Owner'), ('affiliate_name', 'Affiliate'), ('notes', 'Notes')])
              if ((l[k] ?? '').toString().isNotEmpty) InfoRow(label, '${l[k]}'),
            if (l['expected_value'] != null) InfoRow('Expected value', crmMoney(l['expected_value'], _home?['currency'])),
            InfoRow('Added', foWhen(l['created_at'])),
            if (l['disqualify_note'] != null || l['disqualify_reason'] != null)
              InfoRow('Dropped because', [l['disqualify_reason'], l['disqualify_note']].where((x) => x != null).join(' — '), color: AppColors.error),
          ]),
          if (open) ...[
            const SizedBox(height: 10),
            Row(children: [
              if (l['status'] == 'new') Expanded(child: AppButton(label: 'Contacted', kind: AppButtonKind.secondary, height: 44, loading: _busy,
                  onPressed: () => _run(() => WfCrm.leadStatus(widget.id, 'contacted'), 'Marked as contacted'))),
              if (l['status'] != 'qualified') ...[
                if (l['status'] == 'new') const SizedBox(width: 8),
                Expanded(child: AppButton(label: 'Qualified', kind: AppButtonKind.secondary, height: 44, loading: _busy, onPressed: _qualify)),
              ],
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: AppButton(label: 'Drop', icon: Icons.block_rounded, kind: AppButtonKind.ghost, height: 44, onPressed: _busy ? null : _drop)),
              const SizedBox(width: 8),
              Expanded(child: AppButton(label: 'Make deal', icon: Icons.handshake_rounded, height: 44, onPressed: _busy ? null : _convert)),
            ]),
          ],
          if (l['converted_deal_id'] != null) ...[
            const SizedBox(height: 10),
            AppButton(label: 'Open the deal', icon: Icons.view_kanban_rounded, kind: AppButtonKind.secondary,
                onPressed: () => Get.to(() => CrmDealScreen(id: '${l['converted_deal_id']}'), preventDuplicates: false)),
          ],
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: Text('Activities', style: AppUi.title)),
            TextButton.icon(icon: const Icon(Icons.add_rounded), label: const Text('Add'),
                onPressed: () async { if (await crmAddActivity(context, name: name, leadId: widget.id, createdAt: crmCreatedAt(l))) _load(); }),
          ]),
          if ((l['activities'] as List? ?? const []).isEmpty)
            Text('Nothing yet. Call, message or plan the next step.', style: AppUi.caption)
          else
            for (final a in (l['activities'] as List))
              Padding(padding: const EdgeInsets.only(bottom: 8), child: CrmActivityTile(a as Map, onTap: () => crmActivityActions(context, a, name: name, onChanged: _load))),
        ],
      ],
    );
  }
}

class _ConvertSheet extends StatefulWidget {
  final Map lead;
  final List<Map> pipelines;
  final dynamic currency;
  const _ConvertSheet({required this.lead, required this.pipelines, this.currency});
  @override
  State<_ConvertSheet> createState() => _ConvertSheetState();
}

class _ConvertSheetState extends State<_ConvertSheet> {
  late final TextEditingController _title = TextEditingController(text: '${widget.lead['company_name'] ?? widget.lead['full_name'] ?? ''}');
  late final TextEditingController _value = TextEditingController(text: widget.lead['expected_value'] == null ? '' : '${widget.lead['expected_value']}');

  // v10.10 (audit M15): release the controllers this State owns.
  @override
  void dispose() {
    _title.dispose();
    _value.dispose();
    super.dispose();
  }
  String? _pipelineId, _stageId;

  @override
  void initState() {
    super.initState();
    final p = widget.pipelines.cast<Map?>().firstWhere((x) => x?['isDefault'] == true, orElse: () => widget.pipelines.isEmpty ? null : widget.pipelines.first);
    _pipelineId = p?['id']?.toString();
  }

  List<Map> get _stages {
    final p = widget.pipelines.cast<Map?>().firstWhere((x) => x?['id'] == _pipelineId, orElse: () => null);
    return [for (final s in (p?['stages'] as List? ?? const [])) if ((s as Map)['kind'] == 'open') s];
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Make a deal', style: AppUi.title),
        Text('The lead becomes a contact with a deal in your pipeline.', style: AppUi.caption),
        const SizedBox(height: 10),
        TextField(controller: _title, maxLength: 160, decoration: fieldDecoration('Deal name')),
        const SizedBox(height: 8),   // v10.10 (run 1, CR11): the "15/160" counter no longer touches the Value field
        TextField(controller: _value, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [amountInput(widget.currency)],
            decoration: fieldDecoration('Value${widget.currency == null ? '' : ' (${widget.currency})'}')),
        if (widget.pipelines.length > 1)
          CrmPickField(label: 'Pipeline', value: foName(widget.pipelines.cast<Map?>().firstWhere((x) => x?['id'] == _pipelineId, orElse: () => null)),
              onTap: () async { final v = await crmPick(context, 'Pipeline', widget.pipelines, _pipelineId); if (!mounted) return; /* v10.10 (audit M13) */ if (v != null && v.isNotEmpty) setState(() { _pipelineId = v; _stageId = null; }); }),
        const SizedBox(height: 8),
        Text('Stage', style: AppUi.caption),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final s in _stages) ChoiceChip(label: Text(foName(s)), selected: (_stageId ?? (_stages.isEmpty ? null : _stages.first['id'])) == s['id'],
              onSelected: (_) => setState(() => _stageId = '${s['id']}')),
        ]),
        const SizedBox(height: 12),
        AppButton(label: 'Make deal', icon: Icons.handshake_rounded, onPressed: () => Navigator.pop(context, WfCrm.convertBody(
          dealTitle: _title.text, value: _value.text, pipelineId: _pipelineId,
          stageId: (_stageId ?? (_stages.isEmpty ? null : _stages.first['id']))?.toString(),
        ))),
      ])),
    );
  }
}
