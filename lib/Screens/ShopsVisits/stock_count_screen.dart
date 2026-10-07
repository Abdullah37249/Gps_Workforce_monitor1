import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../AppColors.dart';
import '../../ui/app_ui.dart';

// ═══════════════════════════════════════════════════════════════════════════
// stock_count_screen.dart
//
// Full-screen stock entry for a shop visit. Lists the products assigned to
// the employee (product_stock GET) with an inline QTY input per product and
// returns the entered quantities on "Save".
// ═══════════════════════════════════════════════════════════════════════════

/// One row of STOCK_ASSIGNMENTS for a product.
class StockAssignment {
  final String assignId;
  final int qty;
  final DateTime? assignDate;
  final String time; // server-formatted, e.g. "06-OCT-2026 04:06 PM"
  final String assignedBy;

  const StockAssignment({
    required this.assignId,
    required this.qty,
    required this.assignDate,
    required this.time,
    required this.assignedBy,
  });

  /// "06-OCT-2026 04:06 PM" if the server sent it, else the assign date.
  String get label {
    if (time.isNotEmpty) return time;
    final d = assignDate;
    if (d == null) return '—';
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day.toString().padLeft(2, '0')} ${m[d.month - 1]} ${d.year}';
  }
}

/// A product assigned to the employee (from STOCK_ASSIGNMENTS + PRD_PRODUCTS).
class StockProduct {
  final String id;
  final String code;
  final String name;
  final String uom;
  final int assignedQty;

  /// Individual assignments, newest first.
  final List<StockAssignment> assignments;

  const StockProduct({
    required this.id,
    required this.code,
    required this.name,
    required this.uom,
    required this.assignedQty,
    this.assignments = const [],
  });

  StockAssignment? get latest => assignments.isEmpty ? null : assignments.first;

  /// Builds the product list from the API rows. A product assigned more than
  /// once is merged into one line with the quantities added up.
  static List<StockProduct> fromRows(List<Map<String, dynamic>> rows) {
    String s(Map<String, dynamic> r, String k) =>
        (r[k] ?? r[k.toUpperCase()] ?? '').toString().trim();
    int n(Map<String, dynamic> r, String k) =>
        num.tryParse(s(r, k))?.toInt() ?? 0;

    final byId = <String, StockProduct>{};
    for (final r in rows) {
      final id = s(r, 'product_id');
      if (id.isEmpty) continue;
      final prev = byId[id];
      final assignment = StockAssignment(
        assignId: s(r, 'assign_id'),
        qty: n(r, 'qty'),
        assignDate: DateTime.tryParse(s(r, 'assign_date'))?.toLocal(),
        time: s(r, 'time'),
        assignedBy: s(r, 'user_id'),
      );
      // Rows arrive newest first (ORDER BY assign_date DESC, assign_id DESC).
      byId[id] = StockProduct(
        id: id,
        code: s(r, 'product_code'),
        name: s(r, 'product_name').isEmpty ? 'Product $id' : s(r, 'product_name'),
        uom: s(r, 'uom'),
        assignedQty: (prev?.assignedQty ?? 0) + assignment.qty,
        assignments: [...?prev?.assignments, assignment],
      );
    }
    final list = byId.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }
}

class StockCountScreen extends StatefulWidget {
  final String shopName;
  final List<StockProduct> products;

  /// product id → quantity already entered.
  final Map<String, int> initial;

  /// Re-fetches the assigned stock (pull-to-refresh / app resume).
  final Future<List<StockProduct>> Function()? onRefresh;

  const StockCountScreen({
    super.key,
    required this.shopName,
    required this.products,
    this.initial = const {},
    this.onRefresh,
  });

  @override
  State<StockCountScreen> createState() => _StockCountScreenState();
}

class _StockCountScreenState extends State<StockCountScreen>
    with WidgetsBindingObserver {
  static const _brand = AppColors.tealLight;
  static const _ink = AppColors.textPrimary;
  static const _muted = AppColors.textSecondary;
  static const _divider = AppColors.divider;
  static const _danger = AppColors.error;
  static const _fieldFill = Color(0xFFF4F6F5);

  final Map<String, TextEditingController> _qty = {};
  final _searchCtrl = TextEditingController();

  late List<StockProduct> _products = widget.products;
  String _query = '';
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ensureControllers();
  }

  // Adds an input for any product that doesn't have one yet; quantities
  // already typed are kept across refreshes.
  void _ensureControllers() {
    for (final p in _products) {
      _qty.putIfAbsent(p.id, () {
        final q = widget.initial[p.id] ?? 0;
        return TextEditingController(text: q > 0 ? '$q' : '');
      });
    }
  }

  Future<void> _refresh() async {
    final fetch = widget.onRefresh;
    if (fetch == null) return;
    final fresh = await fetch();
    if (!mounted) return;
    setState(() {
      _products = fresh;
      _ensureControllers();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final c in _qty.values) {
      c.dispose();
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  int _qtyOf(String id) => int.tryParse(_qty[id]?.text ?? '') ?? 0;

  bool _isOver(StockProduct p) => _qtyOf(p.id) > p.assignedQty;

  Map<String, int> get _entered => {
        for (final p in _products)
          if (_qtyOf(p.id) > 0) p.id: _qtyOf(p.id),
      };

  int get _totalQty => _entered.values.fold(0, (sum, q) => sum + q);

  List<StockProduct> get _overLimit =>
      _products.where(_isOver).toList();

  List<StockProduct> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _products;
    return _products
        .where((p) =>
            p.name.toLowerCase().contains(q) ||
            p.code.toLowerCase().contains(q))
        .toList();
  }

  void _onQtyChanged() => setState(() => _dirty = true);

  void _clearAll() {
    for (final c in _qty.values) {
      c.clear();
    }
    setState(() => _dirty = true);
  }

  void _save() {
    FocusScope.of(context).unfocus();
    final over = _overLimit;
    if (over.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            over.length == 1
                ? '${over.first.name}: only ${over.first.assignedQty} ${over.first.uom} assigned'
                : '${over.length} products exceed the assigned quantity',
            style: const TextStyle(color: Colors.white),
          ),
          backgroundColor: _danger,
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.all(16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
      return;
    }
    HapticFeedback.lightImpact();
    Navigator.pop(context, _entered);
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('The stock you entered will not be saved.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: _danger),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    final bannerH = AppUi.bannerHeight + MediaQuery.of(context).padding.top;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.surface,
        body: Column(
          children: [
            // Banner overlaps the search box by AppUi.overlap (no gap left behind).
            SizedBox(
              height: bannerH - AppUi.overlap,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: bannerH,
                child: AppBanner(
                  eyebrow: 'Shop stock',
                  title: widget.shopName,
                  subtitle:
                      '${_products.length} assigned product${_products.length == 1 ? '' : 's'}',
                  leading: BannerBackButton(
                    onTap: () => Navigator.maybePop(context),
                  ),
                  action: BannerIconButton(
                    icon: Icons.restart_alt_rounded,
                    tooltip: 'Clear all',
                    onTap: _entered.isEmpty ? null : _clearAll,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: _searchBox(),
            ),
            Expanded(
              child: RefreshIndicator(
                color: _brand,
                onRefresh: _refresh,
                child: filtered.isEmpty
                    ? ListView(children: [_noResults()])
                    : _productList(filtered),
              ),
            ),
          ],
        ),
        bottomNavigationBar: _bottomBar(),
      ),
    );
  }

  Widget _searchBox() {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _divider),
        boxShadow: AppUi.liftShadow,
      ),
      child: TextField(
        controller: _searchCtrl,
        onChanged: (v) => setState(() => _query = v),
        style: const TextStyle(fontSize: 15, color: _ink),
        decoration: InputDecoration(
          hintText: 'Search product or code',
          hintStyle: TextStyle(color: _muted.withValues(alpha: 0.7)),
          prefixIcon: const Icon(Icons.search_rounded, color: _brand, size: 20),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18, color: _muted),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _query = '');
                  },
                ),
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: _brand, width: 1.6),
          ),
        ),
      ),
    );
  }

  Widget _productList(List<StockProduct> items) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(AppUi.rCard),
            border: Border.all(color: _divider),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _tableHeader(),
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: _divider),
                _productRow(items[i]),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _tableHeader() {
    const style = TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w800,
      color: _muted,
      letterSpacing: 1.1,
    );
    return Container(
      color: _fieldFill,
      padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
      child: const Row(
        children: [
          Expanded(child: Text('PRODUCT', style: style)),
          SizedBox(
              width: 76,
              child: Text('QTY', style: style, textAlign: TextAlign.center)),
        ],
      ),
    );
  }

  Widget _productRow(StockProduct p) {
    final active = _qtyOf(p.id) > 0;
    final over = _isOver(p);
    final accent = over ? _danger : _brand;
    return Container(
      decoration: BoxDecoration(
        color: over
            ? AppColors.errorBg.withValues(alpha: 0.5)
            : active
                ? AppColors.tealSurface.withValues(alpha: 0.45)
                : Colors.white,
        border: Border(
          left: BorderSide(
              color: active ? accent : Colors.transparent, width: 3),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(13, 12, 14, 12),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
            onTap: () => _showDetails(p),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _ink,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 3),
                Text.rich(
                  TextSpan(
                    children: [
                      if (p.code.isNotEmpty) TextSpan(text: '${p.code}  ·  '),
                      const TextSpan(text: 'Assigned '),
                      TextSpan(
                        text: '${p.assignedQty} ${p.uom}'.trim(),
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: over ? _danger : AppColors.tealDark,
                        ),
                      ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 11.5, color: _muted),
                ),
                if (p.latest != null) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(Icons.schedule_rounded,
                          size: 12, color: _muted.withValues(alpha: 0.8)),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Last ${p.latest!.label}'
                          '${p.assignments.length > 1 ? '  ·  ${p.assignments.length} assignments' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11,
                              color: _muted.withValues(alpha: 0.9)),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.info_outline_rounded,
                          size: 13, color: _brand.withValues(alpha: 0.8)),
                    ],
                  ),
                ],
              ],
            ),
            ),
          ),
          const SizedBox(width: 10),
          _qtyField(p, over),
        ],
      ),
    );
  }

  // ── Product details sheet ──────────────────────────────────────────────────
  void _showDetails(StockProduct p) {
    FocusScope.of(context).unfocus();
    final entered = _qtyOf(p.id);
    final remaining = p.assignedQty - entered;

    Widget stat(String label, String value, {Color? color}) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
            decoration: BoxDecoration(
              color: _fieldFill,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: _divider),
            ),
            child: Column(
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: color ?? _ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(label,
                    style: const TextStyle(fontSize: 11, color: _muted)),
              ],
            ),
          ),
        );

    Widget info(IconData icon, String label, String value) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: [
              Icon(icon, size: 17, color: _brand),
              const SizedBox(width: 10),
              SizedBox(
                width: 96,
                child: Text(label,
                    style: const TextStyle(
                        fontSize: 13,
                        color: _muted,
                        fontWeight: FontWeight.w600)),
              ),
              Expanded(
                child: Text(value.isEmpty ? '—' : value,
                    style: const TextStyle(
                        fontSize: 13.5,
                        color: _ink,
                        fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        );

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _divider,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.tealSurface,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.inventory_2_outlined,
                          color: _brand, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.name,
                              style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: _ink)),
                          const SizedBox(height: 2),
                          Text(p.code,
                              style: const TextStyle(
                                  fontSize: 12.5, color: _muted)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    stat('Assigned', '${p.assignedQty}',
                        color: AppColors.tealDark),
                    const SizedBox(width: 8),
                    stat('Entered', '$entered'),
                    const SizedBox(width: 8),
                    stat('Remaining', '$remaining',
                        color: remaining < 0 ? _danger : _ink),
                  ],
                ),
                const SizedBox(height: 18),
                info(Icons.qr_code_rounded, 'Product code', p.code),
                info(Icons.straighten_rounded, 'Unit (UOM)', p.uom),
                info(Icons.tag_rounded, 'Product ID', p.id),
                if (p.latest != null)
                  info(Icons.schedule_rounded, 'Last assigned',
                      p.latest!.label),
                const SizedBox(height: 6),
                Text(
                  'ASSIGNMENT HISTORY (${p.assignments.length})',
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: _muted,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: _divider),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < p.assignments.length; i++) ...[
                        if (i > 0) const Divider(height: 1, color: _divider),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(p.assignments[i].label,
                                        style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            color: _ink)),
                                    const SizedBox(height: 2),
                                    Text(
                                      [
                                        if (p.assignments[i].assignId.isNotEmpty)
                                          '#${p.assignments[i].assignId}',
                                        if (p.assignments[i].assignedBy.isNotEmpty)
                                          'by ${p.assignments[i].assignedBy}',
                                      ].join('  ·  '),
                                      style: const TextStyle(
                                          fontSize: 11.5, color: _muted),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                '+${p.assignments[i].qty} ${p.uom}'.trim(),
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.tealDark,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _qtyField(StockProduct p, bool over) {
    final ctrl = _qty[p.id]!;
    final has = (int.tryParse(ctrl.text) ?? 0) > 0;
    final color = over ? _danger : _brand;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(
          color: has || over ? color.withValues(alpha: 0.7) : _divider,
          width: 1.2),
    );
    return SizedBox(
      width: 76,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 42,
            child: TextField(
              controller: ctrl,
              onChanged: (_) => _onQtyChanged(),
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: over ? _danger : (has ? AppColors.tealDark : _ink),
              ),
              decoration: InputDecoration(
                hintText: '0',
                hintStyle: TextStyle(
                    color: _muted.withValues(alpha: 0.45),
                    fontWeight: FontWeight.w600),
                filled: true,
                fillColor: has || over ? Colors.white : _fieldFill,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
                border: border,
                enabledBorder: border,
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: color, width: 1.8),
                ),
              ),
            ),
          ),
          if (p.uom.isNotEmpty || over) ...[
            const SizedBox(height: 3),
            Text(
              over ? 'Max ${p.assignedQty}' : p.uom,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: over ? _danger : _muted,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _noResults() {
    return Padding(
      padding: const EdgeInsets.only(top: 40),
      child: Column(
        children: [
          Icon(Icons.search_off_rounded,
              size: 36, color: _muted.withValues(alpha: 0.5)),
          const SizedBox(height: 8),
          const Text('No matching products',
              style: TextStyle(fontSize: 14, color: _muted)),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final count = _entered.length;
    final overCount = _overLimit.length;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: const Border(top: BorderSide(color: _divider)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(
          18, 12, 16, 12 + MediaQuery.of(context).padding.bottom),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  count == 0
                      ? 'No products added'
                      : '$count product${count == 1 ? '' : 's'}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  overCount > 0
                      ? '$overCount over assigned qty'
                      : 'Total qty $_totalQty',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: overCount > 0 ? _danger : _muted,
                    fontWeight:
                        overCount > 0 ? FontWeight.w700 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 50,
            child: ElevatedButton(
              onPressed: _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: _brand,
                foregroundColor: Colors.white,
                minimumSize: const Size(140, 50),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppUi.rButton),
                ),
              ),
              child: const Text('Save stock'),
            ),
          ),
        ],
      ),
    );
  }
}
