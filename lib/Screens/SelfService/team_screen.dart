// ═══════════════════════════════════════════════════════════════════════════
// team_screen.dart — "My team" for team leaders and department heads (v7)
//
// GET /mobile/team?date= on OUR server: the day's attendance of the people the
// employee leads (present / late / absent / on leave / not in yet / off) and who
// is on duty now. Replaces the old attendanceanalytics / gpsattendancereport
// calls; task stats are a next-phase module and are not shown.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import '../../Services/wf_refresh.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_today.dart';
import '../../Services/wf_day_status.dart';
import '../../ui/app_ui.dart';
import 'self_service_ui.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

const Map<String, String> _stateLabel = {
  'present': 'Present', 'late': 'Late', 'came_left': 'Came · clocked out', 'absent': 'Absent', 'leave': 'On leave', 'not_in': 'Not in yet', 'off': 'Off',
};
ChipTone _tone(String s) => switch (s) {
      'present' => ChipTone.success,
      'late' => ChipTone.warning,
      'came_left' => ChipTone.info,   // owner 5 Nov: not Absent while the shift runs
      'absent' => ChipTone.danger,
      'leave' => ChipTone.info,
      _ => ChipTone.neutral,
    };
// Audit (15 Oct): 'off' too — the server sends it (summary.off and state 'off')
const List<String?> _filters = [null, 'present', 'late', 'came_left', 'absent', 'leave', 'not_in', 'off'];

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

  /// Pure (26 Oct, stale-data audit): the day to show after the company's date was read again —
  /// "today" moves on with it; a past day the leader picked stays.
  static DateTime dateAfterResume(DateTime shown, DateTime? oldToday, DateTime newToday) =>
      (oldToday == null || shown == oldToday) ? newToday : shown;

  @override
  State<TeamTodayView> createState() => _TeamTodayViewState();
}

class _TeamTodayViewState extends State<TeamTodayView> with WfRefreshOnChange<TeamTodayView>, WidgetsBindingObserver {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'team', 'attendance'};
  @override
  void onServerChange() => _load(quiet: true);

  DateTime _date = DateTime.now();
  DateTime? _companyToday;   // v10.5: the company's date, not the phone's
  Map<String, dynamic>? _data;
  DateTime? _dataDate;   // Owner (17 Oct): the day _data is for — kept on screen when a refresh of that day fails
  Object? _error;
  bool _loading = true;
  int _filter = 0;

  Timer? _poll;   // 26 Oct (stale-data audit): who is in / on duty changes all day

  @override
  void initState() {
    super.initState();
    _load();
    // 26 Oct (stale-data audit): as chats_screen — every 60 s while on screen and the app is in front
    WidgetsBinding.instance.addObserver(this);
    _startPoll();
  }

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 60), (_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      _load(quiet: true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _poll?.cancel();
      _poll = null;
    } else if (state == AppLifecycleState.resumed) {
      if (!mounted || _poll != null) return;
      _resumed();
      _startPoll();
    }
  }

  /// 26 Oct (stale-data audit): back after a while — the company's date may have moved on (the
  /// view showing "today" follows it), then the day is read again.
  Future<void> _resumed() async {
    try {
      final t = await WfConfig.companyToday();
      if (!mounted) return;
      final next = TeamTodayView.dateAfterResume(_date, _companyToday, t);
      setState(() { _date = next; _companyToday = t; });
    } catch (_) {}
    if (mounted) await _load(quiet: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  /// [quiet] (26 Oct, stale-data audit): a timer / resume / server reload — the rows stay on
  /// screen and a failure changes nothing.
  Future<void> _load({bool quiet = false}) async {
    // 26 Oct (stale-data audit): the skeleton only when nothing of this day is on screen
    final have = _data != null && _dataDate == _date;
    setState(() { _loading = !have; if (!quiet) _error = null; });
    try {
      if (_companyToday == null) {
        _companyToday = await WfConfig.companyToday();
        _date = _companyToday!;
      }
      final date = _date;
      final d = await WfSelf.team(date: date);
      if (mounted) setState(() { _data = d; _dataDate = date; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { if (!quiet || _data == null) _error = e; _loading = false; });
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
            Expanded(child: Text(DateFormat('EEEE, dd MMM yyyy').format(_date), style: AppUi.title)),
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
          // owner 5 Nov (server release after 1.30.0; missing = 0)
          StatItem(n('cameLeft'), 'Came · clocked out'),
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
              if (isCameLeft(m)) workedWords(m['workedMinutes']),
              if (m['battery'] != null && m['onDuty'] == true) 'Battery ${m['battery']}%',
            ].join(' · '), style: AppUi.caption),
          ]),
        ),
        const SizedBox(width: 8),
        // 5 Nov: a longer status ("Came · clocked out") shrinks to fit a narrow phone
        Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
            child: StatusChip(label: _stateLabel[state] ?? state, tone: _tone(state)))),
      ]),
    );
  }
}
