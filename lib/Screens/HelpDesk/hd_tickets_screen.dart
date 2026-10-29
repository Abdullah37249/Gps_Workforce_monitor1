// ═══════════════════════════════════════════════════════════════════════════
// hd_tickets_screen.dart — Help Desk tickets (v10.10, D-109, MOBILE_API.md §26)
//   tabs Mine / Team queue / Resolved / All with counts, search, pull-to-refresh; a tile shows the
//   code, subject, status, priority colour, customer, assignee and last activity. Queue tiles have
//   "Take" when the server allows it. Also the small shared pieces of the Help Desk screens.
//   v10.10 (HD 2, §26.6): ADVANCED companies (home.features.sla) — compact SLA pill and a red
//   "Late" flag (is_late) on each tile; the countdown text refreshes once a minute.
// ═══════════════════════════════════════════════════════════════════════════
import '../../Services/wf_refresh.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData, FoQueuedCards, foWhen;
import '../SelfService/self_service_ui.dart';
import 'hd_fields.dart';
import 'hd_new_ticket_screen.dart';
import 'hd_ticket_screen.dart';

// ── shared pieces ───────────────────────────────────────────────────────────

/// "#E11D48" / "E11D48" → Color (null when not a colour).
Color? hdColor(dynamic hex) {
  var s = '${hex ?? ''}'.trim().replaceFirst('#', '');
  if (s.length == 3) s = s.split('').map((c) => '$c$c').join();
  if (s.length == 6) s = 'FF$s';
  final v = s.length == 8 ? int.tryParse(s, radix: 16) : null;
  return v == null ? null : Color(v);
}

Widget hdDot(dynamic hex, {double size = 10}) => Container(
      width: size, height: size,
      decoration: BoxDecoration(color: hdColor(hex) ?? AppColors.textMuted, shape: BoxShape.circle),
    );

Widget hdStatusChip(Map t) {
  final s = '${t['status'] ?? ''}';
  return StatusChip(
    label: WfHelpDesk.statusLabel(t),
    // new · assigned · in_progress · on_hold · resolved · closed · cancelled
    tone: switch (s) {
      'new' => ChipTone.warning,
      'assigned' || 'in_progress' => ChipTone.info,
      'on_hold' => ChipTone.danger,
      'resolved' || 'closed' => ChipTone.success,
      _ => ChipTone.neutral,   // cancelled
    },
  );
}

/// Priority: colour dot + name. v10.10 (run 1, H16): a pill on the card colour with the main text
/// colour — readable whatever colour the company gave the priority, in light and dark.
Widget hdPriority(Map t) {
  final name = '${t['priority_name'] ?? WfHelpDesk.words(t['priority_key'])}';
  if (name.trim().isEmpty) return const SizedBox.shrink();
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(999), border: Border.all(color: AppColors.border)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      hdDot(t['priority_color']),
      const SizedBox(width: 5),
      Text(name, style: AppUi.caption.copyWith(fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
    ]),
  );
}

/// Pure (v10.10 run 1, H13): the date on a ticket card, saying which date it is.
String hdCardWhen(Map t) {
  final last = t['last_message_at'] ?? t['updated_at'];
  if (last != null && '$last' != '${t['created_at']}') {
    final w = foWhen(last);
    if (w.isNotEmpty) return 'Updated $w';
  }
  final o = foWhen(t['created_at']);
  return o.isEmpty ? '' : 'Opened $o';
}

String hdJoin(List<dynamic> parts, [String sep = ' · ']) =>
    parts.where((x) => x != null && '$x'.trim().isNotEmpty).map((x) => '$x').join(sep);

/// The customer's name in any of the shapes the server sends.
String hdCustomerName(Map c) => '${c['fullName'] ?? c['full_name'] ?? c['name'] ?? c['contact_name'] ?? ''}';

// ── screen ──────────────────────────────────────────────────────────────────

class HdTicketsScreen extends StatefulWidget {
  /// 0 mine · 1 queue · 2 resolved · 3 all
  final int initialTab;
  const HdTicketsScreen({super.key, this.initialTab = 0});
  @override
  State<HdTicketsScreen> createState() => _HdTicketsScreenState();
}

class _HdTicketsScreenState extends State<HdTicketsScreen> with WfRefreshOnChange<HdTicketsScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'helpdesk'};
  @override
  void onServerChange() => _load();

  static const _tabs = ['mine', 'queue', 'resolved', 'all'];
  late int _tab = widget.initialTab.clamp(0, _tabs.length - 1);
  String _q = '';
  Timer? _debounce;
  Map<String, dynamic>? _data;
  Object? _error;
  String? _taking;
  bool _sla = false;   // v10.10 (HD 2, §26.6): home.features.sla
  Timer? _tick;        // one per screen: the SLA countdown text, once a minute

  @override
  void initState() {
    super.initState();
    // 26 Oct (stale-data audit): the kept copy never overwrites a fresh one that came back first
    WfHelpDesk.cachedHome().then((h) { if (mounted && !_homeFresh) _setSla(h); });
    WfHelpDesk.home().then((h) { _homeFresh = true; if (mounted) _setSla(h); }).catchError((_) {});
    _load();
  }

  bool _homeFresh = false;

  void _setSla(Map? home) {
    final on = WfHelpDesk.feature(home, 'sla');
    if (on == _sla) return;
    setState(() => _sla = on);
    _tick?.cancel();
    _tick = on ? Timer.periodic(const Duration(minutes: 1), (_) { if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) setState(() {}); }) : null;
  }

  @override
  void dispose() {
    _tick?.cancel();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final tab = _tabs[_tab];
    try {
      final d = await WfHelpDesk.tickets(tab: tab, q: _q);
      if (mounted && _tabs[_tab] == tab) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted && _tabs[_tab] == tab) setState(() => _error = e);
    }
  }

  String _count(String k) {
    final c = (_data?['counts'] as Map?)?[k];
    return c == null ? '' : ' ($c)';
  }

  Future<void> _open(Widget w) async {
    FocusScope.of(context).unfocus();   // v10.10 (run 1, H14): the search does not pop the keyboard on return
    await Get.to(() => w, preventDuplicates: false);
    if (mounted) FocusScope.of(context).unfocus();
    _load();
  }

  Future<void> _take(Map t) async {
    if (_taking != null) return;
    setState(() => _taking = '${t['id']}');
    try {
      if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): taking is online-only
      await WfHelpDesk.take('${t['id']}');
      if (!mounted) return;
      showDone(context, 'Ticket ${t['code'] ?? ''} is now yours');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
      await _load();
    } finally {
      if (mounted) setState(() => _taking = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _data == null ? const <Map<String, dynamic>>[] : WfHelpDesk.items(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'HELP DESK', title: 'Tickets', subtitle: 'Customer complaints and requests'),
      onRefresh: _load,
      bottomBar: AppBottomBar(child: AppButton(label: 'New ticket', icon: Icons.add_comment_rounded, onPressed: () => _open(const HdNewTicketScreen()))),
      children: [
        AppTabs(
          labels: ['Mine${_count('mine')}', 'Queue${_count('queue')}', 'Resolved${_count('resolved')}', 'All'],
          index: _tab,
          onChanged: (i) { setState(() { _tab = i; _data = null; _error = null; }); _load(); },
        ),
        const SizedBox(height: 10),
        TextField(
          decoration: fieldDecoration('Search code, subject, customer, phone…', suffix: const Icon(Icons.search_rounded)),
          onChanged: (v) { _q = v.trim(); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 400), _load); },
        ),
        const SizedBox(height: 10),
        if (_tabs[_tab] == 'mine') const FoQueuedCards(kind: 'hd_ticket', nameKey: 'subject', fallback: 'Ticket'),
        // Owner (17 Oct): never an error — tickets on screen stay; saved copy or AppNoDataYet
        if (_error != null && _data == null)
          FoNoData(error: _error, what: 'your tickets', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          AppEmptyState(icon: Icons.support_agent_rounded, title: 'No tickets here',
              message: _tab == 1 ? 'Nothing is waiting in your team’s queue.' : 'Tickets given to you show here.')
        else
          for (final t in rows)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: _tile(t)),
        if (rows.isNotEmpty) Text('${rows.length} shown', style: AppUi.caption.copyWith(color: AppColors.textMuted), textAlign: TextAlign.center),
      ],
    );
  }

  Widget _tile(Map<String, dynamic> t) {
    final canTake = WfHelpDesk.can(t, 'take') || (_tabs[_tab] == 'queue' && t['can'] == null && t['assignee_name'] == null);   // list rows may come without `can`
    return AppCard(
      onTap: () => _open(HdTicketScreen(id: '${t['id']}')),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // owner (17 Oct): code + priority wrap and the status chip shrinks — never clipped
        Row(children: [
          Expanded(
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${t['code'] ?? ''}', style: AppUi.caption.copyWith(fontWeight: FontWeight.w800, color: AppColors.tealLight)),
              hdPriority(t),
            ]),
          ),
          const SizedBox(width: 6),
          Flexible(child: Align(alignment: Alignment.centerRight, child: FittedBox(fit: BoxFit.scaleDown, child: hdStatusChip(t)))),
        ]),
        if (_sla) ...[
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 4, children: [
            if (t['is_late'] == true) const StatusChip(label: 'Late', tone: ChipTone.danger, icon: Icons.alarm_rounded),
            hdSlaChip(t, DateTime.now(), compact: true),
          ]),
        ],
        const SizedBox(height: 4),
        Text('${t['subject'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.title.copyWith(fontSize: 14.5)),
        const SizedBox(height: 2),
        Text(hdJoin([t['contact_name'] ?? t['company_name'], t['contact_phone'], t['category_name']]), style: AppUi.caption),
        const SizedBox(height: 4),
        Row(children: [
          Icon(Icons.person_outline_rounded, size: 14, color: AppColors.textMuted),
          const SizedBox(width: 4),
          Expanded(child: Text(hdJoin([t['assignee_name'] ?? (t['team_name'] != null ? 'Team ${t['team_name']}' : 'Not assigned'),
              hdCardWhen(t)]), style: AppUi.caption, maxLines: 2, overflow: TextOverflow.ellipsis)),   // owner (17 Oct): not "Updated 16 O…"
          if (_tabs[_tab] == 'queue' && canTake)
            SizedBox(width: 96, child: AppButton(label: 'Take', icon: Icons.pan_tool_alt_rounded, height: 36,
                loading: _taking == '${t['id']}', onPressed: _taking != null ? null : () => _take(t))),
        ]),
      ]),
    );
  }
}
