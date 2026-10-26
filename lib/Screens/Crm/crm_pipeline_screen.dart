// ═══════════════════════════════════════════════════════════════════════════
// crm_pipeline_screen.dart — My pipeline (v10.8, D-104, MOBILE_API.md §25.3)
//   tabs Open / Won / Lost; open deals filtered by stage chips (pipeline → stages) with the value
//   per stage; "stuck" deals (not moved for the stage's days) in warning colour.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_deal_screen.dart';
import 'crm_widgets.dart';

class CrmPipelineScreen extends StatefulWidget {
  const CrmPipelineScreen({super.key});
  @override
  State<CrmPipelineScreen> createState() => _CrmPipelineScreenState();
}

class _CrmPipelineScreenState extends State<CrmPipelineScreen> with WfRefreshOnChange<CrmPipelineScreen> {
  // 26 Oct (stale-data audit): a deal HR moved / gave me shows up on the open list
  @override
  Set<String> get refreshTopics => const {'crm'};
  @override
  void onServerChange() => _refresh();

  static const _tabs = ['open', 'won', 'lost'];
  int _tab = 0;
  String? _stageId;   // null = all stages
  String _q = '';
  Timer? _debounce;
  Map<String, dynamic>? _data, _home;
  Object? _error;
  bool _homeTried = false;

  @override
  void initState() {
    super.initState();
    _loadHome();
    _load();
  }

  // 26 Oct (stale-data audit): the kept stages / lost reasons at once, then the fresh /crm/home
  Future<void> _loadHome() => crmHomeLive((h) { if (mounted) setState(() { _home = h ?? _home; _homeTried = true; }); });

  Future<void> _refresh() => Future.wait([_load(), _loadHome()]);

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  int _req = 0;   // Audit (15 Oct): only the latest search/tab answer is shown (a slow older one is ignored)

  Future<void> _load() async {
    final req = ++_req;
    try {
      final d = await WfCrm.deals(tab: _tabs[_tab], q: _q);
      if (mounted && req == _req) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = e);
    }
  }

  String _c(String k) => '${(_data?['counts'] as Map?)?[k] ?? 0}';

  @override
  Widget build(BuildContext context) {
    final all = _data == null ? const <Map<String, dynamic>>[] : WfCrm.items(_data!);
    final cur = all.isNotEmpty ? all.first['currency'] : _home?['currency'];
    // stages of the pipelines my open deals are in, in pipeline order
    final stages = <Map>[];
    for (final p in (((_home?['lists'] as Map?)?['pipelines']) as List? ?? const [])) {
      for (final s in ((p as Map)['stages'] as List? ?? const [])) {
        if ((s as Map)['kind'] == 'open' && all.any((d) => d['stage_id'] == s['id'])) stages.add(s);
      }
    }
    final rows = _tab == 0 && _stageId != null ? all.where((d) => d['stage_id'] == _stageId).toList() : all;
    double sum(Iterable<Map> l) => l.fold(0.0, (a, d) => a + (double.tryParse('${d['value'] ?? 0}') ?? 0));
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'My pipeline', subtitle: _data == null ? null : 'Open ${crmMoney(_c('open_value'), cur)} · won ${crmMoney(_c('won_value'), cur)}'),
      onRefresh: _refresh,   // 26 Oct (stale-data audit): stages / pipelines too
      children: [
        if (_homeTried && _home == null)
          const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
              message: 'The stages are not on this phone yet. Connect to the internet and pull to refresh.'),
        AppTabs(labels: ['Open (${_c('open')})', 'Won (${_c('won')})', 'Lost (${_c('lost')})'], index: _tab,
            onChanged: (i) { setState(() { _tab = i; _data = null; _stageId = null; }); _load(); }),
        const SizedBox(height: 10),
        TextField(
          decoration: fieldDecoration('Search deal, customer, code…', suffix: const Icon(Icons.search_rounded)),
          onChanged: (v) { _q = v.trim(); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 400), _load); },
        ),
        if (_tab == 0 && stages.isNotEmpty) ...[
          const SizedBox(height: 10),
          AppFilterChips(
            labels: ['All', for (final s in stages) '${foName(s)} (${all.where((d) => d['stage_id'] == s['id']).length})'],
            index: _stageId == null ? 0 : 1 + stages.indexWhere((s) => s['id'] == _stageId),
            onChanged: (i) => setState(() => _stageId = i == 0 ? null : '${stages[i - 1]['id']}'),
          ),
        ],
        const SizedBox(height: 10),
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        if (_error != null && _data == null)
          AppNoDataYet(what: 'your deals', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.view_kanban_rounded, title: 'No deals here', message: 'Make a deal from a lead, or ask your office to give you one.')
        else ...[
          if (_tab == 0) Text('${rows.length} ${rows.length == 1 ? 'deal' : 'deals'} · ${crmMoney(sum(rows), cur)}', style: AppUi.caption),   // v10.10 (run 1, CR11): "1 deal"
          const SizedBox(height: 6),
          for (final d in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                onTap: () async { await Get.to(() => CrmDealScreen(id: '${d['id']}'), preventDuplicates: false); _load(); },
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('${d['title'] ?? ''}', style: AppUi.title)),
                    Text(crmMoney(d['value'], d['currency']), style: AppUi.title.copyWith(color: AppColors.tealLight, fontSize: 14)),
                  ]),
                  Text([d['code'], d['contact_name'] ?? d['company_name']].where((x) => x != null).join(' · '), style: AppUi.caption),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    StatusChip(label: '${d['stage_name'] ?? ''} · ${d['probability'] ?? 0}%',
                        tone: d['status'] == 'won' ? ChipTone.success : d['status'] == 'lost' ? ChipTone.neutral : ChipTone.info),
                    if (d['rotting'] == true) const StatusChip(label: 'Stuck', tone: ChipTone.warning, icon: Icons.hourglass_bottom_rounded),
                    // v10.10 (run 1, CR2): a next step whose time has passed is shown as overdue
                    if (d['next_activity_at'] != null) WfCrm.isPast(d['next_activity_at'], DateTime.now())
                        ? StatusChip(label: 'Overdue: ${foWhen(d['next_activity_at'])}', tone: ChipTone.danger, icon: Icons.error_outline_rounded)
                        : StatusChip(label: 'Next: ${foWhen(d['next_activity_at'])}', tone: ChipTone.info, icon: Icons.event_rounded),
                  ]),
                ]),
              ),
            ),
        ],
      ],
    );
  }
}
