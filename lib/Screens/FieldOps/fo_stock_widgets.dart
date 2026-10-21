// ═══════════════════════════════════════════════════════════════════════════
// fo_stock_widgets.dart — shared pieces of stock, delivery and order screens (v10.10, §20.6–20.9)
//   product picker (catalogue, saved copy offline), quantity/unit/discount sheet, line list.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../AppColors.dart';
import '../../Services/wf_fo_stock.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_widgets.dart' show FoNoData;

/// "58 Piece (2 Carton + 10)".
String foQty(dynamic base, String baseUnit, List<FoUnit> units) => FoQty.packs(base, baseUnit, units);

/// Picks a product from the catalogue, then its unit, quantity and discount. Null = cancelled.
/// [onlyProducts] limits the list (e.g. a return can only name products the employee holds).
/// [held] (a return, test run 1 F6/F11): what the employee holds per product in base units — the
/// list shows it instead of the price and the quantity cannot go above it.
Future<FoLine?> foPickLine(BuildContext context, {Set<String>? onlyProducts, bool allowDiscount = true, Map<String, double>? held}) async {
  final item = await showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _CatalogSheet(onlyProducts: onlyProducts, held: held),
  );
  if (item == null || !context.mounted) return null;
  final id = '${item['id']}';
  final units = WfFoStock.unitsOf(item);
  return foEditLine(context, productId: id, productName: '${item['name'] ?? ''}',
      units: units, defaultUnit: WfFoStock.defaultUnitOf(item, units), maxDiscount: allowDiscount ? (FoQty.parse(item['_maxDiscount']) ?? 0) : 0,
      showPrices: held == null && item['_showPrices'] == true, currency: item['_currency']?.toString(), maxBase: held?[id]);
}

/// Quantity / unit / discount for one product. [openBase] caps an order line (§20.9);
/// [maxBase] caps a return at the stock held (base units).
Future<FoLine?> foEditLine(BuildContext context, {required String productId, required String productName,
    required List<FoUnit> units, double maxDiscount = 0, bool showPrices = false, FoLine? current,
    String? orderLineId, double? openBase, String? currency, double? maxBase, FoUnit? defaultUnit}) {
  return showModalBottomSheet<FoLine>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _LineSheet(productId: productId, productName: productName, units: units, maxDiscount: maxDiscount,
        showPrices: showPrices, current: current, orderLineId: orderLineId, openBase: openBase, currency: currency, maxBase: maxBase,
        defaultUnit: defaultUnit),
  );
}

/// Pure (F11): "PKR 15 per Piece" / "15 per Piece" when the currency is not known.
String foPriceText(double price, String unit, String? currency) =>
    '${currency == null || currency.isEmpty ? '' : '$currency '}${FoQty.text(price)} per $unit';

/// Pure (F6): the error for a return line above the stock held, or null.
String? foOverHeldError(FoLine line, double? heldBase, String baseUnit) {
  if (heldBase == null || line.base <= heldBase + 1e-9) return null;
  return heldBase <= 1e-9 ? 'You hold none of this product.' : 'You hold only ${FoQty.qtyUnit(heldBase, baseUnit)}.';
}

/// Withdraw a stock return or an order (F13: the office is told, not HR). Reason or null.
/// The dialog is never closed by a tap outside it (G4: a double tap must not answer for the user).
Future<String?> foConfirmWithdraw(BuildContext context, String what) async {
  final ctrl = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (c) => AlertDialog(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconTile(icon: Icons.undo_rounded, color: AppColors.error, background: AppColors.errorBg, size: 56),
        const SizedBox(height: 12),
        Text('Withdraw $what?'),
      ]),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Your office will see that you withdrew it. You can send a new one later.', style: AppUi.caption),
        const SizedBox(height: 10),
        TextField(controller: ctrl, maxLength: 300, decoration: fieldDecoration('Reason (optional)')),
      ]),
      actions: [
        Row(children: [
          Expanded(child: AppButton(label: 'Keep it', kind: AppButtonKind.secondary, height: 48, onPressed: () => Navigator.pop(c, false))),
          const SizedBox(width: 10),
          Expanded(child: AppButton(label: 'Withdraw', kind: AppButtonKind.danger, height: 48, onPressed: () => Navigator.pop(c, true))),
        ]),
      ],
    ),
  );
  final reason = ctrl.text.trim();
  Future.delayed(const Duration(milliseconds: 500), ctrl.dispose);
  return ok == true ? reason : null;
}

class _CatalogSheet extends StatefulWidget {
  final Set<String>? onlyProducts;
  final Map<String, double>? held;
  const _CatalogSheet({this.onlyProducts, this.held});
  @override
  State<_CatalogSheet> createState() => _CatalogSheetState();
}

class _CatalogSheetState extends State<_CatalogSheet> {
  final _q = TextEditingController();
  Timer? _debounce;
  Map<String, dynamic>? _cat;
  Object? _error;
  bool _loading = true;
  String? _currency;

  @override
  void initState() {
    super.initState();
    WfFoStock.savedCurrency().then((c) { if (mounted && c != null) setState(() => _currency = c); });
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final c = await WfFoStock.catalog(q: _q.text.trim());
      if (mounted) setState(() { _cat = c; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _cat;
    var items = c == null ? const <Map<String, dynamic>>[] : WfFoStock.catalogItems(c);
    if (widget.onlyProducts != null) items = items.where((i) => widget.onlyProducts!.contains('${i['id']}')).toList();
    final cur = WfFoStock.currency(c) ?? _currency;
    return SafeArea(child: Padding(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 12 + MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(height: MediaQuery.of(context).size.height * 0.75, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Choose a product', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        TextField(controller: _q, textInputAction: TextInputAction.search,
            decoration: fieldDecoration('Search name or code', suffix: const Icon(Icons.search_rounded)),
            onChanged: (_) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 350), _load);
            }),
        if (c?['_cached'] == true) ...[
          const SizedBox(height: 8),
          AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning, message: c?['_pricesFrom'] != null
              ? 'Saved copy — you are offline. Prices from ${niceDate(c!['_pricesFrom'])}.'
              : 'Saved copy — you are offline. New products show when you are online.'),
        ],
        const SizedBox(height: 8),
        Expanded(child: _loading && c == null
            ? const Center(child: CircularProgressIndicator())
            : _error != null && c == null
                // Owner (17 Oct): never an error — saved copy or AppNoDataYet
                ? FoNoData(error: _error, what: 'the products', onRefresh: _load)
                : items.isEmpty
                    ? const AppEmptyState(icon: Icons.inventory_2_outlined, title: 'No products', message: 'No product matches.')
                    : ListView.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final it = items[i];
                          final units = WfFoStock.unitsOf(it);
                          final held = widget.held?['${it['id']}'];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('${it['name'] ?? ''}', style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
                            subtitle: Text([
                              if (it['code'] != null) '${it['code']}',
                              // a return shows what I hold, not the price (F11)
                              if (widget.held != null)
                                'You hold ${FoQty.packs(held ?? 0, units.isEmpty ? '' : units.first.name, units)}'
                              else ...[
                                units.map((u) => u.id == null ? u.name : '${u.name} (${FoQty.text(u.size)})').join(' · '),
                                if (c != null && WfFoStock.showPrices(c) && units.isNotEmpty && units.first.price != null)
                                  foPriceText(units.first.price!, units.first.name, cur),
                              ],
                            ].join(' · '), style: AppUi.caption),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.pop(context, {...it,
                              '_showPrices': c != null && WfFoStock.showPrices(c),
                              '_currency': cur,
                              '_maxDiscount': c == null ? 0 : WfFoStock.maxDiscount(c)}),
                          );
                        })),
      ])),
    ));
  }
}

class _LineSheet extends StatefulWidget {
  final String productId, productName;
  final List<FoUnit> units;
  final double maxDiscount;
  final bool showPrices;
  final FoLine? current;
  final String? orderLineId;
  final double? openBase;
  final String? currency;
  final double? maxBase;
  final FoUnit? defaultUnit;   // Owner (21 Oct, Pixel): the product's default sale unit
  const _LineSheet({required this.productId, required this.productName, required this.units, required this.maxDiscount,
      required this.showPrices, this.current, this.orderLineId, this.openBase, this.currency, this.maxBase, this.defaultUnit});
  @override
  State<_LineSheet> createState() => _LineSheetState();
}

class _LineSheetState extends State<_LineSheet> {
  late FoUnit _unit = widget.current?.unit ?? widget.defaultUnit ?? widget.units.first;
  late final _qty = TextEditingController(text: widget.current == null ? '' : FoQty.text(widget.current!.qty));
  late final _disc = TextEditingController(text: widget.current?.discountPct == null ? '' : FoQty.text(widget.current!.discountPct!));
  String? _error;
  bool _closing = false;   // F2: the second tap of a double tap on Add does nothing

  @override
  void dispose() {
    _qty.dispose();
    _disc.dispose();
    super.dispose();
  }

  void _done() {
    if (_closing) return;
    final q = FoQty.parse(_qty.text);
    if (q == null || q <= 0) { setState(() => _error = 'Enter a quantity above 0'); return; }
    final d = FoQty.parse(_disc.text);
    if (d != null && (d < 0 || d > widget.maxDiscount)) {
      setState(() => _error = 'Discount can be at most ${FoQty.text(widget.maxDiscount)}%');
      return;
    }
    final line = FoLine(productId: widget.productId, productName: widget.productName, unit: _unit, qty: q,
        discountPct: d, orderLineId: widget.orderLineId, openBase: widget.openBase);
    if (!FoLedger.fitsOrderLine(line)) {
      final base = widget.units.firstWhere((u) => u.id == null, orElse: () => widget.units.first);
      setState(() => _error = 'Only ${foQty(widget.openBase, base.name, widget.units)} is still open on this order');
      return;
    }
    final base = widget.units.firstWhere((u) => u.id == null, orElse: () => widget.units.first);
    final over = foOverHeldError(line, widget.maxBase, base.name);
    if (over != null) { setState(() => _error = over); return; }
    _closing = true;
    FocusScope.of(context).unfocus();
    Navigator.pop(context, line);
  }

  @override
  Widget build(BuildContext context) {
    final price = _unit.price;
    return SafeArea(child: Padding(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 12 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.productName, style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800)),
        if (widget.openBase != null)
          Text('Open on the order: ${foQty(widget.openBase, widget.units.first.name, widget.units)}', style: AppUi.caption),
        if (widget.maxBase != null)
          Text('You hold ${foQty(widget.maxBase, widget.units.first.name, widget.units)}', style: AppUi.caption),
        const SizedBox(height: 12),
        if (widget.units.length > 1)
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final u in widget.units)
              ChoiceChip(
                label: Text(u.id == null ? u.name : '${u.name} · ${FoQty.text(u.size)}'),
                selected: u.id == _unit.id,
                onSelected: (_) => setState(() => _unit = u),
              ),
          ]),
        const SizedBox(height: 12),
        TextField(controller: _qty, autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,9}(\.\d{0,3})?'))],
            decoration: fieldDecoration('Quantity (${_unit.name})')),
        if (widget.maxDiscount > 0 && widget.orderLineId == null) ...[
          const SizedBox(height: 10),
          TextField(controller: _disc,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,3}(\.\d{0,2})?'))],
              decoration: fieldDecoration('Discount % (optional)', helper: 'Up to ${FoQty.text(widget.maxDiscount)}%')),
        ],
        if (widget.showPrices && price != null && widget.orderLineId == null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text('List price ${foPriceText(price, _unit.name, widget.currency)}', style: AppUi.caption)),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: AppUi.caption.copyWith(color: AppColors.error))),
        const SizedBox(height: 14),
        AppButton(label: 'Add', icon: Icons.check_rounded, onPressed: _done),
      ]),
    ));
  }
}

/// The lines entered so far, with edit and remove.
class FoLineList extends StatelessWidget {
  final List<FoLine> lines;
  final ValueChanged<int> onEdit;
  final ValueChanged<int> onRemove;
  final Map<String, double> shortfall;
  /// Show the list price of extra lines (catalogue showPrices); order lines use the order's price.
  final bool showPrices;
  final String? currency;
  /// §20.7: the server's refusal of a line (400 lines.N.*), shown under it in plain words.
  final Map<int, String> errors;
  const FoLineList({super.key, required this.lines, required this.onEdit, required this.onRemove, this.shortfall = const {}, this.showPrices = false, this.currency, this.errors = const {}});

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) return Text('No products added yet.', style: AppUi.caption);
    return Column(children: [
      for (var i = 0; i < lines.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: errors.containsKey(i) ? AppColors.errorBg : shortfall.containsKey(lines[i].productId) ? AppColors.warningBg : null,
            onTap: () => onEdit(i),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(lines[i].productName, style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
                Text([
                  FoQty.qtyUnit(lines[i].qty, lines[i].unit.name),
                  if (lines[i].discountPct != null && lines[i].discountPct! > 0) '${FoQty.text(lines[i].discountPct!)}% off',
                  if (lines[i].orderLineId != null) 'fills an order',
                  if (showPrices && lines[i].orderLineId == null && lines[i].unit.price != null)
                    '≈ ${currency == null || currency!.isEmpty ? '' : '${currency!} '}${FoQty.text(lines[i].qty * lines[i].unit.price! * (1 - (lines[i].discountPct ?? 0) / 100))}',
                  if (shortfall.containsKey(lines[i].productId)) 'more than you hold',
                ].join(' · '), style: AppUi.caption),
                if (errors[i] != null) Text(errors[i]!, style: AppUi.caption.copyWith(color: AppColors.error)),
              ])),
              IconButton(tooltip: 'Remove', icon: const Icon(Icons.close_rounded), onPressed: () => onRemove(i)),
            ]),
          ),
        ),
    ]);
  }
}

/// "1 line", "3 lines" (a count with its noun, singular or plural).
String foCount(Object? n, String noun, [String? plural]) {
  final v = int.tryParse('$n') ?? num.tryParse('$n')?.round() ?? 0;
  return '$v ${v == 1 ? noun : (plural ?? '${noun}s')}';
}

/// Return request: products whose line asks for more than the last stock count (base units),
/// plus [refused] (the product the server refused last time). Value = the balance held.
Map<String, double> foReturnShortfall(List<FoLine> lines, Map<String, double> balances, {String? refused}) {
  final out = <String, double>{};
  for (final l in lines) {
    final held = balances[l.productId] ?? 0;
    if (l.base > held + 1e-9 || l.productId == refused) out[l.productId] = held;
  }
  return out;
}
