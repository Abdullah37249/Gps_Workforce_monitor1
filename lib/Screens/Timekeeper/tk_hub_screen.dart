// ═══════════════════════════════════════════════════════════════════════════
// tk_hub_screen.dart — Timekeeper home (v10.10, D-117, MOBILE_API §27.1)
//   Today's counts for my crew, my sites, the rules in force, and the way into My crew,
//   Attendance, Attendance report, Wager pay, Terminate, Add wager and My requests. Round 3:
//   quick actions in a grid, reports one per row, Wager leave via a person picker. Offline: the saved copy with a banner.
// ═══════════════════════════════════════════════════════════════════════════
import '../../Services/wf_refresh.dart';
import '../../ui/nav_guard.dart';
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_ui.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_attendance_screen.dart';
import 'tk_crew_screen.dart';
import 'tk_pay_screen.dart';
import 'tk_leave_report_screen.dart';
import 'tk_person_screen.dart' show TkLeaveScreen, TkTerminateScreen;
import 'tk_report_screen.dart';
import 'tk_wager_screen.dart';

class TkHubScreen extends StatefulWidget {
  const TkHubScreen({super.key});
  @override
  State<TkHubScreen> createState() => _TkHubScreenState();
}

class _TkHubScreenState extends State<TkHubScreen> with WfRefreshOnChange<TkHubScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'timekeeper'};
  @override
  void onServerChange() => _load();

  Map<String, dynamic>? _home;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await WfFieldOps.syncQueue();
    try {
      final h = await WfTimekeeper.home();
      if (mounted) setState(() { _home = h; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _open(Widget screen) async {
    final opened = NavGuard.to(() => screen, key: screen.runtimeType.toString());   // a double tap opens it once
    if (opened == null) return;
    await opened;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final h = _home;
    final c = h?['counts'] is Map ? h!['counts'] as Map : const {};
    final rules = WfTimekeeper.rulesOf(h);
    final sites = h?['timekeeper'] is Map ? (h!['timekeeper'] as Map)['sites'] as List? ?? const [] : const [];
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TimeKeeper', title: 'TimeKeeper', subtitle: 'Manage daily-wage workers'),
      onRefresh: _load,
      children: [
        if (h == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        if (h == null && _error != null && WfTimekeeper.isRoleEnded(_error!))
          AppEmptyState(icon: Icons.group_off_rounded, title: 'No longer a timekeeper', message: 'Your company ended your timekeeper role. Marks already on this phone are still sent.'),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (h == null && _error != null && !WfTimekeeper.isRoleEnded(_error!))
          AppNoDataYet(what: 'your crew summary', onRefresh: _load),
        if (h != null) ...[
          if (h['_cached'] == true)
            const AppInfoBanner(icon: Icons.cloud_off_rounded, message: 'Saved copy — you are offline. Marks you make are kept on this phone and sent when you are online.', tone: InfoTone.warning),
          ValueListenableBuilder<int>(
            valueListenable: WfFieldOps.queued,
            builder: (_, n, __) => n == 0 ? const SizedBox.shrink()
                : AppInfoBanner(icon: Icons.schedule_send_rounded, message: '$n item${n == 1 ? '' : 's'} waiting on this phone — sent when you are online.'),
          ),
          AppCard(child: Wrap(spacing: 10, runSpacing: 10, children: [
            _count('Crew', c['crew'], AppColors.tealLight),
            _count('Not marked', c['notMarked'], AppColors.warning),
            _count('In', c['in'], AppColors.success),
            _count('Out', c['out'], AppColors.textSecondary),
            _count('On leave', c['onLeave'], AppColors.info),
            _count('Wager requests', c['pendingRequests'], AppColors.textSecondary),   // run 1 T5: only wager requests
          ])),
          // Timekeeper UI round 3 (16 Oct): quick actions in a 2-column grid, reports one per row.
          // No "Register employee": HR creates employees (owner ruling).
          _heading('QUICK ACTIONS'),
          // round 5: one Attendance tile (Employees first), 2 × 2; padding zero — a GridView in a
          // list otherwise adds the status-bar inset on top (the ~70 px gap seen on the Pixel)
          // owner (17 Oct): rows as tall as their content — never a fixed 92 px cell (1 px bottom overflow at larger text)
          AppGrid(
            columns: 2,
            spacing: 12,
            children: [
              for (final a in kTkQuickActions)
                _action(a.$1, a.$2, switch (a.$2) {
                  'Register wager' => () => _open(const TkWagerFormScreen()),
                  'Attendance' => () => _open(const TkAttendanceScreen()),
                  'Wager leave' => _wagerLeave,
                  _ => () => _open(const TkTerminateScreen()),
                }),
            ],
          ),
          _heading('REPORTS'),
          _tile(Icons.groups_rounded, 'Crew', 'Employees and wagers', () => _open(const TkCrewScreen())),
          _tile(Icons.event_note_rounded, 'Attendance report', 'Every in and out, up to 62 days', () => _open(const TkReportScreen())),
          _tile(Icons.beach_access_rounded, 'Leave report', 'Leave you asked for your crew', () => _open(const TkLeaveReportScreen())),
          _tile(Icons.payments_outlined, 'Wager pay', 'Mark cash handed over', () => _open(const TkPayScreen())),
          _tile(Icons.assignment_rounded, 'My requests', 'New wagers, leave and termination you asked for', () => _open(const TkRequestsScreen())),
          if (sites.isNotEmpty)
            SectionCard(title: 'My sites', children: [
              for (final s in sites) if (s is Map)
                Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Row(children: [
                  Icon(Icons.location_on_rounded, size: 18, color: AppColors.tealLight),
                  const SizedBox(width: 8),
                  Expanded(child: Text('${s['name'] ?? ''}', style: AppUi.body)),
                  if ((s['type'] ?? '').toString().isNotEmpty) StatusChip(label: '${s['type']}'),
                ])),
            ]),
          SectionCard(title: 'Rules', children: [
            _rule(rules.photoExempt ? 'Photos are optional for your marks (photo exception)'
                : rules.photoAtIn ? 'A photo of the person is required when marking in' : 'No photo needed when marking in'),
            if (!rules.photoExempt) _rule(rules.photoAtOut ? 'A photo is required when marking out' : 'No photo needed when marking out'),
            if (rules.groupPhoto) _rule('One group photo is allowed for "Mark all present"'),
            if (rules.requireOwnClockIn) _rule('You must be clocked in to mark'),   // round 7
            _rule(switch (rules.siteCheck) {
              'off' => 'Your position is not checked against the site',
              'refuse' => 'Marks away from the site are refused',   // Work-Force (28 Oct, §27)
              _ => 'Marks away from the site are flagged',
            }),
          ]),
        ],
        const SizedBox(height: 48),
      ],
    );
  }

  /// Round 3: Wager leave — pick an approved wager (not being terminated), then the leave form.
  Future<void> _wagerLeave() async {
    try {
      final (_, hidden) = await WfTimekeeper.terminations();
      final c = await WfTimekeeper.crew();
      final rows = WfTimekeeper.byTab([for (final r in WfTimekeeper.approved(WfTimekeeper.items(c))) if (!hidden(r)) r], 'wager');
      if (!mounted) return;
      final r = await tkPickPerson(context, rows, title: 'Leave for which wager?');
      if (r != null && mounted) await _open(TkLeaveScreen(person: TkPerson.of(r)));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Widget _heading(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
        child: Text(t, style: AppUi.caption.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.2)),
      );

  // round 5: compact — icon over a one-line label (the row grows with the text size)
  Widget _action(IconData icon, String label, VoidCallback onTap) => AppCard(
        onTap: onTap,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          IconTile(icon: icon, size: 32),
          const SizedBox(height: 6),
          Text(label, style: AppUi.title.copyWith(fontSize: 14), maxLines: 2, overflow: TextOverflow.ellipsis),
        ]),
      );

  Widget _count(String label, dynamic v, Color color) => SizedBox(
        width: 92,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${v ?? 0}', style: AppUi.title.copyWith(fontSize: 22, color: color, fontFeatures: const [FontFeature.tabularFigures()])),
          Text(label, style: AppUi.caption),
        ]),
      );

  Widget _tile(IconData icon, String title, String sub, VoidCallback onTap) => AppCard(
        onTap: onTap,
        child: Row(children: [
          Icon(icon, color: AppColors.tealLight, size: 28),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: AppUi.title),
            Text(sub, style: AppUi.caption),
          ])),
          Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
        ]),
      );

  Widget _rule(String t) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.check_circle_outline_rounded, size: 16, color: AppColors.tealLight),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: AppUi.caption)),
        ]),
      );
}

/// Round 5: the hub's quick actions, 2 × 2 (no "Register employee": HR creates employees).
const List<(IconData, String)> kTkQuickActions = [
  (Icons.person_add_alt_1_rounded, 'Register wager'),
  (Icons.how_to_reg_rounded, 'Attendance'),
  (Icons.beach_access_rounded, 'Wager leave'),
  (Icons.person_off_rounded, 'Terminate'),
];
