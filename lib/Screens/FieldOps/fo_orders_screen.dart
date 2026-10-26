// ═══════════════════════════════════════════════════════════════════════════
// fo_orders_screen.dart — Order booking (v10.10, D-115, MOBILE_API.md §20.8)
//   FoOrderFormScreen  book an order during a visit: the shop's open orders first, then
//                      lines, wanted date (not before today), note. Needs the visit (visitId,
//                      or {ref:<visit clientRef>} when the visit is still waiting on this phone).
//   FoMyOrdersScreen   my orders (default 30 days) · FoOrderScreen: lines with delivered,
//                      fulfilments; Withdraw while booked (can.cancel).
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

String foOrderStatus(String s) => switch (s) {
      'booked' => 'Booked',
      'confirmed' => 'Confirmed',
      'partly_delivered' => 'Partly delivered',
      'delivered' => 'Delivered',
      'rejected' => 'Rejected',
      'cancelled' => 'Cancelled',
      'withdrawn' => 'Withdrawn',
      _ => s.isEmpty ? '' : s[0].toUpperCase() + s.substring(1).replaceAll('_', ' '),
    };

ChipTone foOrderTone(String s) => switch (s) {
      'delivered' => ChipTone.success,
      'confirmed' || 'partly_delivered' => ChipTone.info,
      'booked' => ChipTone.warning,
      'rejected' || 'cancelled' || 'withdrawn' => ChipTone.danger,
      _ => ChipTone.neutral,
    };

class FoOrderFormScreen extends StatefulWidget {
  final Map<String, dynamic> shop;
  /// The visit's server id, or `{ref:<clientRef>}` when it was saved offline.
  final String? visitId;
  const FoOrderFormScreen({super.key, required this.shop, this.visitId});
  @override
  State<FoOrderFormScreen> createState() => _FoOrderFormScreenState();
}

class _FoOrderFormScreenState extends State<FoOrderFormScreen> with FoSheetGuard {
  final List<FoLine> _lines = [];
  bool _showPrices = false;
  String? _currency;
  final _errorKey = GlobalKey(), _topKey = GlobalKey();
  final _note = TextEditingController();
  String _clientRef = WfApi.newRef();
  DateTime? _wanted;
  List<Map<String, dynamic>>? _open;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadPrices();
    WfFoStock.shopOrders('${widget.shop['id']}').then((o) {
      if (mounted) setState(() => _open = o);
    }).catchError((_) {
      if (mounted) setState(() => _open = const []);
    });
  }

  // 26 Oct (stale-data audit): the catalogue is asked first, so prices / currency are the office's current ones
  Future<void> _loadPrices() async {
    try { await WfFoStock.catalog(); } catch (_) {}
    final v = await WfFoStock.savedShowPrices();
    final c = await WfFoStock.savedCurrency();
    if (mounted) setState(() { _showPrices = v; _currency = c; });
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final l = await guardSheet(() => foPickLine(context));
    if (l != null && mounted) setState(() { _lines.add(l); _error = null; });
  }

  Future<void> _pickDate() async {
    final today = foToday();
    final d = await showDatePicker(context: context, firstDate: today, lastDate: today.add(const Duration(days: 90)),
        initialDate: _wanted ?? today);
    if (d != null) setState(() => _wanted = d);
  }

  void _fail(String msg) {
    setState(() => _error = msg);
    foScrollTo(_errorKey, anchor: _topKey);
  }

  /// F2: the order is booked only after the employee checks it here (never by a stray tap).
  Future<bool> _confirm() async {
    FocusScope.of(context).unfocus();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text('Book this order?', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800)),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(foName(widget.shop), style: AppUi.body.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final l in _lines)
            Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(
                '${l.productName} · ${FoQty.qtyUnit(l.qty, l.unit.name)}'
                '${l.discountPct != null && l.discountPct! > 0 ? ' · ${FoQty.text(l.discountPct!)}% off' : ''}', style: AppUi.caption)),
          if (_wanted != null) Text('Wanted ${foDay(_wanted!)}', style: AppUi.caption),
        ])),
        actions: [
          Row(children: [
            Expanded(child: AppButton(label: 'Check again', kind: AppButtonKind.secondary, height: 46, onPressed: () => Navigator.pop(c, false))),
            const SizedBox(width: 10),
            Expanded(child: AppButton(label: 'Book', height: 46, onPressed: () => Navigator.pop(c, true))),
          ]),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _save() async {
    if (_saving || sheetBusy) return;
    if (_lines.isEmpty) { _fail('Add at least one product'); return; }
    if (!await _confirm() || !mounted) return;
    setState(() { _saving = true; _error = null; });
    try {
      final body = WfFoStock.orderBody(clientRef: _clientRef, shopId: '${widget.shop['id']}', visitId: widget.visitId,
          wantedDate: _wanted, note: _note.text, lines: _lines);
      final r = await WfFoStock.bookOrder(body);
      if (!mounted) return;
      _clientRef = WfApi.newRef();
      final a = r.answer ?? const {};
      // F5: the result with its code stays on screen until Done (a toast was easy to miss)
      await foResultDialog(context, queued: r.queued,
          title: 'Order ${foOrderStatus('${a['status'] ?? 'booked'}').toLowerCase()}',
          code: '${a['code'] ?? ''}${a['code'] != null ? ' · ' : ''}${foName(widget.shop)}',
          detail: a['total'] != null ? 'Total ${money(a['total'], a['currency'])}' : null);
      _done = true;
      if (mounted) Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (mounted) {
        _fail(e.field == 'visitId'
            ? 'An order needs your visit to this shop. Log the visit first.'
            : e.field == 'wantedDate' ? 'The wanted date cannot be before today.' : WfErrors.fieldText(e));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _done = false;
  bool get _dirty => !_done && (_lines.isNotEmpty || _note.text.trim().isNotEmpty);

  @override
  Widget build(BuildContext context) {
    final open = _open;
    return FoLeaveGuard(isDirty: () => _dirty, fields: [_note], child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'BOOK ORDER', title: foName(widget.shop),
          subtitle: [widget.shop['code'], widget.shop['area_name']].where((e) => e != null).join(' · ')),
      // F2: off while a product sheet is open or has just closed
      bottomBar: AppBottomBar(child: AppButton(label: 'Book order', icon: Icons.check_rounded, loading: _saving,
          onPressed: sheetBusy ? null : _save)),
      children: [
        if (widget.visitId == null)
          const AppInfoBanner(icon: Icons.info_outline_rounded, tone: InfoTone.warning,
              message: 'No visit is linked. If your company needs one, the order will be refused — log the visit first.'),
        if (open == null)
          const AppLoadingList(count: 1)
        else if (open.isNotEmpty)
          SectionCard(title: 'Open orders of this shop', trailing: Text('${open.length}', style: AppUi.caption), children: [
            for (final o in open)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(child: Text('${o['code'] ?? ''} · ${niceDate(o['local_date'])}', style: AppUi.body)),
                  StatusChip(label: foOrderStatus('${o['status'] ?? ''}'), tone: foOrderTone('${o['status'] ?? ''}')),
                ]),
              ),
          ]),
        SectionCard(key: _topKey, number: 1, title: 'Products', trailing: TextButton.icon(onPressed: _add, icon: const Icon(Icons.add_rounded), label: const Text('Add')), children: [
          FoLineList(
            lines: _lines,
            showPrices: _showPrices,
            currency: _currency,
            onEdit: (i) async {
              final l = _lines[i];
              final units = await WfFoStock.savedUnits(l.productId);
              final maxD = await WfFoStock.savedMaxDiscount();
              final prices = await WfFoStock.savedShowPrices();
              if (!context.mounted) return;
              final n = await guardSheet(() => foEditLine(context, productId: l.productId, productName: l.productName,
                  units: units.isEmpty ? [l.unit] : units, current: l, maxDiscount: maxD, showPrices: prices, currency: _currency));
              if (n != null && mounted) setState(() => _lines[i] = n);
            },
            onRemove: (i) => setState(() => _lines.removeAt(i)),
          ),
        ]),
        SectionCard(number: 2, title: 'Delivery', children: [
          InkWell(
            onTap: _pickDate,
            child: InputDecorator(decoration: fieldDecoration('Wanted date (optional)', suffix: const Icon(Icons.event_rounded)),
                child: Text(_wanted == null ? 'Any day' : foDay(_wanted!), style: _wanted == null ? AppUi.caption : AppUi.body)),
          ),
          TextField(controller: _note, maxLength: 500, minLines: 2, maxLines: 4, decoration: fieldDecoration('Note (optional)')),
        ]),
        if (_error != null) AppInfoBanner(key: _errorKey, icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _error!),
      ],
    ));
  }
}

class FoMyOrdersScreen extends StatefulWidget {
  const FoMyOrdersScreen({super.key});
  @override
  State<FoMyOrdersScreen> createState() => _FoMyOrdersScreenState();
}

class _FoMyOrdersScreenState extends State<FoMyOrdersScreen> with WfRefreshOnChange<FoMyOrdersScreen> {
  // 26 Oct (stale-data audit): the office confirms / delivers orders while this is open
  @override
  Set<String> get refreshTopics => const {'fieldops'};
  @override
  void onServerChange() => _load();

  List<Map<String, dynamic>>? _orders;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final now = DateTime.now();
      final o = WfFoStock.orderItems(await WfFoStock.myOrders(now.subtract(const Duration(days: 30)), now));
      if (mounted) setState(() { _orders = o; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = _orders;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: 'My orders', subtitle: 'Last 30 days'),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (o == null)
          _error != null
              ? FoNoData(error: _error, what: 'your orders', onRefresh: _load)
              : const AppLoadingList(count: 3)
        else if (o.isEmpty)
          const AppEmptyState(icon: Icons.receipt_long_outlined, title: 'No orders', message: 'Orders you book during visits show here.')
        else
          for (final x in o)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AppCard(
                onTap: () async {
                  // 26 Oct (stale-data audit): always asked again on return
                  await Get.to(() => FoOrderScreen(id: '${x['id']}'), preventDuplicates: false);
                  if (mounted) _load();
                },
                child: Row(children: [
                  const IconTile(icon: Icons.receipt_long_rounded),
                  const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${x['code'] ?? ''}', style: AppUi.title),
                    Text([x['shop_name'], niceDate(x['local_date']), if (x['line_count'] != null) foCount(x['line_count'], 'line'),
                          if (x['total'] != null) money(x['total'], x['currency'])]
                        .where((e) => e != null && '$e'.isNotEmpty).join(' · '), style: AppUi.caption),
                    if (x['is_late'] == true) Text('Late', style: AppUi.caption.copyWith(color: AppColors.warning)),
                  ])),
                  StatusChip(label: foOrderStatus('${x['status'] ?? ''}'), tone: foOrderTone('${x['status'] ?? ''}')),
                ]),
              ),
            ),
        const SizedBox(height: 48),
      ],
    );
  }
}

class FoOrderScreen extends StatefulWidget {
  final String id;
  const FoOrderScreen({super.key, required this.id});
  @override
  State<FoOrderScreen> createState() => _FoOrderScreenState();
}

class _FoOrderScreenState extends State<FoOrderScreen> {
  Map<String, dynamic>? _o;
  Object? _error;
  bool _busy = false, _changed = false;
  Map<String, List<FoUnit>> _units = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final o = await WfFoStock.order(widget.id);
      final u = await WfFoStock.savedUnitsAll();
      if (mounted) setState(() { _o = o; _units = u; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _withdraw() async {
    // v10.12 (P1 feedback): busy set before the dialog + online-only gate (a withdraw is not queued).
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      final reason = await foConfirmWithdraw(context, 'this order');
      if (reason == null || !mounted) return;
      await WfWait.run(context, () => WfFoStock.withdrawOrder(widget.id, reason.isEmpty ? 'Withdrawn by the employee' : reason), what: WfWait.saving);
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
    final o = _o;
    final status = '${o?['status'] ?? ''}';
    final lines = [for (final l in (o?['lines'] as List? ?? const [])) if (l is Map) l];
    final fulfil = [for (final f in (o?['fulfilments'] as List? ?? const [])) if (f is Map) f];   // Field Ops (16 Oct): cancelled ones stay, struck through
    final canCancel = (o?['can'] as Map?)?['cancel'] == true;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) Navigator.pop(context, _changed); },
      child: BannerScaffold(
        banner: AppBanner(eyebrow: 'ORDER', title: o == null ? 'Order' : '${o['code'] ?? ''}',
            subtitle: o == null ? null : foOrderStatus(status),
            leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed))),
        onRefresh: _load,
        bottomBar: canCancel
            ? AppBottomBar(child: AppButton(label: 'Withdraw order', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy, onPressed: _withdraw))
            : null,
        children: [
          // Owner (17 Oct): never an error — saved copy or AppNoDataYet
          if (o == null)
            _error != null
                ? FoNoData(error: _error, what: 'this order', onRefresh: _load)
                : const AppLoadingList(count: 2)
          else ...[
            AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('${o['shop_name'] ?? ''}', style: AppUi.title)),
                StatusChip(label: foOrderStatus(status), tone: foOrderTone(status)),
              ]),
              InfoRow('Booked', niceDate(o['local_date'])),
              if (o['wanted_date'] != null) InfoRow('Wanted', niceDate(o['wanted_date'])),
              if (o['visit_code'] != null) InfoRow('Visit', '${o['visit_code']}'),
              if (o['confirmed_at'] != null) InfoRow('Confirmed', '${niceDate(o['confirmed_at'])}${o['confirmed_by_label'] != null ? ' · ${o['confirmed_by_label']}' : ''}'),
              if (o['total'] != null) ...[
                if (o['discount'] != null && (FoQty.parse(o['discount']) ?? 0) > 0) InfoRow('Discount', money(o['discount'], o['currency'])),
                if (o['tax'] != null && (FoQty.parse(o['tax']) ?? 0) > 0) InfoRow('Tax', money(o['tax'], o['currency'])),
                InfoRow('Total', money(o['total'], o['currency'])),
              ],
              if (o['note'] != null && '${o['note']}'.isNotEmpty) InfoRow('Note', '${o['note']}'),
              if (o['reject_reason'] != null) InfoRow('Rejected', '${o['reject_reason']}', color: AppColors.error),
              if (o['cancel_reason'] != null) InfoRow('Cancelled', '${o['cancel_reason']}'),
              if ((o['flags'] as List?)?.isNotEmpty == true) ...[const SizedBox(height: 6), FoFlagChips(o['flags'] as List)],
            ])),
            SectionCard(title: 'Products', trailing: Text('${lines.length}', style: AppUi.caption), children: [
              for (final l in lines) _line(l),
            ]),
            if (fulfil.isNotEmpty)
              SectionCard(title: 'Deliveries', children: [
                for (final f in fulfil)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Row(children: [
                    Expanded(child: Text(
                        [f['delivery_code'] ?? 'Office', niceDate(f['delivered_on']), '${f['product_name'] ?? ''} ${foQty(f['qty_base'], '${f['base_unit'] ?? ''}', _units[WfFoStock.productId(f)] ?? const [])}']
                            .where((e) => '$e'.trim().isNotEmpty).join(' · '),
                        style: FoOrderMath.isCancelled(f)
                            ? AppUi.body.copyWith(decoration: TextDecoration.lineThrough, color: AppColors.textSecondary)
                            : AppUi.body)),
                    if (FoOrderMath.isCancelled(f)) const StatusChip(label: 'Cancelled', tone: ChipTone.neutral),
                  ])),
              ]),
          ],
          const SizedBox(height: 48),
        ],
      ),
    );
  }

  Widget _line(Map l) {
    final pid = WfFoStock.productId(l);
    final unit = WfFoStock.baseUnit(l);
    final units = _units[pid] ?? const <FoUnit>[];
    final ordered = l['qty_base'];
    final delivered = l['delivered_base'];
    final remaining = FoOrderMath.remaining(l);   // Field Ops (16 Oct): qty_base − delivered_base, base units
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(WfFoStock.productName(l), style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
        Text([
          'Ordered ${FoQty.text(FoQty.parse(l['qty']) ?? 0)} ${l['unit_name'] ?? unit}',
          if (l['total'] != null) money(l['total'], _o?['currency']),
          if (delivered != null) 'delivered ${foQty(delivered, unit, units)}',
          if (remaining != null && remaining > 0) 'remaining ${foQty(remaining, unit, units)}',
        ].join(' · '), style: AppUi.caption.copyWith(
            color: delivered != null && (FoQty.parse(delivered) ?? 0) >= (FoQty.parse(ordered) ?? 0) ? AppColors.success : null)),
      ]),
    );
  }
}
