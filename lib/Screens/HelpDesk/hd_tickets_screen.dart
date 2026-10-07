// ═══════════════════════════════════════════════════════════════════════════
// hd_tickets_screen.dart — Help Desk tickets (v10.10, D-109, MOBILE_API.md §26)
//   tabs Mine / Team queue / Resolved / All with counts, search, pull-to-refresh; a tile shows the
//   code, subject, status, priority colour, customer, assignee and last activity. Queue tiles have
//   "Take" when the server allows it. Also the small shared pieces of the Help Desk screens.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart' show foWhen;
import '../SelfService/self_service_ui.dart';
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

/// Priority: colour dot + name.
Widget hdPriority(Map t) {
  final name = '${t['priority_name'] ?? t['priority_key'] ?? ''}';
  if (name.isEmpty) return const SizedBox.shrink();
  return Row(mainAxisSize: MainAxisSize.min, children: [
    hdDot(t['priority_color']),
    const SizedBox(width: 5),
    Text(name, style: AppUi.caption.copyWith(fontWeight: FontWeight.w700)),
  ]);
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

class _HdTicketsScreenState extends State<HdTicketsScreen> {
  static const _tabs = ['mine', 'queue', 'resolved', 'all'];
  late int _tab = widget.initialTab.clamp(0, _tabs.length - 1);
  String _q = '';
  Timer? _debounce;
  Map<String, dynamic>? _data;
  Object? _error;
  String? _taking;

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
    await Get.to(() => w, preventDuplicates: false);
    _load();
  }

  Future<void> _take(Map t) async {
    if (_taking != null) return;
    setState(() => _taking = '${t['id']}');
    try {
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
        if (_error != null)
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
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
        Row(children: [
          Text('${t['code'] ?? ''}', style: AppUi.caption.copyWith(fontWeight: FontWeight.w800, color: AppColors.tealLight)),
          const SizedBox(width: 8),
          hdPriority(t),
          const Spacer(),
          hdStatusChip(t),
        ]),
        const SizedBox(height: 4),
        Text('${t['subject'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.title.copyWith(fontSize: 14.5)),
        const SizedBox(height: 2),
        Text(hdJoin([t['contact_name'] ?? t['company_name'], t['contact_phone'], t['category_name']]), style: AppUi.caption),
        const SizedBox(height: 4),
        Row(children: [
          Icon(Icons.person_outline_rounded, size: 14, color: AppColors.textMuted),
          const SizedBox(width: 4),
          Expanded(child: Text(hdJoin([t['assignee_name'] ?? (t['team_name'] != null ? 'Team ${t['team_name']}' : 'Not assigned'),
              foWhen(t['last_message_at'] ?? t['created_at'])]), style: AppUi.caption, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (_tabs[_tab] == 'queue' && canTake)
            SizedBox(width: 96, child: AppButton(label: 'Take', icon: Icons.pan_tool_alt_rounded, height: 36,
                loading: _taking == '${t['id']}', onPressed: _taking != null ? null : () => _take(t))),
        ]),
      ]),
    );
  }
}
