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

/// "58 Piece (2 Carton + 10)".
String foQty(dynamic base, String baseUnit, List<FoUnit> units) => FoQty.packs(base, baseUnit, units);

/// Picks a product from the catalogue, then its unit, quantity and discount. Null = cancelled.
/// [onlyProducts] limits the list (e.g. a return can only name products the employee holds).
Future<FoLine?> foPickLine(BuildContext context, {Set<String>? onlyProducts, bool allowDiscount = true}) async {
  final item = await showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _CatalogSheet(onlyProducts: onlyProducts),
  );
  if (item == null || !context.mounted) return null;
  return foEditLine(context, productId: '${item['id']}', productName: '${item['name'] ?? ''}',
      units: WfFoStock.unitsOf(item), maxDiscount: allowDiscount ? (FoQty.parse(item['_maxDiscount']) ?? 0) : 0,
      showPrices: item['_showPrices'] == true);
}

/// Quantity / unit / discount for one product. [openBase] caps an order line (§20.9).
Future<FoLine?> foEditLine(BuildContext context, {required String productId, required String productName,
    required List<FoUnit> units, double maxDiscount = 0, bool showPrices = false, FoLine? current,
    String? orderLineId, double? openBase}) {
  return showModalBottomSheet<FoLine>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _LineSheet(productId: productId, productName: productName, units: units, maxDiscount: maxDiscount,
        showPrices: showPrices, current: current, orderLineId: orderLineId, openBase: openBase),
  );
}

class _CatalogSheet extends StatefulWidget {
  final Set<String>? onlyProducts;
  const _CatalogSheet({this.onlyProducts});
  @override
  State<_CatalogSheet> createState() => _CatalogSheetState();
}

class _CatalogSheetState extends State<_CatalogSheet> {
  final _q = TextEditingController();
  Timer? _debounce;
  Map<String, dynamic>? _cat;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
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
                ? AppEmptyState(icon: Icons.inventory_2_outlined, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
                : items.isEmpty
                    ? const AppEmptyState(icon: Icons.inventory_2_outlined, title: 'No products', message: 'No product matches.')
                    : ListView.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final it = items[i];
                          final units = WfFoStock.unitsOf(it);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('${it['name'] ?? ''}', style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
                            subtitle: Text([
                              if (it['code'] != null) '${it['code']}',
                              units.map((u) => u.id == null ? u.name : '${u.name} (${FoQty.text(u.size)})').join(' · '),
                              if (c != null && WfFoStock.showPrices(c) && units.isNotEmpty && units.first.price != null)
                                '${FoQty.text(units.first.price!)} per ${units.first.name}',
                            ].join(' · '), style: AppUi.caption),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.pop(context, {...it,
                              '_showPrices': c != null && WfFoStock.showPrices(c),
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
  const _LineSheet({required this.productId, required this.productName, required this.units, required this.maxDiscount,
      required this.showPrices, this.current, this.orderLineId, this.openBase});
  @override
  State<_LineSheet> createState() => _LineSheetState();
}

class _LineSheetState extends State<_LineSheet> {
  late FoUnit _unit = widget.current?.unit ?? widget.units.first;
  late final _qty = TextEditingController(text: widget.current == null ? '' : FoQty.text(widget.current!.qty));
  late final _disc = TextEditingController(text: widget.current?.discountPct == null ? '' : FoQty.text(widget.current!.discountPct!));
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _disc.dispose();
    super.dispose();
  }

  void _done() {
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
          Padding(padding: const EdgeInsets.only(top: 8), child: Text('List price ${FoQty.text(price)} per ${_unit.name}', style: AppUi.caption)),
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
  const FoLineList({super.key, required this.lines, required this.onEdit, required this.onRemove, this.shortfall = const {}, this.showPrices = false});

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) return Text('No products added yet.', style: AppUi.caption);
    return Column(children: [
      for (var i = 0; i < lines.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: shortfall.containsKey(lines[i].productId) ? AppColors.warningBg : null,
            onTap: () => onEdit(i),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(lines[i].productName, style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
                Text([
                  '${FoQty.text(lines[i].qty)} ${lines[i].unit.name}',
                  if (lines[i].discountPct != null && lines[i].discountPct! > 0) '${FoQty.text(lines[i].discountPct!)}% off',
                  if (lines[i].orderLineId != null) 'fills an order',
                  if (showPrices && lines[i].orderLineId == null && lines[i].unit.price != null)
                    '≈ ${FoQty.text(lines[i].qty * lines[i].unit.price! * (1 - (lines[i].discountPct ?? 0) / 100))}',
                  if (shortfall.containsKey(lines[i].productId)) 'more than you hold',
                ].join(' · '), style: AppUi.caption),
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
