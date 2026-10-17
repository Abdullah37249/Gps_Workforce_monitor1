// ═══════════════════════════════════════════════════════════════════════════
// team_screen.dart — "My team" for team leaders and department heads (v7)
//
// GET /mobile/team?date= on OUR server: the day's attendance of the people the
// employee leads (present / late / absent / on leave / not in yet / off) and who
// is on duty now. Replaces the old attendanceanalytics / gpsattendancereport
// calls; task stats are a next-phase module and are not shown.
// ═══════════════════════════════════════════════════════════════════════════
import '../../Services/wf_refresh.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_today.dart';
import '../../ui/app_ui.dart';
import 'self_service_ui.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

const Map<String, String> _stateLabel = {
  'present': 'Present', 'late': 'Late', 'absent': 'Absent', 'leave': 'On leave', 'not_in': 'Not in yet', 'off': 'Off',
};
ChipTone _tone(String s) => switch (s) {
      'present' => ChipTone.success,
      'late' => ChipTone.warning,
      'absent' => ChipTone.danger,
      'leave' => ChipTone.info,
      _ => ChipTone.neutral,
    };
// Audit (15 Oct): 'off' too — the server sends it (summary.off and state 'off')
const List<String?> _filters = [null, 'present', 'late', 'absent', 'leave', 'not_in', 'off'];

/// Full screen (from the menu).
class TeamScreen extends StatelessWidget {
  const TeamScreen({super.key});
  @override
  Widget build(BuildContext context) => BannerScaffold(
        showOfflineBanner: true, // UI (15 Oct): connectivity bar under the banner
        banner: selfBanner(context, eyebrow: 'My team', title: 'Team attendance', subtitle: 'Who is in, late, absent or on leave'),
        body: const TeamTodayView(),
      );
}

/// The team view without its own scaffold (also used as a tab on the Company screen).
class TeamTodayView extends StatefulWidget {
  const TeamTodayView({super.key});
  @override
  State<TeamTodayView> createState() => _TeamTodayViewState();
}

class _TeamTodayViewState extends State<TeamTodayView> with WfRefreshOnChange<TeamTodayView> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'team', 'attendance'};
  @override
  void onServerChange() => _load();

  DateTime _date = DateTime.now();
  DateTime? _companyToday;   // v10.5: the company's date, not the phone's
  Map<String, dynamic>? _data;
  DateTime? _dataDate;   // Owner (17 Oct): the day _data is for — kept on screen when a refresh of that day fails
  Object? _error;
  bool _loading = true;
  int _filter = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      if (_companyToday == null) {
        _companyToday = await WfConfig.companyToday();
        _date = _companyToday!;
      }
      final date = _date;
      final d = await WfSelf.team(date: date);
      if (mounted) setState(() { _data = d; _dataDate = date; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _error = e; _loading = false; });
    }
  }

  Future<void> _pickDate() async {
    final now = _companyToday ?? WfToday.lastCompanyToday ?? DateTime.now();   // UI (15 Oct)
    final d = await showDatePicker(context: context, initialDate: _date, firstDate: now.subtract(const Duration(days: 60)), lastDate: now);
    if (d != null) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() => _date = d);
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Owner (17 Oct): never an error — the shown day stays on a failed refresh; another day's rows are not shown
    final have = _data != null && _dataDate == _date;
    final s = Map<String, dynamic>.from((have ? _data!['summary'] : null) as Map? ?? const {});
    final items = [for (final i in ((have ? _data!['items'] : null) as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
    final f = _filters[_filter];
    final shown = f == null ? items : items.where((i) => i['state'] == f).toList();
    String n(String k) => _loading || !have ? '–' : '${s[k] ?? 0}';
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        AppCard(
          onTap: _pickDate,
          child: Row(children: [
            Icon(Icons.calendar_month_rounded, color: AppColors.tealLight),
            const SizedBox(width: 10),
            Expanded(child: Text(DateFormat('EEEE, d MMM yyyy').format(_date), style: AppUi.title)),
            Text(_loading ? '' : '${n('onDuty')} on duty now', style: AppUi.caption),
          ]),
        ),
        StatStrip(items: [
          StatItem(n('total'), 'Team'),
          StatItem(n('present'), 'Present', color: AppColors.success),
          StatItem(n('late'), 'Late', color: AppColors.warning),
          StatItem(n('absent'), 'Absent', color: AppColors.error),
        ]),
        StatStrip(items: [
          StatItem(n('onLeave'), 'On leave'),
          StatItem(n('notIn'), 'Not in yet'),
          StatItem(n('off'), 'Off'),
        ]),
        AppFilterChips(labels: [for (final x in _filters) x == null ? 'All' : _stateLabel[x]!], index: _filter, onChanged: (i) => setState(() => _filter = i)),
        if (_loading)
          const AppLoadingList()
        else if (_error != null && !have)
          (_error is WfApiError && (_error as WfApiError).code == 'NOT_A_LEADER')
              ? const AppEmptyState(icon: Icons.groups_rounded, title: 'No team', message: 'You do not lead a team or a department.')
              : _loadProblem(_error!, 'your team for this day', _load)
        else if (shown.isEmpty)
          const AppEmptyState(icon: Icons.groups_rounded, title: 'Nobody here', message: 'No team member in this list.')
        else
          for (final m in shown) _member(m),
      ]),
    );
  }

  Widget _member(Map<String, dynamic> m) {
    final state = '${m['state']}';
    final lateMin = (m['lateMinutes'] as num?)?.toInt() ?? 0;
    return AppCard(
      child: Row(children: [
        AppAvatar(name: '${m['name']}'),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('${m['name']}', style: AppUi.title)),
              if (m['onDuty'] == true) const Icon(Icons.circle, size: 9, color: AppColors.greenDot),
            ]),
            Text('${m['code']}${m['designation'] != null ? ' · ${m['designation']}' : ''}', style: AppUi.caption),
            const SizedBox(height: 4),
            Text([
              if (m['clockIn'] != null) 'In ${m['clockIn']}',
              if (m['clockOut'] != null) 'Out ${m['clockOut']}',
              if (lateMin > 0) '$lateMin min late',
              if (m['battery'] != null && m['onDuty'] == true) 'Battery ${m['battery']}%',
            ].join(' · '), style: AppUi.caption),
          ]),
        ),
        const SizedBox(width: 8),
        StatusChip(label: _stateLabel[state] ?? state, tone: _tone(state)),
      ]),
    );
  }
}
