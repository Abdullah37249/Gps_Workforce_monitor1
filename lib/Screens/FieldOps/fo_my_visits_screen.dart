// ═══════════════════════════════════════════════════════════════════════════
// fo_my_visits_screen.dart — My visits (v10.0, D-98, MOBILE_API.md §20.3)
// From / To (default today, no future dates), cards (visits, shops, shops visited more
// than once, flagged) and the list with flags; visits still on the phone come first.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final q = (await WfFieldOps.queuedItems()).where((e) => e['kind'] == 'visit').toList();
    try {
      final r = await WfFieldOps.visits(_from, _to);
      if (mounted) setState(() { _r = r; _queued = q; _error = null; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _error = e; _queued = q; _loading = false; });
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
              Expanded(child: Text('Visit made ${foWhen((q['body'] as Map?)?['at'])} · ${foCount((q['photos'] as List?)?.length ?? 0, 'photo')}', style: AppUi.body.copyWith(fontSize: 13))),
            ])),
        ],
        if (_error != null && _r == null)
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
        else if (_loading && _r == null)
          const AppLoadingList(count: 3)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.fact_check_rounded, title: 'No visits', message: 'No shop visits in these dates.')
        else
          for (final v in rows)
            AppCard(
              // F7: the visit itself (its details, flags, delivery), the shop from there
              onTap: () => Get.to(() => FoVisitDetailScreen(visit: Map<String, dynamic>.from(v)), preventDuplicates: false),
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
  Map<String, String>? _headers;
  Object? _error;
  bool _notFound = false;

  String get _id => '${widget.visit['id'] ?? ''}';

  @override
  void initState() {
    super.initState();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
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
    final photoList = [for (final p in (_full?['photos'] as List? ?? const [])) if (p is Map && p['url'] != null) p];
    final photos = _full != null ? photoList.length
        : v['photo_count'] ?? v['photoCount'] ?? (v['photos'] is List ? (v['photos'] as List).length : null);
    final delivery = _full?['delivery'] is Map ? Map<String, dynamic>.from(_full!['delivery'] as Map) : null;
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
          kind: AppButtonKind.secondary, onPressed: () => Get.to(() => FoShopDetailScreen(shopId: '${v['shop_id']}'), preventDuplicates: false))),
      children: [
        if (_error != null && _full == null)
          AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
              message: 'Could not load the whole visit (${errorText(_error!)}). Pull down to try again.'),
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
            ('Kind', v['kind'] == 'stock_delivery' ? 'Stock delivery' : null),
            ('Delivery', t(v['delivery_code'])),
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

  Widget _photo(Map p) {
    final url = WfFieldOps.photoUrl('${p['url']}', WfApi.base);
    const size = 96.0;
    if (_headers == null) return const SizedBox(width: size, height: size);
    Widget img(BoxFit fit, {double? w}) => Image.network(url, headers: _headers, width: w, height: w, fit: fit,
        errorBuilder: (_, __, ___) => SizedBox(width: w, height: w, child: const Icon(Icons.broken_image_outlined)));
    return GestureDetector(
      onTap: () => showDialog(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: img(BoxFit.contain)))),
      child: Stack(children: [
        ClipRRect(borderRadius: BorderRadius.circular(8), child: img(BoxFit.cover, w: size)),
        if (p['reused'] == true)
          const Positioned(left: 4, bottom: 4, child: StatusChip(label: 'Reused', tone: ChipTone.warning)),
      ]),
    );
  }

  /// Delivery lines; a price / total only when the server sent one (null = prices hidden).
  Widget _delivery(Map<String, dynamic> d, dynamic currency) {
    final lines = [for (final l in (d['lines'] as List? ?? const [])) if (l is Map) l];
    // the totals sit in `totals` or on the delivery itself (…totals); null = prices hidden
    final Map totals = d['totals'] is Map ? d['totals'] as Map : d;
    final cur = d['currency'] ?? totals['currency'] ?? currency;
    return SectionCard(title: 'Delivery', trailing: Text('${lines.length}', style: AppUi.caption), children: [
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
