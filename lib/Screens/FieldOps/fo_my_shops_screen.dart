// ═══════════════════════════════════════════════════════════════════════════
// fo_my_shops_screen.dart — My shops (v10.0, D-98, MOBILE_API.md §20.2)
// Every shop I added: waiting for approval / approved / not approved (with the reason) /
// merged into another shop (the same shop already existed). Shops still on the phone first.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'fo_add_shop_screen.dart';
import 'fo_shop_detail_screen.dart';
import 'fo_widgets.dart';

const _statusText = {
  'pending': ('Waiting for approval', ChipTone.warning, Icons.hourglass_top_rounded),
  'active': ('Approved', ChipTone.success, Icons.check_circle_rounded),
  'inactive': ('Inactive', ChipTone.neutral, Icons.pause_circle_rounded),
  'closed': ('Closed', ChipTone.neutral, Icons.block_rounded),
  'rejected': ('Not approved', ChipTone.danger, Icons.cancel_rounded),
  'merged': ('Same as another shop', ChipTone.info, Icons.merge_rounded),
};

class FoMyShopsScreen extends StatefulWidget {
  const FoMyShopsScreen({super.key});
  @override
  State<FoMyShopsScreen> createState() => _FoMyShopsScreenState();
}

class _FoMyShopsScreenState extends State<FoMyShopsScreen> with WfRefreshOnChange<FoMyShopsScreen> {
  // 26 Oct (stale-data audit): approvals by the office show without leaving the screen
  @override
  Set<String> get refreshTopics => const {'fieldops'};
  @override
  void onServerChange() => _load();

  List<Map<String, dynamic>>? _rows;
  List<Map<String, dynamic>> _queued = const [];
  Object? _error;
  int _tab = 0;   // All · Waiting · Not approved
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

  Future<void> _load() async {
    _slowTimer?.cancel();
    _slowTimer = Timer(foSlowAfter, () { if (mounted && _rows == null) setState(() => _slow = true); });
    final q = (await WfFieldOps.queuedItems()).where((e) => e['kind'] == 'shop').toList();
    if (mounted) setState(() => _queued = q);   // the shops on the phone show at once
    try {
      final r = await WfFieldOps.myShops();
      if (mounted) setState(() { _rows = r; _queued = q; _error = null; _slow = false; });
    } catch (e) {
      if (mounted) setState(() { _error = e; _queued = q; _slow = false; });
    } finally {
      _slowTimer?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _rows ?? const <Map<String, dynamic>>[];
    final rows = switch (_tab) {
      1 => all.where((r) => r['status'] == 'pending').toList(),
      2 => all.where((r) => r['status'] == 'rejected' || r['status'] == 'merged').toList(),
      _ => all,
    };
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'FIELD OPERATIONS', title: 'My shops', subtitle: 'Shops you added and their approval'),
      onRefresh: _load,
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.tealLight,
        icon: const Icon(Icons.add_business_rounded, color: Colors.white),
        label: const Text('Add shop', style: TextStyle(color: Colors.white)),
        onPressed: () async { await Get.to(() => const FoAddShopScreen()); _load(); },
      ),
      children: [
        // build 96: shops still on the phone count too (added, waiting to be sent / approved)
        StatStrip(items: [
          StatItem('${all.length + _queued.length}', 'Added'),
          StatItem('${all.where((r) => r['status'] == 'pending').length + _queued.length}', 'Waiting', color: AppColors.warning),
          StatItem('${all.where((r) => r['status'] == 'active').length}', 'Approved', color: AppColors.success),
        ]),
        AppFilterChips(labels: const ['All', 'Waiting', 'Not approved'], index: _tab, onChanged: (i) => setState(() => _tab = i)),
        for (final q in _queued)
          AppCard(child: Row(children: [
            IconTile(icon: Icons.schedule_send_rounded, color: AppColors.tealLight, background: AppColors.tealDarkLt, size: 36),
            const SizedBox(width: 10),
            Expanded(child: Text('${(q['body'] as Map?)?['name'] ?? 'Shop'} · waiting to be sent', style: AppUi.body.copyWith(fontSize: 13))),
          ])),
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && _rows == null)
          FoNoData(error: _error, what: 'the shops you added', onRefresh: _load)
        else if (_rows == null && _slow)
          FoCantReach(onRetry: _load)
        else if (_rows == null)
          const AppLoadingList(count: 3)
        else if (rows.isEmpty && _queued.isEmpty)
          const AppEmptyState(icon: Icons.storefront_rounded, title: 'No shops', message: 'Shops you add appear here with their approval.')
        else
          for (final s in rows)
            AppCard(
              onTap: s['status'] == 'rejected' || s['status'] == 'merged' ? null : () async {
                await Get.to(() => FoShopDetailScreen(shopId: '${s['id']}'));
                if (mounted) _load();   // 26 Oct (stale-data audit)
              },
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${s['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.title)),
                  () {
                    final st = _statusText[s['status']] ?? ('${s['status']}', ChipTone.neutral, Icons.circle_outlined);
                    return StatusChip(label: st.$1, tone: st.$2, icon: st.$3);
                  }(),
                ]),
                Text('${s['code']} · added ${foWhen(s['created_at'])}', style: AppUi.caption),
                if (s['status'] == 'rejected' && s['decision_note'] != null)
                  Padding(padding: const EdgeInsets.only(top: 4), child: Text('Reason: ${s['decision_note']}', style: AppUi.body.copyWith(fontSize: 13, color: AppColors.error))),
                if (s['status'] == 'merged')
                  Padding(padding: const EdgeInsets.only(top: 4), child: Text(
                      'Already registered as ${s['merged_into_name']} (${s['merged_into_code']}); your visits were moved there.', style: AppUi.caption)),
              ]),
            ),
        const SizedBox(height: 60),
      ],
    );
  }
}
