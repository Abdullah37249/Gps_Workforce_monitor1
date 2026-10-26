// ═══════════════════════════════════════════════════════════════════════════
// tk_leave_report_screen.dart — Leave report (Timekeeper UI round 3, 16 Oct)
//   The leave I asked for my crew (GET /timekeeper/requests?kind=leave, every status), filtered on
//   the phone by a date range (the leave overlaps it) and tabs All / Wagers / Employees. Each item:
//   person, type, dates, part of day, status, reason and the HR note (the shared request card).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../Services/wf_timekeeper.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'tk_wager_screen.dart' show tkRequestCard;

class TkLeaveReportScreen extends StatefulWidget {
  const TkLeaveReportScreen({super.key});
  @override
  State<TkLeaveReportScreen> createState() => _TkLeaveReportScreenState();
}

class _TkLeaveReportScreenState extends State<TkLeaveReportScreen> {
  late DateTime _from, _to;
  List<Map<String, dynamic>>? _items;
  Set<String> _wagerIds = const {};   // the crew's wagers, for items without a type
  Object? _error;
  int _tab = 0;                       // 0 All · 1 Wagers · 2 Employees

  @override
  void initState() {
    super.initState();
    final r = WfTimekeeper.reportDefaultRange(DateTime.now());
    _from = r.$1;
    _to = r.$2;
    _load();
  }

  // 26 Oct (stale-data audit): the default range (this month to today) moves on with the day
  DateTime _setOn = DateTime.now();
  bool _picked = false;

  void _rollRange() {
    final now = DateTime.now();
    final r = WfTimekeeper.reportRangeRoll(_setOn, now, picked: _picked);
    _setOn = now;
    if (r != null) { _from = r.$1; _to = r.$2; }
  }

  Future<void> _load() async {
    _rollRange();
    WfTimekeeper.crew().then((c) {
      if (mounted) setState(() => _wagerIds = {for (final r in WfTimekeeper.items(c)) if (WfTimekeeper.isWager(r)) '${r['id']}'});
    }).catchError((_) {});
    try {
      // round 4: the server narrows by the range; the phone's filter stays for older servers
      final j = await WfTimekeeper.crewRequests('leave', from: _from, to: _to);
      if (mounted) setState(() { _items = [for (final i in (j['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)]; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(context: context, firstDate: DateTime(now.year - 2), lastDate: DateTime(now.year + 1, 12, 31),
        initialDateRange: DateTimeRange(start: _from, end: _to));
    if (r == null || !mounted) return;
    setState(() { _from = r.start; _to = r.end; _items = null; _error = null; _picked = true; });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _items == null ? const <Map<String, dynamic>>[]
        : WfTimekeeper.leaveReport(_items!, _from, _to, tab: const ['all', 'wager', 'employee'][_tab], wagerIds: _wagerIds);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Leave report', subtitle: '${foDay(_from)} – ${foDay(_to)}'),
      onRefresh: _load,
      children: [
        AppCard(child: OutlinedButton.icon(onPressed: _pickRange, icon: const Icon(Icons.date_range_rounded), label: Text('${foDay(_from)} – ${foDay(_to)}'))),
        AppTabs(labels: const ['All', 'Wagers', 'Employees'], index: _tab, onChanged: (i) => setState(() => _tab = i)),
        if (_items == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_items == null && _error != null)
          AppNoDataYet(what: 'the leave report', onRefresh: _load),
        if (_items != null && shown.isEmpty)
          const AppEmptyState(icon: Icons.beach_access_rounded, title: 'No leave', message: 'No leave in these days.'),
        for (final r in shown) tkRequestCard(r, 'leave'),
        const SizedBox(height: 48),
      ],
    );
  }
}
