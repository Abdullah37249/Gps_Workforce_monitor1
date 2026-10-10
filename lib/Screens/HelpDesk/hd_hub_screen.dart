// ═══════════════════════════════════════════════════════════════════════════
// hd_hub_screen.dart — Help Desk (v10.10, D-109, MOBILE_API.md §26)
//
// The ONE entry of the module (menu "Help Desk", and the "More" sheet of the bottom bar). Cards:
//   My tickets · Team queue · New ticket · Customers · Resolved · Field jobs (v10.10 HD 3, when
//   home.features.fieldJobs)
// Badges from GET /helpdesk/home (counts); items made offline are sent from here first.
// A 403 means Help Desk is not in the company's package.
// ═══════════════════════════════════════════════════════════════════════════
import '../../ui/nav_guard.dart';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart' show foDay;
import '../SelfService/self_service_ui.dart';
import 'hd_customers_screen.dart';
import 'hd_jobs_screen.dart';
import 'hd_new_ticket_screen.dart';
import 'hd_tickets_screen.dart';

class HdHubScreen extends StatefulWidget {
  const HdHubScreen({super.key});
  @override
  State<HdHubScreen> createState() => _HdHubScreenState();
}

class _HdHubScreenState extends State<HdHubScreen> {
  Map<String, dynamic>? _home;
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
    try {
      final h = await WfHelpDesk.home();
      if (mounted) setState(() { _home = h; _error = null; if (refused.isNotEmpty) _refused = refused; });
    } catch (e) {
      final cached = WfHelpDesk.disabled(e) ? null : await WfHelpDesk.cachedHome();
      if (mounted) {
        setState(() {
          _home = cached == null ? null : {...cached, '_cached': true};
          _error = cached == null ? e : null;
          if (refused.isNotEmpty) _refused = refused;
        });
      }
    }
  }

  Future<void> _open(Widget screen) async {
    final opened = NavGuard.to(() => screen, key: screen.runtimeType.toString());   // a double tap opens it once
    if (opened == null) return;
    await opened;
    _load();
  }

  int _n(String k) => int.tryParse('${(_home?['counts'] as Map?)?[k] ?? 0}') ?? 0;

  @override
  Widget build(BuildContext context) {
    final h = _home;
    final off = WfHelpDesk.disabled(_error ?? '');
    return BannerScaffold(
      banner: AppBanner(eyebrow: 'HELP DESK', title: 'Tickets & customers',
          subtitle: h == null ? null : 'Today · ${foDay(DateTime.tryParse('${h['today']}') ?? DateTime.now())}',
          leading: const BannerBackButton()),
      onRefresh: _load,
      children: [
        if (_error != null)
          AppEmptyState(
            icon: _error is SocketException ? Icons.cloud_off_rounded : Icons.lock_outline_rounded,
            title: off ? 'Not enabled' : 'Could not load',
            message: off ? 'Help Desk is not enabled for your company' : errorText(_error!),
            actionLabel: 'Try again', onAction: _load)
        else if (h == null)
          const AppLoadingList(count: 3)
        else ...[
          StatStrip(items: [
            StatItem('${_n('mine_open')}', 'My open'),
            // v10.10 (run 1, H13): mine_new counts new AND assigned tickets nobody has started yet
            StatItem('${_n('mine_new')}', 'Not started', color: _n('mine_new') > 0 ? AppColors.warning : null),
            StatItem('${_n('queue')}', 'Queue'),
          ]),
          if (h['_cached'] == true)
            const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
                message: 'Saved copy — you are offline. New tickets, customers and messages you save now are sent when you are online.'),
          ValueListenableBuilder<int>(
            valueListenable: WfFieldOps.queued,
            builder: (_, n, __) => n == 0
                ? const SizedBox.shrink()
                : AppInfoBanner(icon: Icons.schedule_send_rounded, tone: InfoTone.info,
                    message: n == 1 ? '1 item is waiting to be sent.' : '$n items are waiting to be sent.', actionLabel: 'Send now', onAction: _load),
          ),
          for (final m in _refused) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: 'Not accepted: $m'),
          GridView.count(
            crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.15,
            children: [
              _HubCard(icon: Icons.support_agent_rounded, title: 'My tickets',
                  caption: '${_n('mine_new')} not started · ${_n('mine_in_progress')} in progress · ${_n('mine_on_hold')} on hold',
                  badge: _n('mine_open'), warn: _n('mine_new') > 0, onTap: () => _open(const HdTicketsScreen())),
              _HubCard(icon: Icons.groups_rounded, title: 'Team queue', caption: 'Not taken yet',
                  badge: _n('queue'), warn: _n('queue') > 0, onTap: () => _open(const HdTicketsScreen(initialTab: 1))),
              _HubCard(icon: Icons.add_comment_rounded, title: 'New ticket', caption: 'Works offline too',
                  onTap: () => _open(const HdNewTicketScreen())),
              _HubCard(icon: Icons.contacts_rounded, title: 'Customers', caption: 'Search, call, add',
                  onTap: () => _open(const HdCustomersScreen())),
              _HubCard(icon: Icons.task_alt_rounded, title: 'Resolved', caption: 'Tickets you solved',
                  badge: _n('mine_resolved'), onTap: () => _open(const HdTicketsScreen(initialTab: 2))),
              if (WfHelpDesk.feature(h, 'fieldJobs'))
                _HubCard(icon: Icons.home_repair_service_rounded, title: 'Field jobs',
                    caption: '${_n('jobs_today')} today · ${_n('jobs_open')} open',
                    badge: _n('jobs_today'), warn: _n('jobs_today') > 0, onTap: () => _open(const HdJobsScreen())),
            ],
          ),
        ],
      ],
    );
  }
}

class _HubCard extends StatelessWidget {
  final IconData icon;
  final String title, caption;
  final int badge;
  final bool warn;
  final VoidCallback onTap;
  const _HubCard({required this.icon, required this.title, required this.caption, required this.onTap, this.badge = 0, this.warn = false});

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
            const Spacer(),
            if (badge > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: warn ? AppColors.warningBg : AppColors.tealSurface, borderRadius: BorderRadius.circular(999)),
                child: Text('$badge', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: warn ? AppColors.warning : AppColors.tealLight)),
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
