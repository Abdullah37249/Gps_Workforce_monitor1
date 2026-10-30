// ═══════════════════════════════════════════════════════════════════════════
// crm_leads_screen.dart — My leads (v10.8, D-104, MOBILE_API.md §25.2)
//   tabs Open / Converted / Disqualified with counts, search, "no response yet" in warning colour.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_refresh.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_lead_form_screen.dart';
import 'crm_lead_screen.dart';
import 'crm_widgets.dart';
import '../FieldOps/fo_widgets.dart' show FoQueuedCards;

class CrmLeadsScreen extends StatefulWidget {
  const CrmLeadsScreen({super.key});
  @override
  State<CrmLeadsScreen> createState() => _CrmLeadsScreenState();
}

class _CrmLeadsScreenState extends State<CrmLeadsScreen> with WfRefreshOnChange<CrmLeadsScreen> {
  // 26 Oct (stale-data audit): a lead HR gave me / changed shows up without leaving the screen
  @override
  Set<String> get refreshTopics => const {'crm'};
  @override
  void onServerChange() => _load();

  static const _tabs = ['open', 'converted', 'disqualified'];
  int _tab = 0;
  String _q = '';
  Timer? _debounce;
  Map<String, dynamic>? _data;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  int _req = 0;   // Audit (15 Oct): only the latest search/tab answer is shown (a slow older one is ignored)

  Future<void> _load() async {
    final req = ++_req;
    try {
      final d = await WfCrm.leads(tab: _tabs[_tab], q: _q);
      if (mounted && req == _req) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = e);
    }
  }

  int _count(String k) => int.tryParse('${(_data?['counts'] as Map?)?[k] ?? 0}') ?? 0;

  Future<void> _open(Widget w) async {
    await Get.to(() => w, preventDuplicates: false);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _data == null ? const <Map<String, dynamic>>[] : WfCrm.items(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'My leads', subtitle: 'Enquiries you follow up'),
      onRefresh: _load,
      bottomBar: AppBottomBar(child: AppButton(label: 'Add lead', icon: Icons.person_add_alt_1_rounded, onPressed: () => _open(const CrmLeadFormScreen()))),
      children: [
        AppTabs(
          // no copy yet (offline): no "(0)" beside a lead waiting to be sent
          labels: _data == null
              ? const ['Open', 'Converted', 'Dropped']
              : ['Open (${_count('open')})', 'Converted (${_count('converted')})', 'Dropped (${_count('disqualified')})'],
          index: _tab,
          onChanged: (i) { setState(() { _tab = i; _data = null; }); _load(); },
        ),
        const SizedBox(height: 10),
        TextField(
          decoration: fieldDecoration('Search name, phone, code…', suffix: const Icon(Icons.search_rounded)),
          onChanged: (v) { _q = v.trim(); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 400), _load); },
        ),
        const SizedBox(height: 10),
        // Audit (15 Oct): the last copy kept on the phone is marked, like Products / Contacts
        if (_data?['offline'] == true)
          const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning, message: 'You are offline: leads from your last visit to this page.'),
        if (_tab == 0) const FoQueuedCards(kind: 'crm_lead', nameKey: 'fullName', fallback: 'Lead'),
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        if (_error != null && _data == null)
          AppNoDataYet(what: 'the leads saved on Work-Force', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.person_search_rounded, title: 'No leads here', message: 'Leads given to you, and those you add, show here.')
        else
          for (final l in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                onTap: () => _open(CrmLeadScreen(id: '${l['id']}')),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('${l['full_name'] ?? ''}', style: AppUi.title)),
                    crmRatingChip(l['rating']?.toString()),
                  ]),
                  Text([l['code'], l['phone'] ?? l['whatsapp'] ?? l['email'], l['source_name']].where((x) => x != null && '$x'.isNotEmpty).join(' · '),
                      style: AppUi.caption),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    crmLeadStatusChip(l['status']?.toString()),
                    if (l['response_late'] == true) const StatusChip(label: 'No response yet', tone: ChipTone.danger, icon: Icons.timer_off_rounded),
                    // v10.10 (run 1, CR2): a next step whose time has passed is shown as overdue
                    if (l['next_activity_at'] != null) WfCrm.isPast(l['next_activity_at'], DateTime.now())
                        ? StatusChip(label: 'Overdue: ${foWhen(l['next_activity_at'])}', tone: ChipTone.danger, icon: Icons.error_outline_rounded)
                        : StatusChip(label: 'Next: ${foWhen(l['next_activity_at'])}', tone: ChipTone.info, icon: Icons.event_rounded),
                  ]),
                ]),
              ),
            ),
        if (rows.isNotEmpty) Text('${rows.length} shown', style: AppUi.caption.copyWith(color: AppColors.textMuted), textAlign: TextAlign.center),
      ],
    );
  }
}
