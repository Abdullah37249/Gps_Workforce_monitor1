// ═══════════════════════════════════════════════════════════════════════════
// crm_activities_screen.dart — Today (v10.8, D-104, MOBILE_API.md §25.4)
//   my activities: Today / Overdue / Upcoming / Done. A planned one: done (outcome + next step)
//   or cancel (reason); a planned visit: check in; a visit in progress: check out.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../Services/wf_crm.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_visit_screen.dart';
import 'crm_widgets.dart';

class CrmActivitiesScreen extends StatefulWidget {
  const CrmActivitiesScreen({super.key});
  @override
  State<CrmActivitiesScreen> createState() => _CrmActivitiesScreenState();
}

class _CrmActivitiesScreenState extends State<CrmActivitiesScreen> with WfRefreshOnChange<CrmActivitiesScreen> {
  // server batch: crm_activity_assigned refreshes the list
  @override
  Set<String> get refreshTopics => const {'crm'};
  @override
  void onServerChange() => _load();

  static const _tabs = ['today', 'overdue', 'upcoming', 'done'];
  int _tab = 0;
  Map<String, dynamic>? _data;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _gen = 0;   // Audit 23 Oct (F1-02): only the newest tab's reply is shown

  Future<void> _load() async {
    final gen = ++_gen;
    try {
      final d = await WfCrm.activities(tab: _tabs[_tab]);
      if (mounted && gen == _gen) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted && gen == _gen) setState(() => _error = e);
    }
  }

  int _c(String k) => int.tryParse('${(_data?['counts'] as Map?)?[k] ?? 0}') ?? 0;

  Future<void> _tap(Map a) async {
    if (a['type'] == 'visit' && a['status'] == 'planned') {
      // a planned visit is checked in (or out, when it is in progress) on the visit screen
      await Get.to(() => CrmVisitScreen(activity: a), preventDuplicates: false);
      _load();
      return;
    }
    await crmActivityActions(context, a, onChanged: _load);
  }

  @override
  Widget build(BuildContext context) {
    final rows = _data == null ? const <Map<String, dynamic>>[] : WfCrm.items(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'My activities', subtitle: 'Calls, meetings, visits and follow-ups'),
      onRefresh: _load,
      children: [
        AppFilterChips(
          labels: ['Today (${_c('today')})', 'Overdue (${_c('overdue')})', 'Upcoming (${_c('upcoming')})', 'Done'],
          index: _tab,
          onChanged: (i) { setState(() { _tab = i; _data = null; }); _load(); },
        ),
        const SizedBox(height: 10),
        // Owner (17 Oct): never an error — a failed refresh keeps the list; nothing saved yet: AppNoDataYet
        if (_error != null && _data == null)
          AppNoDataYet(what: 'your activities', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          AppEmptyState(icon: Icons.event_available_rounded, title: _tab == 1 ? 'Nothing overdue' : 'Nothing here',
              message: 'Plan the next step on a lead or deal and it shows here.')
        else
          for (final a in rows) Padding(padding: const EdgeInsets.only(bottom: 8), child: CrmActivityTile(a, onTap: () => _tap(a))),
      ],
    );
  }
}
