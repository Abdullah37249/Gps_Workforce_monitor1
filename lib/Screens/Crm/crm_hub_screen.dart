// ═══════════════════════════════════════════════════════════════════════════
// crm_hub_screen.dart — CRM (v10.8, D-104, MOBILE_API.md §25.1)
//
// The ONE entry of the module (menu "CRM", and the CRM tab of the bottom bar). It replaces the
// old real-estate "Visit List" (customers, visits, follow-ups). Cards:
//   My leads · Add lead · Pipeline · Today · Visit · Contacts · My numbers
//   v10.9 (CRM 2, each only when in the company's package): Products · My commissions · My target
//   (this month's target progress is also shown under My numbers).
// Badges from GET /crm/home (counts); items made offline are sent from here too.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import '../../Services/wf_modules.dart';
import '../../Services/wf_refresh.dart';
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_field_ops.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_activities_screen.dart';
import 'crm_commissions_screen.dart';
import 'crm_contacts_screen.dart';
import 'crm_lead_form_screen.dart';
import 'crm_leads_screen.dart';
import 'crm_pipeline_screen.dart';
import 'crm_products_screen.dart';
import 'crm_target_screen.dart';
import 'crm_visit_screen.dart';
import 'crm_widgets.dart';

import '../HomeScreenComponents/app_bottom_navbar.dart';
import '../../ui/nav_guard.dart';
class CrmHubScreen extends StatefulWidget {
  const CrmHubScreen({super.key});
  @override
  State<CrmHubScreen> createState() => _CrmHubScreenState();
}

class _CrmHubScreenState extends State<CrmHubScreen> with WfRefreshOnChange<CrmHubScreen> {
  // Owner (17 Oct): reloads when HR changes this; closes when the company switches CRM off
  @override
  Set<String> get refreshTopics => const {'crm', 'features'};
  @override
  void onServerChange() async {
    if (!(WfModules.crmOn)) {
      if (mounted) WfRefresh.closeTurnedOff(context, 'CRM');
      return;
    }
    if (mounted) _load();
  }

  Map<String, dynamic>? _home;
  Map<String, dynamic>? _openVisit, _perf;
  CrmParts _parts = const CrmParts();
  Object? _error;
  List<String> _refused = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await WfFieldOps.syncQueue();   // what was made offline goes first, so the counts include it
    final refused = await WfFieldOps.takeRefused();
    final open = await WfCrm.openVisit();
    final parts = await WfCrm.parts();
    Map<String, dynamic>? perf;
    if (parts.targets) {
      try { perf = await WfCrm.performance(); } catch (_) {/* not entitled / offline: no target card */}
    }
    if (mounted) setState(() { _parts = parts; _perf = perf; });
    try {
      final h = await WfCrm.home();
      if (mounted) setState(() { _home = h; _error = null; _openVisit = open; if (refused.isNotEmpty) _refused = refused; });
      // Infinix offline test (30 Oct): the hub said "1 open lead" offline but My leads had never
      // been opened, so it had no saved copy — keep the open list too while online
      unawaited(WfCrm.leads().then((_) {}, onError: (_) {}));
    } catch (e) {
      // Audit (15 Oct): a 403 is shown as "Not enabled"; other errors show the last copy marked as such
      final cached = WfCrm.notEntitled(e) ? null : await WfCrm.cachedHome();
      if (cached != null) cached['offline'] = true;
      if (mounted) setState(() { _home = cached; _error = cached == null ? e : null; _openVisit = open; if (refused.isNotEmpty) _refused = refused; });
    }
  }

  Future<void> _open(Widget screen) async {
    final r = NavGuard.to(() => screen, key: screen.runtimeType.toString());
    if (r == null) return;   // double tap: already opening
    await r;
    _load();
  }

  int _n(String k) => int.tryParse('${(_home?['counts'] as Map?)?[k] ?? 0}') ?? 0;
  // v10.12 (P1 crm): the My leads badge = counts.open_leads (the Open tab); waiting_leads if missing
  int _leadsBadge() => leadsBadge(_home?['counts'] as Map?);
  String _v(String k) => '${(_home?['counts'] as Map?)?[k] ?? 0}';

  @override
  Widget build(BuildContext context) {
    final h = _home;
    final cur = h?['currency'];
    return BannerScaffold(
      banner: AppBanner(eyebrow: 'CRM', title: 'Leads & customers', subtitle: h == null ? null : 'Today · ${foDay(foToday())}',
          leading: const BannerBackButton()),
      onRefresh: _load,
      // Same bottom bar as the other tabs (CRM is tab 6). Home pops back to the home screen.
      bottomNavigationBar: AppBottomNavBar(
        currentIndex: 6,
        onTap: (_) => Navigator.of(context).popUntil((r) => r.isFirst),
      ),
      children: [
        // Owner (17 Oct): never an error — the last copy is shown when there is one; with nothing saved
        // yet, AppNoDataYet (a CRM outside the plan is explained neutrally)
        if (_error != null && h == null)
          WfCrm.notEntitled(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not enabled', message: errorText(_error!))
              : AppNoDataYet(what: 'your leads and customers', onRefresh: _load)
        else if (h == null)
          const AppLoadingList(count: 3)
        else ...[
          StatStrip(items: [
            StatItem('${_n('open_leads')}', 'Open leads'),
            StatItem('${_n('open_deals')}', 'Open deals'),
            StatItem('${_n('overdue')}', 'Overdue', color: _n('overdue') > 0 ? AppColors.warning : null),
          ]),
          if (h['offline'] == true)
            const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
                message: 'Offline copy — numbers may be out of date. Leads, contacts, activities and visits you save now are kept on this phone and sent when you are online.'),
          ValueListenableBuilder<int>(
            valueListenable: WfFieldOps.queued,
            builder: (_, n, __) => n == 0
                ? const SizedBox.shrink()
                : AppInfoBanner(icon: Icons.schedule_send_rounded, tone: InfoTone.info,
                    message: n == 1 ? '1 item is waiting to be sent.' : '$n items are waiting to be sent.', actionLabel: 'Send now', onAction: _load),
          ),
          for (final m in _refused) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: 'Not accepted: $m'),
          if (_openVisit != null)
            AppInfoBanner(icon: Icons.timelapse_rounded, tone: InfoTone.info,
                message: 'Visit in progress: ${_openVisit!['customer'] ?? _openVisit!['subject'] ?? ''} (since ${foWhen(_openVisit!['at'])})',
                actionLabel: 'Check out', onAction: () => _open(CrmVisitScreen(resume: _openVisit))),
          // Owner (17 Oct): tiles as tall as their content on every phone (AppGrid), never width-sized
          AppGrid(
            columns: 2,
            children: [
              // v10.10 (run 1, CR2): the badge is the number of open leads (what the list shows);
              // the ones still waiting for a first answer are counted under "My numbers"
              _HubCard(icon: Icons.person_search_rounded, title: 'My leads', caption: 'New enquiries to follow up',
                  badge: _leadsBadge(), warn: _n('waiting_leads') > 0, onTap: () => _open(const CrmLeadsScreen())),
              _HubCard(icon: Icons.person_add_alt_1_rounded, title: 'Add lead', caption: 'Works offline too',
                  onTap: () => _open(const CrmLeadFormScreen())),
              _HubCard(icon: Icons.view_kanban_rounded, title: 'Pipeline', caption: 'My deals by stage',
                  badge: _n('open_deals'), onTap: () => _open(const CrmPipelineScreen())),
              _HubCard(icon: Icons.today_rounded, title: 'Today', caption: 'Calls, meetings, follow-ups',
                  badgeText: _n('overdue') > 0 ? '${_n('today')} · ${_n('overdue')} late' : _n('today') > 0 ? '${_n('today')}' : null,
                  warn: _n('overdue') > 0, onTap: () => _open(const CrmActivitiesScreen())),
              _HubCard(icon: Icons.add_location_alt_rounded, title: 'Visit', caption: _openVisit != null ? 'Visit in progress' : 'Check in at a customer',
                  badgeText: _openVisit != null ? 'Open' : null, onTap: () => _open(CrmVisitScreen(resume: _openVisit))),
              _HubCard(icon: Icons.contacts_rounded, title: 'Contacts', caption: 'Search, call, add',
                  onTap: () => _open(const CrmContactsScreen())),
              if (_parts.products)
                _HubCard(icon: Icons.inventory_2_rounded, title: 'Products', caption: "Today's prices", onTap: () => _open(const CrmProductsScreen())),
              if (_parts.commissions)
                _HubCard(icon: Icons.payments_rounded, title: 'My commissions', caption: 'Earned, approved, paid', onTap: () => _open(const CrmCommissionsScreen())),
              if (_parts.targets)
                _HubCard(icon: Icons.flag_rounded, title: 'My target', caption: 'This month',
                    badgeText: _perf?['score'] == null ? null : '${_perf!['score']}', onTap: () => _open(const CrmTargetScreen())),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(title: 'My numbers', children: [
            InfoRow('Open pipeline', crmMoney(_v('open_value'), cur)),
            InfoRow('Won this month', crmMoney(_v('won_month'), cur), color: AppColors.success),
            InfoRow('Leads waiting', '${_n('waiting_leads')}', color: _n('waiting_leads') > 0 ? AppColors.warning : null),
          ]),
          if (_parts.targets && _perf != null) CrmTargetCard(_perf!, currency: cur, onTap: () => _open(const CrmTargetScreen())),
        ],
      ],
    );
  }
}

class _HubCard extends StatelessWidget {
  final IconData icon;
  final String title, caption;
  final int badge;
  final String? badgeText;
  final bool warn;
  final VoidCallback onTap;
  const _HubCard({required this.icon, required this.title, required this.caption, required this.onTap, this.badge = 0, this.badgeText, this.warn = false});

  @override
  Widget build(BuildContext context) {
    // Fixed-size grid tile: cap text growth so a larger text size still fits.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.05,
      child: AppCard(
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          IconTile(icon: icon, size: 42),
          const SizedBox(width: 6),
          // owner (17 Oct): the badge shrinks on a narrow tile instead of overflowing
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: badgeText != null || badge > 0
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: warn ? AppColors.warningBg : AppColors.tealSurface, borderRadius: BorderRadius.circular(999)),
                        child: Text(badgeText ?? '$badge', maxLines: 1, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: warn ? AppColors.warning : AppColors.tealLight)),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ]),
        const Spacer(),
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.title),
        const SizedBox(height: 2),
        Text(caption, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption.copyWith(fontSize: 11.5)),
      ]),
    ),
    );
  }
}

/// Pure (v10.12 (P1 crm)): the My leads badge — counts.open_leads, else the older waiting_leads.
int leadsBadge(Map? counts) =>
    int.tryParse('${counts?['open_leads'] ?? counts?['waiting_leads'] ?? 0}') ?? 0;
