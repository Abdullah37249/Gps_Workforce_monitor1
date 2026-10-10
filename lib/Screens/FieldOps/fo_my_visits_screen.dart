// ═══════════════════════════════════════════════════════════════════════════
// fo_my_visits_screen.dart — My visits (v10.0, D-98, MOBILE_API.md §20.3)
// From / To (default today, no future dates), cards (visits, shops, shops visited more
// than once, flagged) and the list with flags; visits still on the phone come first.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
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

/// One visit (test run 1 F7): what the visit list knows about it — time, distance, purpose,
/// remarks, flags, delivery / order — and the shop. The photos stay with the office: the server
/// has no visit-photo route for the phone yet.
class FoVisitDetailScreen extends StatelessWidget {
  final Map<String, dynamic> visit;
  const FoVisitDetailScreen({super.key, required this.visit});

  @override
  Widget build(BuildContext context) {
    final v = visit;
    final flags = (v['flagLabels'] as List?) ?? const [];
    final photos = v['photo_count'] ?? v['photoCount'] ?? (v['photos'] is List ? (v['photos'] as List).length : null);
    final cancelled = v['status'] == 'cancelled';
    String? t(dynamic x) => x == null || '$x'.trim().isEmpty ? null : '$x';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'VISIT', title: '${v['code'] ?? 'Visit'}', subtitle: t(v['shop_name'])),
      bottomBar: v['shop_id'] == null ? null : AppBottomBar(child: AppButton(label: 'Open the shop', icon: Icons.storefront_rounded,
          kind: AppButtonKind.secondary, onPressed: () => Get.to(() => FoShopDetailScreen(shopId: '${v['shop_id']}'), preventDuplicates: false))),
      children: [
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
            ('Orders', v['order_codes'] is List ? (v['order_codes'] as List).join(', ') : t(v['order_code'])),
            ('Photos', photos == null ? null : foCount(photos, 'photo')),
            ('Remarks', t(v['remarks'])),
            ('Reason', cancelled ? t(v['cancel_reason']) : null),
          ])
            if (value != null && value.isNotEmpty) InfoRow(label, value),
        ])),
        if (flags.isNotEmpty) SectionCard(title: 'Flags', children: [FoFlagChips(flags)]),
        Text('Visit photos are kept with your office.', style: AppUi.caption),
      ],
    );
  }
}
