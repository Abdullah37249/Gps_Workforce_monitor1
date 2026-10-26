// ═══════════════════════════════════════════════════════════════════════════
// fo_stock_screen.dart — My stock (v10.10, D-115/D-116, MOBILE_API.md §20.6)
//   Stock tab: stock on its way (Received button — issued stock is not mine until received),
//   what I hold ("58 Piece (2 Carton + 10)") and today's position; Request return.
//   Documents tab: SI / SR / ST / SA documents; a return can be withdrawn while requested.
//   Offline: the saved copy with a banner (balances there do not include unsent deliveries).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fo_stock.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_stock_widgets.dart';
import 'fo_widgets.dart';
import '../../Services/wf_errors.dart';

class FoStockScreen extends StatefulWidget {
  final int initialTab;
  const FoStockScreen({super.key, this.initialTab = 0});
  @override
  State<FoStockScreen> createState() => _FoStockScreenState();
}

class _FoStockScreenState extends State<FoStockScreen> with WfRefreshOnChange<FoStockScreen> {
  // 26 Oct (stale-data audit): stock issued / a return decided by the office shows without leaving
  @override
  Set<String> get refreshTopics => const {'fieldops'};
  @override
  void onServerChange() => _load();

  late int _tab = widget.initialTab;
  Map<String, dynamic>? _stock;
  List<Map<String, dynamic>>? _docs;
  Map<String, List<FoUnit>> _units = const {};
  Map<String, double> _offline = const {};
  Object? _error, _docsError;
  final Set<String> _receiving = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await WfFieldOps.syncQueue();
    try {
      final s = await WfFoStock.stock();
      try { await WfFoStock.catalog(); } catch (_) {}   // keeps the units for "2 Carton + 10"
      final u = await WfFoStock.savedUnitsAll();
      final off = await WfFoStock.offlineBalance();
      if (mounted) setState(() { _stock = s; _units = u; _offline = off; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
    // F4: a list seen before is refreshed too (a return just sent shows at once)
    if (_tab == 1 || _docs != null) _loadDocs();
  }

  Future<void> _loadDocs() async {
    try {
      final now = DateTime.now();
      final d = await WfFoStock.docs(now.subtract(const Duration(days: 30)), now);
      if (mounted) setState(() { _docs = d; _docsError = null; });
    } catch (e) {
      // Owner (17 Oct): never an error — documents on screen stay; none yet → AppNoDataYet
      if (mounted) setState(() => _docsError = e);
    }
  }

  Future<void> _receive(Map<String, dynamic> doc) async {
    final id = '${doc['id']}';
    if (_receiving.contains(id)) return;
    setState(() => _receiving.add(id));
    try {
      final r = await WfFoStock.receive(id);
      if (mounted) showDone(context, r.queued ? 'Saved on this phone — sent when you are online' : '${doc['code'] ?? 'Stock'} received');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _receiving.remove(id));
    }
  }

  /// Packs from the balance row (units[{name,size}]), else the saved catalogue.
  List<FoUnit> _u(String productId) {
    for (final b in _stock == null ? const <Map<String, dynamic>>[] : WfFoStock.balances(_stock!)) {
      if (WfFoStock.productId(b) == productId) {
        final u = WfFoStock.unitsOfBalance(b);
        if (u.isNotEmpty) return u;
      }
    }
    // v10.11 (run 1 F3): a product at 0 has no balance row — its packs from the position row
    for (final r in _stock == null ? const <Map<String, dynamic>>[] : WfFoStock.position(_stock!)) {
      if (WfFoStock.productId(r) == productId) {
        final u = WfFoStock.unitsOfBalance(r);
        if (u.isNotEmpty) return u;
      }
    }
    return _units[productId] ?? const [];
  }

  @override
  Widget build(BuildContext context) {
    final s = _stock;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: 'My stock',
          subtitle: s == null ? null : 'Today · ${foDay(DateTime.tryParse('${s['today'] ?? ''}') ?? foToday())}'),
      onRefresh: _load,
      // F6: only when something is held to return
      bottomBar: _tab == 0 && s != null && s['_cached'] != true && WfFoStock.balances(s).any((b) => WfFoStock.balanceOf(b) > 1e-9)
          ? AppBottomBar(child: AppButton(label: 'Request return', icon: Icons.assignment_return_rounded, kind: AppButtonKind.secondary,
              onPressed: () async {
                final ok = await Get.to(() => FoReturnScreen(stock: s), preventDuplicates: false);
                if (ok == true) _load();
              }))
          : null,
      children: [
        AppTabs(labels: const ['Stock', 'Documents'], index: _tab, onChanged: (i) {
          setState(() => _tab = i);
          if (i == 1 && _docs == null) _loadDocs();
        }),
        if (_tab == 0) ..._stockTab(s) else ..._docsTab(),
        const SizedBox(height: 48),
      ],
    );
  }

  List<Widget> _stockTab(Map<String, dynamic>? s) {
    if (s == null) {
      return [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null)
          FoNoData(error: _error, what: 'your stock', onRefresh: _load)
        else
          const AppLoadingList(count: 3),
      ];
    }
    final bal = WfFoStock.balances(s);
    final pos = WfFoStock.position(s);
    final rec = WfFoStock.toReceive(s);
    return [
      if (s['_cached'] == true)
        const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
            message: 'Saved copy — you are offline. Deliveries waiting on this phone are taken off below.'),
      if (s['negative'] == true)
        const AppInfoBanner(icon: Icons.warning_amber_rounded, tone: InfoTone.warning,
            message: 'Some products show less than zero. Tell your office so they can check it.'),
      if (rec.isNotEmpty)
        SectionCard(title: 'On its way to you', trailing: Text('${rec.length}', style: AppUi.caption), children: [
          Text('This stock is yours only after you tap Received.', style: AppUi.caption),
          for (final d in rec) _receiveCard(d),
        ]),
      SectionCard(title: 'Stock I hold', trailing: Text('${bal.length}', style: AppUi.caption), children: [
        if (bal.isEmpty) Text('You hold no stock.', style: AppUi.caption),
        for (final b in bal) _balanceRow(b, s['_cached'] == true),
      ]),
      if (pos.isNotEmpty)
        SectionCard(title: "Today's position", children: [
          for (final p in pos) _positionCard(p),
        ]),
    ];
  }

  Widget _receiveCard(Map<String, dynamic> d) {
    final lines = [for (final l in (d['lines'] as List? ?? const [])) if (l is Map) l];
    final id = '${d['id']}';
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${d['code'] ?? 'Stock issue'}', style: AppUi.title)),
          Text(niceDate(d['date'] ?? d['createdAt']), style: AppUi.caption),
        ]),
        for (final l in lines)
          Text('${WfFoStock.productName(l)} · ${FoQty.text(FoQty.parse(l['qty']) ?? 0)} ${l['unitName'] ?? ''}', style: AppUi.caption),
        if (d['from'] != null && '${d['from']}'.isNotEmpty) Text('From ${d['from']}', style: AppUi.caption),
        const SizedBox(height: 8),
        AppButton(label: 'Received', icon: Icons.inventory_rounded, height: 44, loading: _receiving.contains(id), onPressed: () => _receive(d)),
      ]),
    );
  }

  Widget _balanceRow(Map<String, dynamic> b, bool cached) {
    final pid = WfFoStock.productId(b);
    final qty = cached ? (_offline[pid] ?? WfFoStock.balanceOf(b)) : WfFoStock.balanceOf(b);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Expanded(child: Text(WfFoStock.productName(b), style: AppUi.body)),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(foQty(qty, WfFoStock.baseUnit(b), _u(pid)),
              style: AppUi.body.copyWith(fontWeight: FontWeight.w700, color: qty < 0 ? AppColors.error : null)),
          if ((FoQty.parse(b['inTransit']) ?? 0) > 0)
            Text('+ ${foQty(b['inTransit'], WfFoStock.baseUnit(b), _u(pid))} on its way', style: AppUi.caption),
        ]),
      ]),
    );
  }

  Widget _positionCard(Map<String, dynamic> p) {
    final unit = WfFoStock.baseUnit(p);
    final units = _u(WfFoStock.productId(p));
    String v(String k) => foQty(p[k] ?? 0, unit, units);
    const keys = [('opening', 'Opening'), ('issued', 'Issued'), ('returned', 'Returned'), ('transferIn', 'Transfer in'),
      ('transferOut', 'Transfer out'), ('adjusted', 'Adjusted'), ('delivered', 'Delivered'), ('closing', 'Closing')];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(WfFoStock.productName(p), style: AppUi.title),
          // v10.11 (run 1 F3): the day table is built from `position` (never from `balances`, which
          // leaves out a product at 0) — opening, issued, delivered and closing always show
          for (final (k, label) in keys)
            if (p.containsKey(k) || const {'opening', 'issued', 'delivered', 'closing'}.contains(k)) InfoRow(label, v(k)),
        ]),
      ),
    );
  }

  List<Widget> _docsTab() {
    final d = _docs;
    if (d == null) {
      return [_docsError != null ? FoNoData(error: _docsError, what: 'your stock documents', onRefresh: _loadDocs) : const AppLoadingList(count: 3)];
    }
    if (d.isEmpty) return [const AppEmptyState(icon: Icons.description_outlined, title: 'No documents', message: 'Stock issued to you, returns and transfers of the last 30 days show here.')];
    return [
      for (final x in d)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AppCard(
            onTap: () async {
              final changed = await Get.to(() => FoStockDocScreen(id: '${x['id']}'), preventDuplicates: false);
              if (!mounted) return;
              // 26 Oct (stale-data audit): the documents are always asked again (_load asks them too)
              if (changed == true) { _load(); } else { _loadDocs(); }
            },
            child: Row(children: [
              IconTile(icon: _docIcon('${x['code'] ?? ''}')),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${x['code'] ?? ''}', style: AppUi.title),
                Text(niceDate(x['date'] ?? x['createdAt']), style: AppUi.caption),
              ])),
              StatusChip(label: foDocStatus('${x['status'] ?? ''}'), tone: StatusChip.toneFor('${x['status'] ?? ''}')),
            ]),
          ),
        ),
    ];
  }
}

IconData _docIcon(String code) => code.startsWith('SI') ? Icons.move_to_inbox_rounded
    : code.startsWith('SR') ? Icons.assignment_return_rounded
    : code.startsWith('ST') ? Icons.swap_horiz_rounded
    : Icons.tune_rounded;

String foDocStatus(String s) => switch (s) {
      'in_transit' => 'On its way',
      'received' => 'Received',
      'requested' => 'Requested',
      'confirmed' => 'Confirmed',
      'rejected' => 'Rejected',
      'withdrawn' => 'Withdrawn',
      'cancelled' => 'Cancelled',
      'posted' => 'Done',
      _ => s.isEmpty ? '' : s[0].toUpperCase() + s.substring(1).replaceAll('_', ' '),
    };

/// One stock document: lines, status; Received (issue in transit) or Withdraw (return requested).
class FoStockDocScreen extends StatefulWidget {
  final String id;
  const FoStockDocScreen({super.key, required this.id});
  @override
  State<FoStockDocScreen> createState() => _FoStockDocScreenState();
}

class _FoStockDocScreenState extends State<FoStockDocScreen> {
  Map<String, dynamic>? _d;
  Object? _error;
  bool _busy = false, _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await WfFoStock.doc(widget.id);
      if (mounted) setState(() { _d = d; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  // v10.12 (P1 feedback): busy set before the dialog + online-only gate (a withdraw is not queued).
  Future<void> _withdrawReturn() async {
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      final reason = await foConfirmWithdraw(context, 'this return');
      if (reason == null || !mounted) return;
      await WfWait.run(context, () => WfFoStock.withdrawDoc(widget.id, reason.isEmpty ? 'Withdrawn by the employee' : reason), what: WfWait.saving);
      _changed = true;
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _act(Future<void> Function() f) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
      _changed = true;
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final status = '${d?['status'] ?? ''}';
    final code = '${d?['code'] ?? ''}';
    final lines = [for (final l in (d?['lines'] as List? ?? const [])) if (l is Map) l];
    final can = (d?['can'] as Map?) ?? const {};
    Widget? bar;
    if (d != null && can['receive'] == true) {
      bar = AppBottomBar(child: AppButton(label: 'Received', icon: Icons.inventory_rounded, loading: _busy,
          onPressed: () => _act(() async {
            final r = await WfFoStock.receive(widget.id);
            if (r.queued && context.mounted) showDone(context, 'Saved on this phone — sent when you are online');
          })));
    } else if (d != null && can['withdraw'] == true) {
      bar = AppBottomBar(child: AppButton(label: 'Withdraw return', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy,
          onPressed: _withdrawReturn));
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) Navigator.pop(context, _changed); },
      child: BannerScaffold(
        banner: AppBanner(eyebrow: 'STOCK DOCUMENT', title: d == null ? 'Document' : code,
            subtitle: d == null ? null : foDocStatus(status),
            leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed))),
        onRefresh: _load,
        bottomBar: bar,
        children: [
          if (d == null)
            // Owner (17 Oct): never an error — saved copy or AppNoDataYet
            _error != null
                ? FoNoData(error: _error, what: 'this document', onRefresh: _load)
                : const AppLoadingList(count: 2)
          else ...[
            AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              InfoRow('Status', foDocStatus(status)),
              InfoRow('Date', niceDate(d['date'] ?? d['createdAt'])),
              if (d['from'] != null && '${d['from']}'.isNotEmpty) InfoRow('From', '${d['from']}'),
              if (d['toEmployee'] != null && '${d['toEmployee']}'.isNotEmpty) InfoRow('To', '${d['toEmployee']}'),
              if (d['receivedAt'] != null) InfoRow('Received', niceDate(d['receivedAt'], withTime: true)),
              if (d['note'] != null && '${d['note']}'.isNotEmpty) InfoRow('Note', '${d['note']}'),
              if (d['rejectReason'] != null && '${d['rejectReason']}'.isNotEmpty) InfoRow('Rejected', '${d['rejectReason']}', color: AppColors.error),
              if (d['cancelReason'] != null && '${d['cancelReason']}'.isNotEmpty) InfoRow('Cancelled', '${d['cancelReason']}'),
            ])),
            SectionCard(title: 'Products', trailing: Text('${lines.length}', style: AppUi.caption), children: [
              for (final l in lines)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(children: [
                    Expanded(child: Text(WfFoStock.productName(l), style: AppUi.body)),
                    Text('${FoQty.text(FoQty.parse(l['qty']) ?? 0)} ${l['unitName'] ?? ''}'
                        '${(FoQty.parse(l['unitSize']) ?? 1) != 1 ? ' (${FoQty.text(FoQty.parse(l['qtyBase']) ?? 0)})' : ''}',
                        style: AppUi.body.copyWith(fontWeight: FontWeight.w700)),
                  ]),
                ),
            ]),
          ],
        ],
      ),
    );
  }
}

/// Return request: products I hold, quantities, note. 409 OVER_BALANCE marks the line.
class FoReturnScreen extends StatefulWidget {
  final Map<String, dynamic> stock;
  const FoReturnScreen({super.key, required this.stock});
  @override
  State<FoReturnScreen> createState() => _FoReturnScreenState();
}

class _FoReturnScreenState extends State<FoReturnScreen> with FoSheetGuard {
  final List<FoLine> _lines = [];
  final _errorKey = GlobalKey(), _topKey = GlobalKey();
  bool _done = false;
  final _note = TextEditingController();
  bool _saving = false;
  String? _error;
  String? _overProduct;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Set<String> get _held => {for (final b in WfFoStock.balances(widget.stock)) if (WfFoStock.balanceOf(b) > 0) WfFoStock.productId(b)};

  /// Balance per product from the last stock snapshot (base units).
  Map<String, double> get _balances => {for (final b in WfFoStock.balances(widget.stock)) WfFoStock.productId(b): WfFoStock.balanceOf(b)};

  /// Lines above the snapshot balance (local warning; the server decides), plus the product the
  /// server refused last time. Value = the balance held.
  Map<String, double> get _shortfall => foReturnShortfall(_lines, _balances, refused: _overProduct);

  /// A line changed: the server's last refusal no longer applies to it.
  void _changed() { _overProduct = null; _error = null; }

  /// The base unit name of a held product (for "You hold only 20 Pieces").
  String _baseUnit(String productId) {
    for (final b in WfFoStock.balances(widget.stock)) {
      if (WfFoStock.productId(b) == productId) return WfFoStock.baseUnit(b);
    }
    return '';
  }

  Future<void> _add() async {
    final l = await guardSheet(() => foPickLine(context, onlyProducts: _held, allowDiscount: false, held: _balances));
    if (l != null && mounted) setState(() { _lines.removeWhere((x) => x.productId == l.productId); _lines.add(l); _changed(); });
  }

  void _fail(String msg) {
    setState(() => _error = msg);
    foScrollTo(_errorKey, anchor: _topKey);
  }

  Future<void> _save() async {
    if (_saving || sheetBusy) return;
    if (_lines.isEmpty) { _fail('Add at least one product'); return; }
    // F6: never more than the stock held (the server refuses it too)
    for (final l in _lines) {
      final over = foOverHeldError(l, _balances[l.productId] ?? 0, _baseUnit(l.productId));
      if (over != null) { _fail('${l.productName}: $over Change the quantity.'); return; }
    }
    setState(() { _saving = true; _error = null; _overProduct = null; });
    try {
      final r = await WfFoStock.requestReturn(_lines, note: _note.text);
      if (!mounted) return;
      _done = true;
      await foResultDialog(context, queued: r.queued, title: 'Return sent to the office',
          code: '${r.answer?['code'] ?? ''}', detail: 'The office confirms or rejects it.');
      if (mounted) Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (e.code == 'OVER_BALANCE') {
        final (pid, bal) = WfFoStock.overBalanceOf(e);
        final name = _lines.where((l) => l.productId == pid).map((l) => l.productName).firstOrNull ?? 'A product';
        if (mounted) { setState(() => _overProduct = pid); _fail('$name: you hold only ${FoQty.qtyUnit(FoQty.parse(bal) ?? 0, _baseUnit('$pid'))}.'); }
      } else if (mounted) {
        _fail(WfErrors.fieldText(e));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FoLeaveGuard(
      isDirty: () => !_done && (_lines.isNotEmpty || _note.text.trim().isNotEmpty),
      fields: [_note],
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'MY STOCK', title: 'Request return', subtitle: 'The office confirms or rejects it'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Send request', icon: Icons.send_rounded, loading: _saving,
          onPressed: sheetBusy ? null : _save)),
      children: [
        SectionCard(key: _topKey, number: 1, title: 'Products', trailing: TextButton.icon(onPressed: _add, icon: const Icon(Icons.add_rounded), label: const Text('Add')), children: [
          FoLineList(
            lines: _lines,
            shortfall: _shortfall,
            onEdit: (i) async {
              final l = _lines[i];
              final units = await WfFoStock.savedUnits(l.productId);
              if (!context.mounted) return;
              final n = await guardSheet(() => foEditLine(context, productId: l.productId, productName: l.productName,
                  units: units.isEmpty ? [l.unit] : units, current: l, maxBase: _balances[l.productId] ?? 0));
              if (n != null && mounted) setState(() { _lines[i] = n; _changed(); });
            },
            onRemove: (i) => setState(() { _lines.removeAt(i); _changed(); }),
          ),
          for (final l in _lines)
            if (_shortfall.containsKey(l.productId) && l.productId != _overProduct)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${l.productName}: you hold only ${FoQty.qtyUnit(_shortfall[l.productId]!, _baseUnit(l.productId))}. Change the quantity.',
                    style: AppUi.caption.copyWith(color: AppColors.error)),
              ),
        ]),
        SectionCard(number: 2, title: 'Note', children: [
          TextField(controller: _note, maxLength: 500, minLines: 2, maxLines: 4, decoration: fieldDecoration('Note (optional)', hint: 'e.g. damaged cartons')),
        ]),
        if (_error != null) AppInfoBanner(key: _errorKey, icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _error!),
      ],
    ));
  }
}
