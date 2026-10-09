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
  const FoMyVisitsScreen({super.key});
  @override
  State<FoMyVisitsScreen> createState() => _FoMyVisitsScreenState();
}

class _FoMyVisitsScreenState extends State<FoMyVisitsScreen> {
  DateTime _from = foToday(), _to = foToday();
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
          StatItem('${c['repeatShops'] ?? '–'}', 'Repeat shops'),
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
              onTap: () => Get.to(() => FoShopDetailScreen(shopId: '${v['shop_id']}')),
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
