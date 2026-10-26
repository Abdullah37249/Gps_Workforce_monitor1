// ═══════════════════════════════════════════════════════════════════════════
// crm_deal_screen.dart — A deal (v10.8, D-104, MOBILE_API.md §25.3)
//   stage chips of its pipeline (tap = move), Won / Lost (lost needs a reason or a note), reopen by
//   moving to an open stage, call / WhatsApp the contact, stage history, activities.
//   v10.9 (CRM 2): Products (the deal's items with totals, read-only) and Quotations (list, open,
//   create a draft from the items — works offline) when the company has those parts.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_quotation_screen.dart';
import 'crm_widgets.dart';

class CrmDealScreen extends StatefulWidget {
  final String id;
  const CrmDealScreen({super.key, required this.id});
  @override
  State<CrmDealScreen> createState() => _CrmDealScreenState();
}

class _CrmDealScreenState extends State<CrmDealScreen> {
  Map<String, dynamic>? _d, _home, _items, _quotes;
  CrmParts _parts = const CrmParts();
  Object? _error;
  bool _busy = false;
  bool _homeTried = false;
  String _quoteRef = WfApi.newRef();   // one per "Create quotation" until it is accepted or queued

  @override
  void initState() {
    super.initState();
    _loadHome();
    _load();
  }

  // 26 Oct (stale-data audit): the kept stages / lost reasons at once, then the fresh /crm/home
  Future<void> _loadHome() => crmHomeLive((h) { if (mounted) setState(() { _home = h ?? _home; _homeTried = true; }); });

  Future<void> _refresh() => Future.wait([_load(), _loadHome()]);

  Future<void> _load() async {
    try {
      final d = await WfCrm.deal(widget.id);
      if (mounted) setState(() { _d = d; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
      return;
    }
    // CRM 2 parts: shown only when in the company's package (a 403 hides them too)
    _parts = await WfCrm.parts();
    Map<String, dynamic>? items, quotes;
    if (_parts.products) {
      try { items = await WfCrm.dealItems(widget.id); } catch (e) {
        if (WfCrm.notEntitled(e)) { _parts = CrmParts(quotations: _parts.quotations, commissions: _parts.commissions, targets: _parts.targets, affiliates: _parts.affiliates); }
      }
    }
    if (_parts.quotations) {
      try { quotes = await WfCrm.quotations(widget.id); } catch (e) {
        if (WfCrm.notEntitled(e)) { _parts = CrmParts(products: _parts.products, commissions: _parts.commissions, targets: _parts.targets, affiliates: _parts.affiliates); }
      }
    }
    // Owner (17 Oct): never an error — a failed products/quotations read keeps what was shown before
    if (mounted) setState(() { _items = items ?? _items; _quotes = quotes ?? _quotes; });
  }

  Future<void> _createQuote() async {
    if (_busy) return;
    final title = '${_d?['title'] ?? ''}';
    setState(() => _busy = true);
    try {
      final r = await WfCrm.createQuotation({'clientRef': _quoteRef, 'dealId': widget.id, 'title': title.isEmpty ? null : title});
      _quoteRef = WfApi.newRef();
      if (!mounted) return;
      if (r.queued) {
        showDone(context, 'Saved on this phone — the quotation is made when you are online');
      } else {
        showDone(context, r.answer?['duplicate'] == true ? 'Already made — nothing new was added' : 'Quotation ${r.answer?['code'] ?? ''} made (draft)');
        final id = r.answer?['id']?.toString();
        if (id != null) await Get.to(() => CrmQuotationScreen(id: id), preventDuplicates: false);
      }
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Widget> _money(Map<String, dynamic> d) {
    final cur = _items?['currency'] ?? d['currency'];
    final lines = _items == null ? const <Map<String, dynamic>>[] : WfCrm.items(_items!);
    final quotes = _quotes == null ? const <Map<String, dynamic>>[] : WfCrm.items(_quotes!);
    return [
      if (_parts.products && _items != null)
        SectionCard(title: 'Products', children: [
          if (lines.isEmpty) Text('No products on this deal yet (they are added in the portal).', style: AppUi.caption),
          for (final l in lines) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${l['description'] ?? l['product_code'] ?? ''}', style: AppUi.body),
                Text(WfCrm.quoteLineCaption({'qty': l['qty'], 'unit': l['unit'], 'unitPrice': l['unit_price'], 'discountPct': l['discount_pct'], 'taxPct': l['tax_pct']},
                    (v) => crmMoney(v, cur)), style: AppUi.caption),
              ])),
              Text(crmMoney(l['line_total'], cur), style: AppUi.body),
            ]),
            const Divider(height: 14),
          ],
          if (lines.isNotEmpty) ...[
            InfoRow('Subtotal', crmMoney(_items!['subtotal'], cur)),
            InfoRow('Tax', crmMoney(_items!['tax'], cur)),
            InfoRow('Total', crmMoney(_items!['total'], cur), color: AppColors.tealLight),
            if (_items!['valueFromItems'] == true) Text('The deal value follows these products.', style: AppUi.caption),
          ],
        ]),
      if (_parts.quotations && _quotes != null) ...[
        const SizedBox(height: 4),
        Row(children: [
          Expanded(child: Text('Quotations', style: AppUi.title)),
          if (d['status'] == 'open')
            TextButton.icon(icon: const Icon(Icons.request_quote_rounded), label: const Text('Create'), onPressed: _busy ? null : _createQuote),
        ]),
        if (quotes.isEmpty)
          Text(d['status'] == 'open' ? 'None yet. "Create" makes a draft from the products above.' : 'None.', style: AppUi.caption)
        else
          for (final q in quotes)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AppCard(
                onTap: () async { await Get.to(() => CrmQuotationScreen(id: '${q['id']}'), preventDuplicates: false); _load(); },
                child: Row(children: [
                  const IconTile(icon: Icons.request_quote_rounded, size: 36),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${q['code']} · v${q['current_version'] ?? 1}', style: AppUi.body),
                    Text([crmMoney(q['total'], q['currency'] ?? cur), if (q['valid_until'] != null) 'valid until ${niceDate(q['valid_until'])}'].join(' · '),
                        style: AppUi.caption),
                  ])),
                  crmQuoteChip(q['status']?.toString()),
                ]),
              ),
            ),
      ],
    ];
  }

  List<Map> _list(String k) => [for (final e in (((_home?['lists'] as Map?)?[k]) as List? ?? const [])) e as Map];

  List<Map> get _stages {
    final p = _list('pipelines').cast<Map?>().firstWhere((x) => x?['id'] == _d?['pipeline_id'], orElse: () => null);
    return [for (final s in (p?['stages'] as List? ?? const [])) s as Map];
  }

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

  Future<void> _lost() async {
    if (_busy || !await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback): before the reason
    if (_home == null) { showError(context, const WfApiError(400, 'VALIDATION', 'The lost reasons are not on this phone yet — pull to refresh when online')); return; }
    final r = await crmPickReason(context, 'Why was the deal lost?', _list('lostReasons'));
    if (r == null || !mounted) return;
    await _run(() => WfCrm.lost(widget.id, reasonId: r.$1, note: r.$2), 'Marked as lost');
  }

  // v10.10 (CRM rules): won needs a value above 0
  bool get _hasValue => WfCrm.num0(_d?['value']) > 0;

  Future<void> _move(Map s) async {
    if (s['id'] == _d?['stage_id']) return;
    if (s['kind'] == 'won' && !_hasValue) { showError(context, const WfApiError(400, 'VALIDATION', 'Set the deal value (above 0) before marking it won')); return; }
    if (s['kind'] == 'lost') return _lost();
    await _run(() => WfCrm.move(widget.id, '${s['id']}'), s['kind'] == 'won' ? 'Deal won' : 'Moved to ${foName(s)}');
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final open = d?['status'] == 'open';
    final who = '${d?['contact_name'] ?? d?['company_name'] ?? d?['title'] ?? ''}';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'DEAL ${d?['code'] ?? ''}', title: '${d?['title'] ?? 'Deal'}',
          subtitle: d == null ? null : '${crmMoney(d['value'], d['currency'])} · ${d['pipeline_name'] ?? ''}'),
      onRefresh: _refresh,   // 26 Oct (stale-data audit): stages / reasons too
      children: [
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        // (a refusal such as "not found" is explained neutrally)
        if (_error != null && d == null)
          _error is WfApiError && !isPassingProblem(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(_error!))
              : AppNoDataYet(what: 'this deal', onRefresh: _load)
        else if (d == null)
          const AppLoadingList(count: 3)
        else ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            StatusChip(label: d['status'] == 'won' ? 'Won' : d['status'] == 'lost' ? 'Lost' : 'Open',
                tone: d['status'] == 'won' ? ChipTone.success : d['status'] == 'lost' ? ChipTone.neutral : ChipTone.info),
            if (d['rotting'] == true) const StatusChip(label: 'Stuck', tone: ChipTone.warning, icon: Icons.hourglass_bottom_rounded),
          ]),
          const SizedBox(height: 10),
          if (_homeTried && _home == null) const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
              message: 'Stages and reasons are not on this phone yet. Connect to the internet and pull to refresh.'),
          SectionCard(title: 'Stage', children: [
            Text(open ? 'Tap a stage to move the deal.' : 'Tap an open stage to reopen the deal.', style: AppUi.caption),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final s in _stages)
                ChoiceChip(
                  label: Text('${foName(s)} · ${s['probability'] ?? 0}%'),
                  selected: s['id'] == d['stage_id'],
                  selectedColor: s['kind'] == 'won' ? AppColors.successBg : s['kind'] == 'lost' ? AppColors.errorBg : null,
                  onSelected: _busy || (!open && s['kind'] != 'open') ? null : (_) => _move(s),
                ),
            ]),
            if (open) ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: AppButton(label: 'Lost', icon: Icons.thumb_down_alt_rounded, kind: AppButtonKind.ghost, height: 44, onPressed: _busy ? null : _lost)),
                const SizedBox(width: 8),
                Expanded(child: AppButton(label: 'Won', icon: Icons.emoji_events_rounded, height: 44, loading: _busy,
                    onPressed: _hasValue ? () => _run(() => WfCrm.won(widget.id), 'Deal won') : null)),
              ]),
            ],
          ]),
          if ((d['contact_phone'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 10),
            CrmContactButtons(name: who, phone: d['contact_phone']?.toString(), dealId: widget.id, contactId: d['contact_id']?.toString(), onLogged: _load),
          ],
          SectionCard(title: 'Details', children: [
            if (d['contact_name'] != null) InfoRow('Contact', '${d['contact_name']}'),
            if (d['company_name'] != null) InfoRow('Company', '${d['company_name']}'),
            InfoRow('Value', crmMoney(d['value'], d['currency'])),
            if (d['expected_close'] != null) InfoRow('Expected close', niceDate(d['expected_close'])),
            if (d['source_name'] != null) InfoRow('Source', '${d['source_name']}'),
            if (d['owner_name'] != null) InfoRow('Owner', '${d['owner_name']}'),
            if (d['lost_reason'] != null || d['lost_note'] != null)
              InfoRow('Lost because', [d['lost_reason'], d['lost_note']].where((x) => x != null).join(' — '), color: AppColors.error),
            if ((d['notes'] ?? '').toString().isNotEmpty) InfoRow('Notes', '${d['notes']}'),
          ]),
          ..._money(d),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: Text('Activities', style: AppUi.title)),
            TextButton.icon(icon: const Icon(Icons.add_rounded), label: const Text('Add'),
                onPressed: () async { if (await crmAddActivity(context, name: who, dealId: widget.id, contactId: d['contact_id']?.toString(), createdAt: crmCreatedAt(d))) _load(); }),
          ]),
          if ((d['activities'] as List? ?? const []).isEmpty)
            Text('Nothing yet.', style: AppUi.caption)
          else
            for (final a in (d['activities'] as List))
              Padding(padding: const EdgeInsets.only(bottom: 8), child: CrmActivityTile(a as Map, onTap: () => crmActivityActions(context, a, name: who, onChanged: _load))),
          const SizedBox(height: 14),
          Text('Stage history', style: AppUi.title),
          const SizedBox(height: 6),
          for (final h in (d['history'] as List? ?? const []))
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.arrow_right_alt_rounded, color: AppColors.tealLight),
                const SizedBox(width: 6),
                Expanded(child: Text(
                  '${(h as Map)['from_stage'] == null ? 'Started in' : '${h['from_stage']} →'} ${h['to_stage']} · ${foWhen(h['moved_at'])}'
                  '${h['moved_by_label'] == null ? '' : ' · ${h['moved_by_label']}'}${h['note'] == null ? '' : '\n“${h['note']}”'}',
                  style: AppUi.caption)),
              ]),
            ),
        ],
      ],
    );
  }
}
