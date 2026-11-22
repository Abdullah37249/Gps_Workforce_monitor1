// ═══════════════════════════════════════════════════════════════════════════
// fo_my_visits_screen.dart — My visits (v10.0, D-98, MOBILE_API.md §20.3)
// From / To (default today, no future dates), cards (visits, shops, shops visited more
// than once, flagged) and the list with flags; visits still on the phone come first.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_fo_stock.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_shop_detail_screen.dart';
import 'fo_stock_widgets.dart';
import 'fo_widgets.dart';

class FoMyVisitsScreen extends StatefulWidget {
  /// The dates shown first (default today); e.g. the plan's "unplanned visits" of a day.
  final DateTime? from, to;
  const FoMyVisitsScreen({super.key, this.from, this.to});
  @override
  State<FoMyVisitsScreen> createState() => _FoMyVisitsScreenState();
}

class _FoMyVisitsScreenState extends State<FoMyVisitsScreen> {
  late DateTime _from = widget.from ?? foToday(), _to = widget.to ?? widget.from ?? foToday();
  Map<String, dynamic>? _r;
  List<Map<String, dynamic>> _queued = const [];
  Object? _error;
  bool _loading = true;
  bool _slow = false;   // build 96: still loading after foSlowAfter
  Timer? _slowTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  int _gen = 0;   // Audit 23 Oct (F1-02): only the newest date range's reply is shown

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() { _loading = true; _slow = false; });
    _slowTimer?.cancel();
    _slowTimer = Timer(foSlowAfter, () { if (mounted && gen == _gen && _loading) setState(() => _slow = true); });
    final q = (await WfFieldOps.queuedItems()).where((e) => e['kind'] == 'visit').toList();
    if (mounted && gen == _gen) setState(() => _queued = q);   // build 96: the phone's visits show at once
    try {
      final r = await WfFieldOps.visits(_from, _to);
      if (mounted && gen == _gen) setState(() { _r = r; _queued = q; _error = null; _loading = false; _slow = false; });
    } catch (e) {
      if (mounted && gen == _gen) setState(() { _error = e; _queued = q; _loading = false; _slow = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = (_r?['cards'] as Map?) ?? const {};
    final rows = (_r?['rows'] as List?)?.cast<Map>() ?? const <Map>[];
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: 'My visits',
          subtitle: _from == _to ? foDay(_from) : '${foDay(_from)} – ${foDay(_to)}'),
      onRefresh: _load,
      children: [
        AppFilterChips(labels: foQuickLabels, index: foQuickIndex(_from, _to, foToday()), onChanged: (i) {
          final (f, t) = foQuickRange(i, foToday());
          setState(() { _from = f; _to = t; });
          _load();
        }),
        FoDateRange(from: _from, to: _to, onChanged: (f, t) { setState(() { _from = f; _to = t; }); _load(); }),
        StatStrip(items: [
          StatItem('${c['visits'] ?? '–'}', 'Visits'),
          StatItem('${c['shops'] ?? '–'}', 'Shops'),
          StatItem('${c['repeatShops'] ?? '–'}', 'Repeat'),   // F16: same size as the others
          StatItem('${c['flagged'] ?? '–'}', 'Flagged', color: c['flagged'] is int && (c['flagged'] as int) > 0 ? AppColors.warning : null),
        ]),
        if (_queued.isNotEmpty) ...[
          Text('WAITING TO BE SENT', style: AppUi.overline),
          for (final q in _queued)
            AppCard(child: Row(children: [
              IconTile(icon: Icons.schedule_send_rounded, color: AppColors.tealLight, background: AppColors.tealDarkLt, size: 36),
              const SizedBox(width: 10),
              Expanded(child: Text('${(q['body'] as Map?)?['kind'] == 'stock_delivery' ? 'Stock delivery' : 'Visit'} made ${foWhen((q['body'] as Map?)?['at'])} · ${foCount((q['photos'] as List?)?.length ?? 0, 'photo')}', style: AppUi.body.copyWith(fontSize: 13))),
            ])),
        ],
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && _r == null)
          FoNoData(error: _error, what: 'your visits', onRefresh: _load)
        else if (_loading && _r == null && _slow)
          FoCantReach(onRetry: _load)
        else if (_loading && _r == null)
          const AppLoadingList(count: 3)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.fact_check_rounded, title: 'No visits', message: 'No shop visits in these dates.')
        else
          for (final v in rows)
            AppCard(
              // F7: the visit itself (its details, flags, delivery), the shop from there
              // 26 Oct (stale-data audit): asked again on return
              onTap: () async {
                await Get.to(() => FoVisitDetailScreen(visit: Map<String, dynamic>.from(v)), preventDuplicates: false);
                if (mounted) _load();
              },
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${v['shop_name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.title)),
                  if (v['status'] == 'cancelled')
                    const StatusChip(label: 'Cancelled', tone: ChipTone.danger)
                  else if ((v['flagLabels'] as List?)?.isEmpty ?? true)
                    const StatusChip(label: 'OK', tone: ChipTone.success, icon: Icons.check_rounded),
                ]),
                Text('${v['code']} · ${foWhen(v['visited_at'])} · ${foDistance(v['distance_m'])} from the shop', style: AppUi.caption),
                if (v['purpose'] != null || v['area_name'] != null)
                  Text([v['purpose'], v['area_name']].where((e) => e != null).join(' · '), style: AppUi.caption.copyWith(fontSize: 11.5)),
                if (WfFoStock.rowDelivery(v) case final dl?)
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text([
                    'Stock delivery',
                    if (dl['code'] != null) '${dl['code']}',
                    if (dl['status'] != null && '${dl['status']}' != 'active') foDeliveryStatus('${dl['status']}'),
                    if (dl['total'] != null) money(dl['total'], v['currency']),
                  ].join(' · '), style: AppUi.caption.copyWith(fontSize: 12, fontWeight: FontWeight.w600,
                      color: dl['status'] == 'cancelled' ? AppColors.error : AppColors.tealLight)))
                else if (v['kind'] == 'only_visit')
                  Text('Only visit', style: AppUi.caption.copyWith(fontSize: 11.5)),
                if (v['remarks'] != null) Text('${v['remarks']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.body.copyWith(fontSize: 13)),
                if (v['status'] == 'cancelled' && v['cancel_reason'] != null) Text('Reason: ${v['cancel_reason']}', style: AppUi.caption),
                if ((v['flagLabels'] as List?)?.isNotEmpty == true) ...[const SizedBox(height: 6), FoFlagChips(v['flagLabels'] as List)],
              ]),
            ),
      ],
    );
  }
}

/// One visit (test run 1 F7). v10.11 (run 1 F7): loaded from GET /field-ops/visits/:id — the
/// visit's fields and flags, its photos (each fetched with the bearer header), the delivery
/// lines and the orders. The list row shows until the answer comes (and stays when offline);
/// prices are left out when the server hides them (null). 404 → "Visit not found".
class FoVisitDetailScreen extends StatefulWidget {
  final Map<String, dynamic> visit;
  const FoVisitDetailScreen({super.key, required this.visit});
  @override
  State<FoVisitDetailScreen> createState() => _FoVisitDetailScreenState();
}

class _FoVisitDetailScreenState extends State<FoVisitDetailScreen> {
  Map<String, dynamic>? _full;
  Object? _error;
  bool _notFound = false;

  String get _id => '${widget.visit['id'] ?? ''}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_id.isEmpty) return;
    try {
      final r = await WfFieldOps.visit(_id);
      if (mounted) setState(() { _full = r; _error = null; _notFound = false; });
    } on WfApiError catch (e) {
      if (mounted) setState(() { _error = e; _notFound = e.status == 404; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = {...widget.visit, ...?_full};
    final flags = (v['flagLabels'] as List?) ?? const [];
    final photoList = [for (final p in (_full?['photos'] as List? ?? const [])) if (p is Map && (p['fileId'] ?? p['file_id'] ?? p['id']) != null) p];
    final photos = _full != null ? photoList.length
        : v['photo_count'] ?? v['photoCount'] ?? (v['photos'] is List ? (v['photos'] as List).length : null);
    // §20.7: the visit's delivery (the detail's, else the list row's — both carry lines)
    final delivery = v['delivery'] is Map ? Map<String, dynamic>.from(v['delivery'] as Map) : null;
    final orders = [for (final o in (_full?['orders'] as List? ?? const [])) if (o is Map) o];
    final cancelled = v['status'] == 'cancelled';
    String? t(dynamic x) => x == null || '$x'.trim().isEmpty ? null : '$x';
    if (_notFound) {
      return BannerScaffold(
        banner: selfBanner(context, eyebrow: 'VISIT', title: '${widget.visit['code'] ?? 'Visit'}'),
        children: const [AppEmptyState(icon: Icons.search_off_rounded, title: 'Visit not found',
            message: 'This visit is not on the server, or it is not one of yours.')],
      );
    }
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'VISIT', title: '${v['code'] ?? 'Visit'}', subtitle: t(v['shop_name'])),
      onRefresh: _load,
      bottomBar: v['shop_id'] == null ? null : AppBottomBar(child: AppButton(label: 'Open the shop', icon: Icons.storefront_rounded,
          kind: AppButtonKind.secondary, onPressed: () async {
            await Get.to(() => FoShopDetailScreen(shopId: '${v['shop_id']}'), preventDuplicates: false);
            if (mounted) _load();   // 26 Oct (stale-data audit)
          })),
      children: [
        // Owner (17 Oct): never an error — the list row stays on screen when the full visit cannot load
        AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('VISIT DETAILS', style: AppUi.overline)),
            if (cancelled)
              const StatusChip(label: 'Cancelled', tone: ChipTone.danger)
            else if (flags.isEmpty)
              const StatusChip(label: 'OK', tone: ChipTone.success, icon: Icons.check_rounded)
            else
              StatusChip(label: foCount(flags.length, 'flag'), tone: ChipTone.warning, icon: Icons.flag_rounded),
          ]),
          const SizedBox(height: 6),
          for (final (label, value) in [
            ('Shop', t(v['shop_name'])),
            ('When', v['visited_at'] == null ? null : foWhen(v['visited_at'])),
            ('Distance', v['distance_m'] == null ? null
                : '${foDistance(v['distance_m'])} from the shop${v['allowed_m'] != null ? ' · allowed ${foDistance(v['allowed_m'])}' : ''}'),
            ('Purpose', t(v['purpose'])),
            ('Area', t(v['area_name'])),
            ('Kind', v['kind'] == null ? null : WfFoStock.kindLabel(v['kind'])),
            ('Delivery', WfFoStock.rowDelivery(v) == null ? null : [
              '${WfFoStock.rowDelivery(v)!['code'] ?? ''}',
              if (WfFoStock.rowDelivery(v)!['status'] != null) foDeliveryStatus('${WfFoStock.rowDelivery(v)!['status']}'),
            ].where((e) => e.isNotEmpty).join(' · ')),
            ('Orders', orders.isNotEmpty ? null : v['order_codes'] is List ? (v['order_codes'] as List).join(', ') : t(v['order_code'])),
            ('Photos', photos == null ? null : foCount(photos, 'photo')),
            ('Remarks', t(v['remarks'])),
            ('Reason', cancelled ? t(v['cancel_reason']) : null),
          ])
            if (value != null && value.isNotEmpty) InfoRow(label, value),
        ])),
        if (flags.isNotEmpty) SectionCard(title: 'Flags', children: [FoFlagChips(flags)]),
        if (photoList.isNotEmpty)
          SectionCard(title: 'Photos', trailing: Text('${photoList.length}', style: AppUi.caption), children: [
            Wrap(spacing: 8, runSpacing: 8, children: [for (final p in photoList) _photo(p)]),
          ]),
        if (delivery != null) _delivery(delivery, v['currency']),
        if (orders.isNotEmpty)
          SectionCard(title: 'Orders', children: [
            for (final o in orders)
              InfoRow('${o['code'] ?? 'Order'}${o['status'] != null ? ' · ${o['status']}' : ''}',
                  [if (o['total'] != null) money(o['total'], o['currency'] ?? v['currency']), if (o['created_at'] != null) foWhen(o['created_at'])].join(' · ')),
          ]),
        if (_full == null && _error == null && _id.isNotEmpty) const AppLoadingList(count: 1),
      ],
    );
  }

  // Contract (15 Oct): GET /field-ops/visits/:id/photos/:fileId with the bearer token (bytes cached
  // in memory by WfFieldOps.visitPhoto); a photo not loaded yet shows a plain tile — tap to load.
  Widget _photo(Map p) {
    const size = 96.0;
    final fileId = '${p['fileId'] ?? p['file_id'] ?? p['id'] ?? ''}';
    return GestureDetector(
      onTap: () => showDialog(context: context, builder: (_) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: Stack(children: [
            Positioned.fill(child: InteractiveViewer(child: Center(child: _FoVisitPhoto(visitId: _id, fileId: fileId, fit: BoxFit.contain)))),
            Positioned(top: 8, right: 8, child: SafeArea(child: IconButton(icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => Navigator.pop(context)))),
          ]))),
      child: Stack(children: [
        ClipRRect(borderRadius: BorderRadius.circular(8),
            child: _FoVisitPhoto(visitId: _id, fileId: fileId, fit: BoxFit.cover, size: size)),
        if (p['reused'] == true)
          const Positioned(left: 4, bottom: 4, child: StatusChip(label: 'Reused', tone: ChipTone.warning)),
      ]),
    );
  }

  /// Delivery lines; a price / total only when the server sent one (null = prices hidden).
  Widget _delivery(Map<String, dynamic> d, dynamic currency) {
    // rows may be snake_case (detail) or camelCase (list rows, §20.7)
    final lines = [for (final l in (d['lines'] is List ? d['lines'] as List : d['deliveryLines'] is List ? d['deliveryLines'] as List : const [])) if (l is Map) {
      for (final e in l.entries) '${e.key}'.replaceAllMapped(RegExp(r'[A-Z]'), (m) => '_${m[0]!.toLowerCase()}'): e.value}];
    // the totals sit in `totals` or on the delivery itself (…totals); null = prices hidden
    final Map totals = d['totals'] is Map ? d['totals'] as Map : d;
    final cur = d['currency'] ?? totals['currency'] ?? currency;
    return SectionCard(title: 'Delivery${d['code'] != null ? ' ${d['code']}' : ''}', trailing: Text('${lines.isNotEmpty ? lines.length : (d['lines'] is num ? d['lines'] : 0)}', style: AppUi.caption), children: [
      if (d['status'] == 'cancelled')
        Text('Cancelled by the office — the stock went back to you.', style: AppUi.caption.copyWith(color: AppColors.error)),
      if (d['overBalance'] == true || d['over_balance'] == true)
        Text('Delivered more than the stock held — flagged for the office.', style: AppUi.caption.copyWith(color: AppColors.warning)),
      for (final l in lines)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${l['product_name'] ?? ''}', style: AppUi.body.copyWith(fontWeight: FontWeight.w600)),
            Text([
              '${FoQty.text(FoQty.parse(l['qty']) ?? 0)} ${l['unit_name'] ?? ''}'.trim(),
              if (l['unit_price'] != null) '@ ${money(l['unit_price'], cur)}',
              if ((FoQty.parse(l['discount_pct']) ?? 0) > 0) '${FoQty.text(FoQty.parse(l['discount_pct'])!)}% off',
              if (l['total'] != null) money(l['total'], cur),
              if (l['order_code'] != null) 'Order ${l['order_code']}',
            ].join(' · '), style: AppUi.caption),
            if (l['over_base'] != null && (FoQty.parse(l['over_base']) ?? 0) > 0)
              Text('More than held: ${FoQty.text(FoQty.parse(l['over_base'])!)}', style: AppUi.caption.copyWith(color: AppColors.warning)),
          ]),
        ),
      for (final (k, label) in const [('subtotal', 'Subtotal'), ('discount', 'Discount'), ('tax', 'Tax'), ('total', 'Total')])
          if (totals[k] != null) InfoRow(label, money(totals[k], cur)),
    ]);
  }
}

/// One visit photo's bytes (Contract 15 Oct): loading spinner; not loaded → a plain tile, tap to load
/// (Owner 17 Oct: never an error).
class _FoVisitPhoto extends StatefulWidget {
  final String visitId, fileId;
  final BoxFit fit;
  final double? size;
  const _FoVisitPhoto({required this.visitId, required this.fileId, required this.fit, this.size});
  @override
  State<_FoVisitPhoto> createState() => _FoVisitPhotoState();
}

class _FoVisitPhotoState extends State<_FoVisitPhoto> {
  late Future<Uint8List> _f = _get();
  Future<Uint8List> _get() => widget.fileId.isEmpty
      ? Future.error(const WfApiError(404, 'NOT_FOUND', 'No photo id'))
      : WfFieldOps.visitPhoto(widget.visitId, widget.fileId);

  @override
  Widget build(BuildContext context) {
    final w = widget.size;
    return FutureBuilder<Uint8List>(
      future: _f,
      builder: (_, s) {
        if (s.hasData) {
          return Image.memory(s.data!, width: w, height: w, fit: widget.fit, gaplessPlayback: true,
              errorBuilder: (_, __, ___) => _broken(w));
        }
        if (s.hasError) return _broken(w);
        return SizedBox(width: w ?? 96, height: w ?? 96, child: const Center(child: SizedBox(width: 20, height: 20,
            child: CircularProgressIndicator(strokeWidth: 2))));
      },
    );
  }

  Widget _broken(double? w) => SizedBox(width: w ?? 160, height: w ?? 160, child: Material(
        color: Colors.black12,
        child: InkWell(
          onTap: () => setState(() => _f = _get()),
          child: const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.image_outlined),
            Text('Tap to load', style: TextStyle(fontSize: 11)),
          ]),
        ),
      ));
}

/// §20.7: a delivery's status in plain words (the office cancels it with its visit).
String foDeliveryStatus(String s) => switch (s) {
      'cancelled' => 'Cancelled',
      'active' || 'posted' || 'done' || 'completed' => 'Delivered',
      '' => '',
      _ => s[0].toUpperCase() + s.substring(1).replaceAll('_', ' '),
    };
