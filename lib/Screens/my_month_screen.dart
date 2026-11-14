// MOBILE_API §18.12 GET /me/month + §18.15 GET /me/record: the server's own month for the
// employee — every day with its status, times and worked minutes, the month totals, and the
// month's warnings (late, missing punch, tracking gaps …). Read-only.
import '../Services/wf_refresh.dart';
import 'package:flutter/material.dart';
import '../Services/wf_day_status.dart';
import '../ui/day_sync_note.dart';

import '../AppColors.dart';
import '../Services/wf_my_views.dart';
import '../ui/app_date_fmt.dart';
import '../ui/app_ui.dart';

class MyMonthScreen extends StatefulWidget {
  const MyMonthScreen({super.key});

  @override
  State<MyMonthScreen> createState() => _MyMonthScreenState();
}

class _MyMonthScreenState extends State<MyMonthScreen> with WfRefreshOnChange<MyMonthScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'attendance', 'leave', 'shift'};   // 26 Oct (stale-data audit): + shift
  @override
  void onServerChange() => _load();

  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  int _tab = 0;   // 0 days, 1 warnings
  MonthView? _days, _record;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _gen = 0;   // Audit 23 Oct (F7-03): only the newest month's reply is shown

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() => _loading = true);
    final k = WfMyViews.monthKey(_month);
    // Audit (selfservice): both months load together (they were one after the other)
    final both = await Future.wait([WfMyViews.month(k), WfMyViews.record(k)]);
    final d = both[0], r = both[1];
    if (!mounted || gen != _gen) return;   // Audit 23 Oct (F7-03): a slower, older month
    setState(() { _days = d; _record = r; _loading = false; });
  }

  void _shift(int by) {
    final next = DateTime(_month.year, _month.month + by);
    final now = DateTime.now();
    if (next.isAfter(DateTime(now.year, now.month + 1))) return;   // the server refuses later months
    setState(() { _month = next; _days = null; _record = null; });
    _load();
  }

  /// Owner (17 Oct): a passing problem (server down / busy) or no reason at all (offline) is not a refusal.
  static bool _isRefusal(String? problem) =>
      problem != null && problem != WfMyViews.plainHttpReason(500) && problem != WfMyViews.plainHttpReason(429);

  ChipTone _tone(String t) => switch (t) {
        'success' => ChipTone.success,
        'warning' => ChipTone.warning,
        'danger' => ChipTone.danger,
        'info' => ChipTone.info,
        _ => ChipTone.neutral,
      };

  @override
  Widget build(BuildContext context) {
    final view = _tab == 0 ? _days : _record;
    return BannerScaffold(
      banner: const AppBanner(
        eyebrow: 'Attendance',
        title: 'My month',
        subtitle: 'As the server counts it',
        leading: BannerBackButton(),
      ),
      onRefresh: _load,
      children: [
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(children: [
          IconButton(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_left_rounded)),
          Expanded(
            child: Text(AppDateFmt.monthYear(WfMyViews.monthKey(_month)),
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          IconButton(onPressed: () => _shift(1), icon: const Icon(Icons.chevron_right_rounded)),
        ]),
        ),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Days')),
            ButtonSegment(value: 1, label: Text('Warnings')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
        const SizedBox(height: 12),
        // Owner (17 Oct): never an error — the saved copy shows with a quiet "Last updated …" line
        if (view?.fromCache == true && view?.data != null && view?.fetchedAt != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Icon(Icons.history_rounded, size: 14, color: AppColors.textMuted),
              const SizedBox(width: 6),
              Expanded(child: Text(LastUpdatedNote.text(view!.fetchedAt!, DateTime.now()), style: TextStyle(fontSize: 12, color: AppColors.textMuted))),
            ]),
          ),
        if (_loading && view?.data == null)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (view?.data == null)
          // Owner (17 Oct): nothing saved yet — AppNoDataYet; a refusal (no access, not available) is said neutrally
          AppCard(child: _isRefusal(view?.problem)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: view!.problem!, actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: _load)
              : AppNoDataYet(what: 'this month', onRefresh: _load))
        else if (_tab == 0)
          ..._daysView(view!.data!)
        else
          ..._recordView(view!.data!),
      ],
    );
  }

  List<Widget> _daysView(Map<String, dynamic> d) {
    final t = d['totals'] is Map ? d['totals'] as Map : const {};
    final days = [for (final x in (d['days'] as List? ?? const [])) if (x is Map) x];
    return [
      AppCard(
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          StatusChip(label: 'Present ${t['present'] ?? 0}', tone: ChipTone.success),
          StatusChip(label: 'Late ${WfMyViews.lateDays(t, days)}', tone: ChipTone.warning),
          // owner 5 Nov (server release after 1.30.0): came but clocked out early, shift still running
          if ((t['cameLeft'] as num? ?? 0) > 0) StatusChip(label: 'Came · clocked out ${t['cameLeft']}', tone: ChipTone.info),
          StatusChip(label: 'Absent ${t['absent'] ?? 0}', tone: ChipTone.danger),
          StatusChip(label: 'Leave ${t['leave'] ?? 0}', tone: ChipTone.info),
          StatusChip(label: 'Half days ${t['halfDays'] ?? 0}', tone: ChipTone.warning),
          StatusChip(label: 'Missing punch ${t['missingPunch'] ?? 0}', tone: ChipTone.danger),
          StatusChip(label: 'Worked ${WfMyViews.hm(t['workedMinutes'])}', tone: ChipTone.neutral),
          StatusChip(label: 'Overtime approved ${WfMyViews.hm(t['overtimeApprovedMinutes'])}', tone: ChipTone.neutral),
        ]),
      ),
      for (final day in days.reversed) ...[const SizedBox(height: 10), _dayCard(day)],
    ];
  }

  Widget _dayCard(Map day) {
    final date = DateTime.tryParse('${day['date']}');
    final status = WfMyViews.dayStatus(day, DateTime.now());
    final kept = status != '${day['status'] ?? ''}';   // yesterday still "in progress" in a saved copy
    // owner 5 Nov: never "Absent" while the shift runs (short chip words; the worked time is a line)
    final running = isCameLeft(day) ? 'Came · clocked out' : isNotInYet(day) ? 'Not in yet' : null;
    final help = runningDayHelp(day);
    final lines = <String>[
      if (day['firstIn'] != null || day['lastOut'] != null) 'In ${day['firstIn'] == null ? '—' : AppDateFmt.clock(day['firstIn'])} · Out ${day['lastOut'] == null ? '—' : AppDateFmt.clock(day['lastOut'])}',
      if ((day['workedMinutes'] as num? ?? 0) > 0 || isCameLeft(day)) 'Worked ${WfMyViews.hm(day['workedMinutes'])}',
      if ((day['lateMinutes'] as num? ?? 0) > 0) 'Late ${WfMyViews.hm(day['lateMinutes'])}',
      if ((day['earlyMinutes'] as num? ?? 0) > 0) 'Left early ${WfMyViews.hm(day['earlyMinutes'])}',
      if ((day['overtimeMinutes'] as num? ?? 0) > 0)
        'Overtime ${WfMyViews.hm(day['overtimeMinutes'])}${WfMyViews.overtimeWords(day['overtimeStatus'], day['overtimeApprovedMinutes'])}',
      if (day['leaveName'] != null) 'Leave: ${day['leaveName']}',
      if (day['holidayName'] != null) 'Holiday: ${day['holidayName']}',
      if ((day['sessionCount'] as num? ?? 0) > 1) '${day['sessionCount']} clock-ins',
      if ((day['autoClockOuts'] as num? ?? 0) > 0) '${day['autoClockOuts']} automatic clock-out(s)',
      if (day['corrected'] == true) 'Corrected by HR',
      if (help != null) help,
    ];
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(date == null ? '${day['date']}' : AppDateFmt.shortDay(date),
                style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
          // 5 Nov: a longer status ("Came · clocked out") shrinks to fit a narrow phone
          Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child:
          StatusChip(label: kept ? 'Missing clock-out' : running ?? '${day['label'] ?? status}',
              tone: running != null ? (isCameLeft(day) ? ChipTone.info : ChipTone.neutral) : _tone(WfMyViews.tone(status))))),
        ]),
        for (final l in lines) ...[
          const SizedBox(height: 4),
          Text(l, style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
        ],
        // Work-Force Dev 5 Nov (§18.12.1): records sent after the shift end changed this day
        DaySyncNote(day: day, currentStatus: kept ? 'Missing clock-out' : running ?? '${day['label'] ?? dayStatusName(status)}'),
      ]),
    );
  }

  List<Widget> _recordView(Map<String, dynamic> d) {
    final t = d['totals'] is Map ? d['totals'] as Map : const {};
    final items = [for (final x in (d['items'] as List? ?? const [])) if (x is Map) x];
    if (items.isEmpty) {
      return [const AppCard(child: Text('No warnings this month.'))];
    }
    return [
      AppCard(
        child: Wrap(spacing: 8, children: [
          StatusChip(label: 'Serious ${t['red'] ?? 0}', tone: ChipTone.danger),
          StatusChip(label: 'Warnings ${t['amber'] ?? 0}', tone: ChipTone.warning),
        ]),
      ),
      for (final i in items.reversed) ...[
        const SizedBox(height: 10),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('${i['label'] ?? i['kind']}', style: const TextStyle(fontWeight: FontWeight.w800))),
              StatusChip(
                  label: i['reviewed'] == true ? 'Corrected' : ('${i['severity']}' == 'red' ? 'Serious' : 'Warning'),
                  tone: i['reviewed'] == true
                      ? ChipTone.success
                      : ('${i['severity']}' == 'red' ? ChipTone.danger : ChipTone.warning)),
            ]),
            const SizedBox(height: 4),
            Text([
              if (DateTime.tryParse('${i['day']}') != null) AppDateFmt.shortDay(DateTime.parse('${i['day']}')),
              if ((i['count'] as num? ?? 1) > 1) '${i['count']} times',
              if ('${i['detail'] ?? ''}'.isNotEmpty) '${i['detail']}',
            ].join(' · '), style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          ]),
        ),
      ],
    ];
  }
}
