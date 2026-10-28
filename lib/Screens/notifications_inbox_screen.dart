import 'dart:async';
import '../Services/wf_usage.dart';
// ═══════════════════════════════════════════════════════════════════════════
// notifications_inbox_screen.dart — the employee's inbox (D-87)
//
//   GET /notifications (newest first, "Load more" with before=),
//   POST /notifications/read and /read-all (read state is kept on the server,
//   so it is the same on every phone and in the badge from /heartbeat).
//   Tapping a notice marks it read and opens its leave / loan / expense.
//   Also: NotificationBell — the bell with the unread badge for banners.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import 'Timekeeper/tk_hub_screen.dart';
import '../Services/wf_refresh.dart';
import '../Services/wf_timekeeper.dart';
import 'Timekeeper/tk_crew_screen.dart';
import 'Timekeeper/tk_attendance_screen.dart';
import 'Timekeeper/tk_wager_screen.dart';
import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import '../ui/display_text.dart';
import 'SelfService/self_service_ui.dart';
import 'expense_history_screen.dart';
import 'leave_report_get_screen.dart';
import 'my_month_screen.dart';
import 'loan_history_screen.dart';
import 'complaint_screen.dart';
import 'SelfService/announcement_screen.dart';
import 'Tasks/task_detail_screen.dart';
import 'Tasks/chat_thread_screen.dart';
import 'Tasks/timesheet_screen.dart';
import 'FieldOps/fo_shop_detail_screen.dart';
import 'HelpDesk/hd_job_screen.dart';
import 'FieldOps/fo_orders_screen.dart';
import 'FieldOps/fo_stock_screen.dart';
import 'HelpDesk/hd_ticket_screen.dart';
import '../ui/notification_tap.dart';
import '../Services/wf_today.dart';
import 'SalarySlipScreen.dart';
import 'side_drawer_screens/attendance_report.dart';
import 'schedule_hub_screen.dart';
import 'Fleet/fleet_hub_screen.dart';
import 'FieldOps/fo_my_visits_screen.dart';
import 'FieldOps/fo_plan_screen.dart';
import 'Crm/crm_deal_screen.dart';
import 'Crm/crm_quotation_screen.dart';
import 'Crm/crm_target_screen.dart';
import 'SelfService/surveys_screen.dart';
import 'Crm/crm_activities_screen.dart';
import 'Performance/my_reviews_screen.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

class NotificationsInboxScreen extends StatefulWidget {
  const NotificationsInboxScreen({super.key});

  @override
  State<NotificationsInboxScreen> createState() => _NotificationsInboxScreenState();
}

class _NotificationsInboxScreenState extends State<NotificationsInboxScreen> with WidgetsBindingObserver {
  final List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  bool _more = false;
  bool _unreadOnly = false;
  Object? _error;

  static const _page = 50;

  @override
  void initState() {
    super.initState();
    WfUsage.note('notifications_open');   // Phase D (28 Oct)
    _load();
    // 22 Oct (iPhone): new items show without a pull — back in the app, or a push raised the count
    WidgetsBinding.instance.addObserver(this);
    _seenUnread = WfInbox.unread.value;
    WfInbox.unread.addListener(_onUnread);
  }

  int _seenUnread = 0;
  void _onUnread() {
    final n = WfInbox.unread.value;
    if (n > _seenUnread && !_loading) _load();
    _seenUnread = n;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_loading) _load();
  }

  @override
  void dispose() {
    WfInbox.unread.removeListener(_onUnread);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Audit (15 Oct): a newer load (All ↔ Unread switch) wins; older replies are dropped.
  int _req = 0;

  Future<void> _load({bool next = false}) async {
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final before = next && _items.isNotEmpty ? '${_items.last['at']}' : null;
      final beforeId = next && _items.isNotEmpty ? '${_items.last['id']}' : null;
      final j = await WfSelf.notifications(unreadOnly: _unreadOnly, before: before, beforeId: beforeId, limit: _page);
      final got = (j['items'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (!mounted || req != _req) return;
      if (!next) unawaited(WfTimekeeper.applyRoleEvents([for (final n in got) '${n['event']}']));   // §27.6
      setState(() {
        if (!next) _items.clear();
        _items.addAll(got);
        _more = got.length == _page;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || req != _req) return;
      setState(() {
        _error = e;
        _loading = false;
      });
      // Owner (17 Oct): with items on screen a failed load keeps them, silently (no error toast)
    }
  }

  // v10.12 (P1 feedback): duplicate-tap guard + online-only gate (quick action: no popup).
  bool _readingAll = false;
  Future<void> _readAll() async {
    if (!await OnlineGate.begin(context, _readingAll, (v) => _readingAll = v)) return;
    try {
      await WfSelf.markAllRead();
      WfInbox.setUnread(0);
      if (!mounted) return;
      setState(() {
        for (final n in _items) {
          n['readAt'] ??= DateTime.now().toUtc().toIso8601String();
        }
        // v10.10 (run 1, N4): the Unread list empties at once (it kept showing the read items)
        if (_unreadOnly) {
          _items.clear();
          _more = false;
        }
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      _readingAll = false;
    }
  }

  Future<void> _tap(Map<String, dynamic> n) async {
    if (n['readAt'] == null) {
      // v10.5 (audit MEDIUM): read only once the server confirmed it (offline it stays unread)
      WfSelf.markRead(['${n['id']}']).then((_) {
        if (mounted) {
          // Audit (15 Oct): markRead already set the badge from the server's count — no extra -1.
          setState(() => n['readAt'] = DateTime.now().toUtc().toIso8601String());
        }
      }).catchError((_) {});
    }
    // v10.10 (D-117, §27.6): Timekeeper notices go by event (refType employee / leave_request
    // here means a person in MY crew, not my own record)
    final ev = '${n['event']}';
    if (ev == 'tk_role' || ev == 'tk_role_ended') {
      await WfTimekeeper.applyRoleEvents([ev]);
      if (ev == 'tk_role' && mounted) await Navigator.push(context, MaterialPageRoute(builder: (_) => const TkHubScreen()));
      return;
    }
    if (ev.startsWith('tk_')) {
      final Widget tk = ev.startsWith('tk_wager') ? const TkRequestsScreen() : const TkCrewScreen();
      if (mounted) await Navigator.push(context, MaterialPageRoute(builder: (_) => tk));
      return;
    }
    // §26.6: SLA warning / breach — Help Desk lists follow, and the ticket (refId) opens
    if (ev == 'hd_sla_warning' || ev == 'hd_sla_breached') {
      unawaited(WfRefresh.apply(const {'helpdesk'}, source: ev));
      final tid = n['refId']?.toString();
      if (tid == null || tid.isEmpty || tid == 'null') return _showText(n);
      if (mounted) await Navigator.push(context, MaterialPageRoute(builder: (_) => HdTicketScreen(id: tid)));
      return;
    }
    // Contract (15 Oct): payslip / attendance / shift / fleet / CRM … notices (inboxRoute, tested)
    final route = inboxRoute(ev, n['refType']?.toString());
    if (route != null) return _openRoute(route, n);
    final id = n['refId']?.toString();
    if (id == null) return _showText(n);
    final Widget? screen = switch ('${n['refType']}') {
      'leave_request' => LeaveHistoryScreen(openId: id),
      'loan' => LoanHistoryScreen(openId: id),
      'expense_claim' => ExpenseHistoryScreen(openId: id),
      'case' => ComplaintDetailScreen(id: id),            // v7
      'announcement' => AnnouncementScreen(id: id),       // v7
      // v9 (D-91): comment / mention notices open the Comments tab
      // v9.2: a notice about my part of a group task opens the group (openGroup)
      'task' => TaskDetailScreen(id: id, initialTab: const {'task_comment', 'task_mention'}.contains('${n['event']}') ? 1 : 0, openGroup: true),
      'task_timesheet' => const TimesheetScreen(),        // v8
      'task_chat' => ChatThreadScreen(chatId: id, title: '${n['title'] ?? 'Chat'}'),   // v8
      'fo_shop' => FoShopDetailScreen(shopId: id),         // v10.5: shop approved / rejected / merged
      'hd_ticket' => HdTicketScreen(id: id),               // v10.10 (D-109): Help Desk ticket
      'hd_job' => HdJobScreen(id: id),                     // v10.10 (HD 3): field job planned / late / done
      // v10.10 (§20.6–20.8): stock on its way / return confirmed or rejected; order notices
      'fo_stock_doc' => FoStockDocScreen(id: id),   // issue / transfer / return confirmed or rejected
      'fo_order' => FoOrderScreen(id: id),
      _ => null,
    };
    if (screen == null) return _showText(n);
    if (mounted) await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  // Contract (15 Oct): opens the screen of an inboxRoute() key; anything it cannot open → the text.
  Future<void> _openRoute(String route, Map<String, dynamic> n) async {
    final rid = n['refId']?.toString();
    final id = (rid == null || rid.isEmpty || rid == 'null') ? null : rid;
    if (kInboxRoutesReloadConfig.contains(route)) {
      try { await WfConfig.load(force: true); } catch (_) {}   // features.fleet / allocations may change
    }
    if (route == 'shift') unawaited(WfToday.shift(refresh: true).then((_) {}, onError: (_) {}));
    if (!mounted) return;
    void home() => Navigator.of(context).popUntil((r) => r.isFirst);
    final Widget? screen = switch (route) {
      'payslip' when id != null => SalarySlipDetailScreen(runId: id, month: '${n['month'] ?? ''}'),
      'payslip' => const SalarySlipScreen(),
      // no day-level entry point on the report: it opens on the list (the day is in the notice text)
      // §7 (D-107 C): an early leave approved / rejected → My month (the day shows its status)
      'attendance' when '${n['event']}'.startsWith('early_exit_') => const MyMonthScreen(),
      'attendance' => const AttendanceReportScreen(),
      'schedule' => ScheduleHubScreen(onNavTap: (_) => Navigator.of(context).maybePop()),
      'fleet' => const FleetHubScreen(),
      'fo_visits' => const FoMyVisitsScreen(),
      'fo_plan' => const FoPlanScreen(),
      'crm_deal' when id != null => CrmDealScreen(id: id),
      'crm_quotation' when id != null => CrmQuotationScreen(id: id),
      'crm_target' => const CrmTargetScreen(),
      'crm_activity' => const CrmActivitiesScreen(),   // no single-activity screen: My activities
      // a published review may be missing from the list: the detail loads by id, the notice
      // text shows if it cannot
      'review' when id != null => ReviewDetailScreen(id: id, notice: {'title': n['title'], 'body': n['body']}),
      'survey' => SurveysScreen(openId: id),   // Surveys (16 Oct)
      'tk_attendance' => const TkAttendanceScreen(),   // Contract (16 Oct): tk_open_after_shift
      _ => null,
    };
    if (route == 'shift' || route == 'home') return home();
    if (screen == null) return _showText(n);
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  // Audit (15 Oct): a notice with no screen of its own shows its text instead of doing nothing.
  Future<void> _showText(Map<String, dynamic> n) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(InboxText.tidy('${n['title'] ?? ''}')),
        content: SingleChildScrollView(child: Text(InboxText.tidy('${n['body'] ?? ''}'))),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  IconData _icon(Map<String, dynamic> n) => switch ('${n['kind']}') {
        // v10.10 (HD 2, §26.6): Help Desk SLA warning / breach
        _ when '${n['event']}' == 'hd_sla_breached' => Icons.error_rounded,
        _ when '${n['event']}' == 'hd_sla_warning' => Icons.warning_amber_rounded,
        _ when '${n['event']}' == 'hd_job_late' => Icons.alarm_rounded,
        _ when '${n['event']}'.startsWith('fo_stock') => Icons.inventory_2_rounded,
        _ when '${n['event']}'.startsWith('fo_order') => Icons.receipt_long_rounded,
        _ when '${n['event']}'.startsWith('tk_wager') => Icons.person_add_alt_1_rounded,   // §27.6
        _ when '${n['event']}'.startsWith('tk_') => Icons.groups_rounded,
        'leave' => Icons.beach_access_rounded,
        'loan' => Icons.account_balance_rounded,
        'expense' => Icons.receipt_long_rounded,
        'attendance' => Icons.fingerprint_rounded,
        _ => switch ('${n['refType']}') {
            'case' => Icons.support_agent_rounded,
            'announcement' => Icons.campaign_rounded,
            // v10.5: the other notices the server sends
            'fo_shop' => Icons.storefront_rounded,
            'hd_ticket' => Icons.support_agent_rounded,
            'hd_job' => Icons.home_repair_service_rounded,
            'geofence_live' || 'geofence_trip' => Icons.wrong_location_rounded,
            'task' || 'task_digest' || 'task_timesheet' => Icons.task_alt_rounded,
            'task_chat' => Icons.chat_rounded,
            _ => Icons.notifications_rounded,
          },
      };

  Color _color(Map<String, dynamic> n) => switch ('${n['event']}') {
        'approved' || 'paid' || 'closed' || 'deducted' => AppColors.success,
        'rejected' => AppColors.error,
        'cancelled' => AppColors.warning,
        'hd_sla_breached' => AppColors.error,     // v10.10 (HD 2, §26.6)
        'hd_sla_warning' => AppColors.warning,
        'hd_job_late' => AppColors.warning,       // v10.10 (HD 3, §26.8)
        'hd_job_done' => AppColors.success,
        'fo_stock_return_confirmed' || 'fo_order_confirmed' || 'fo_order_delivered' => AppColors.success,   // §20.6–20.8
        'fo_stock_return_rejected' || 'fo_order_rejected' => AppColors.error,
        'fo_order_cancelled' || 'fo_order_changed' => AppColors.warning,
        'tk_wager_approved' => AppColors.success,   // §27.6
        'tk_wager_rejected' || 'tk_terminated' || 'tk_removed' => AppColors.error,
        'tk_crew_not_marked' => AppColors.warning,
        _ => AppColors.tealLight,
      };

  @override
  Widget build(BuildContext context) {
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Inbox',
        title: 'Notifications',
        subtitle: 'Requests, tasks, tickets and news',   // v10.10 (run 1, N3): not only leave / loan / expense
        leading: const BannerBackButton(),
        action: ValueListenableBuilder<int>(
          valueListenable: WfInbox.unread,
          builder: (_, n, __) => n == 0
              ? const SizedBox.shrink()
              : BannerPill(label: 'Mark all read', icon: Icons.done_all_rounded, onTap: _readAll),
        ),
      ),
      onRefresh: _load,
      children: [
        AppFilterChips(
          labels: const ['All', 'Unread'],
          index: _unreadOnly ? 1 : 0,
          onChanged: (i) {
            setState(() => _unreadOnly = i == 1);
            _load();
          },
        ),
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null && _items.isEmpty)
          _loadProblem(_error!, 'your notifications', _load)
        else if (_loading && _items.isEmpty)
          const AppLoadingList()
        else if (_items.isEmpty)
          AppCard(
            child: AppEmptyState(
              icon: Icons.notifications_none_rounded,
              title: _unreadOnly ? 'Nothing unread' : 'No notifications yet',
              message: _unreadOnly
                  ? 'You have read everything.'
                  : 'Decisions on your requests, task and ticket updates, and company news show here.',
            ),
          )
        else ...[
          for (final n in _items) _tile(n),
          if (_more)
            TextButton(onPressed: _loading ? null : () => _load(next: true), child: Text(_loading ? 'Loading…' : 'Load more')),
        ],
      ],
    );
  }

  Widget _tile(Map<String, dynamic> n) {
    final unread = n['readAt'] == null;
    final c = _color(n);
    return AppCard(
      onTap: () => _tap(n),
      color: unread ? AppColors.tealDarkLt.withOpacity(0.55) : null,
      borderColor: unread ? AppColors.tealLight.withValues(alpha: 0.25) : null,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            // Brand gradient for general items; semantic tint for decisions.
            gradient: c == AppColors.tealLight ? AppColors.primaryButtonGradient : null,
            color: c == AppColors.tealLight ? null : c.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(_icon(n), color: c == AppColors.tealLight ? Colors.white : c, size: 21),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(InboxText.tidy('${n['title'] ?? ''}'), style: AppUi.title.copyWith(fontSize: 14, fontWeight: unread ? FontWeight.w800 : FontWeight.w600))),
              if (unread) Container(width: 8, height: 8, decoration: BoxDecoration(color: AppColors.tealLight, shape: BoxShape.circle)),
            ]),
            const SizedBox(height: 3),
            // v10.10 (run 1, N2): dates and times in the app's format ("26 Oct 2026", "4:21 PM")
            Text(InboxText.tidy('${n['body'] ?? ''}'), style: AppUi.body.copyWith(fontSize: 13)),
            const SizedBox(height: 4),
            Text(niceDate(n['at'], withTime: true), style: AppUi.caption),
          ]),
        ),
      ]),
    );
  }
}

/// Bell with the unread count; opens the inbox. Hidden when the company
/// switched notifications off (/config features.notifications = false).
class NotificationBell extends StatefulWidget {
  const NotificationBell({super.key});
  @override
  State<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<NotificationBell> {
  bool _on = false;

  @override
  void initState() {
    super.initState();
    WfFeatures.on('notifications').then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_on) return const SizedBox.shrink();
    return ValueListenableBuilder<int>(
      valueListenable: WfInbox.unread,
      builder: (_, n, __) => Stack(clipBehavior: Clip.none, children: [
        BannerIconButton(
          icon: n > 0 ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
          tooltip: 'Notifications',
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const NotificationsInboxScreen())),
        ),
        if (n > 0)
          PositionedDirectional(
            top: -4,
            end: -4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              constraints: const BoxConstraints(minWidth: 18),
              decoration: BoxDecoration(color: AppColors.error, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.cardBg, width: 1.5)),
              child: Text(n > 99 ? '99+' : '$n', textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800)),
            ),
          ),
      ]),
    );
  }
}
