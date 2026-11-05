// ═══════════════════════════════════════════════════════════════════════════
// tk_report_screen.dart — Attendance report (Timekeeper review part 2, 16 Oct)
//   GET /timekeeper/attendance?from&to (at most 62 days; this month to today by default). Per
//   person: the totals, then each day with every in → out, the time and the number of sessions.
//   A missing in or out is shown in red; sessions made offline are labelled.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import '../../Services/wf_day_status.dart';

import '../../AppColors.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';

class TkReportScreen extends StatefulWidget {
  const TkReportScreen({super.key});
  @override
  State<TkReportScreen> createState() => _TkReportScreenState();
}

class _TkReportScreenState extends State<TkReportScreen> {
  late DateTime _from, _to;
  Map<String, dynamic>? _data;
  Object? _error;
  String? _rangeError;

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
    final (from, to) = (_from, _to);
    setState(() { _data = null; _error = null; });
    try {
      final j = await WfTimekeeper.attendance(from, to);
      if (mounted && from == _from && to == _to) setState(() => _data = j);
    } catch (e) {
      if (mounted && from == _from && to == _to) setState(() => _error = e);
    }
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(context: context, firstDate: DateTime(now.year - 2), lastDate: now,
        initialDateRange: DateTimeRange(start: _from, end: _to), helpText: 'At most ${WfTimekeeper.reportMaxDays} days');
    if (r == null || !mounted) return;
    final err = WfTimekeeper.reportRangeError(r.start, r.end);
    if (err != null) {
      setState(() => _rangeError = err);   // the 62-day limit is enforced: the old range stays
      return;
    }
    setState(() { _from = r.start; _to = r.end; _rangeError = null; _picked = true; });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final people = _data == null ? const <Map<String, dynamic>>[] : WfTimekeeper.reportPeople(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Attendance report', subtitle: '${foDay(_from)} – ${foDay(_to)}'),
      onRefresh: _load,
      children: [
        // in a card: on the banner's edge the button read as part of the header (as on My month)
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: OutlinedButton.icon(onPressed: _pickRange, icon: const Icon(Icons.date_range_rounded), label: Text('${foDay(_from)} – ${foDay(_to)}')),
        ),
        if (_rangeError != null) AppInfoBanner(icon: Icons.error_outline_rounded, message: _rangeError!, tone: InfoTone.danger),
        if (_data == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_data == null && _error != null)
          AppNoDataYet(what: 'the report', onRefresh: _load),
        if (_data != null && people.isEmpty)
          const AppEmptyState(icon: Icons.groups_rounded, title: 'Nobody here', message: 'No one was in your crew in these days.'),
        for (final p in people) _person(p),
        const SizedBox(height: 48),
      ],
    );
  }

  Widget _person(Map<String, dynamic> p) {
    final t = p['totals'] is Map ? p['totals'] as Map : const {};
    final days = WfTimekeeper.reportDays(p);
    final missing = (t['missing'] as num?)?.toInt() ?? days.where(WfTimekeeper.dayMissing).length;
    return AppCard(child: ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      title: Text('${p['full_name'] ?? ''}', style: AppUi.title.copyWith(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text([p['code'], p['is_wager'] == true ? 'Wager' : 'Employee', p['department']]
            .where((e) => e != null && '$e'.isNotEmpty).join(' · '), style: AppUi.caption),
        Text('${t['present'] ?? 0} of ${t['days'] ?? days.length} days present · ${t['leave'] ?? 0} leave · '
            '${WfTimekeeper.minutesText(t['minutes'])} · ${t['sessions'] ?? 0} session${(t['sessions'] ?? 0) == 1 ? '' : 's'}', style: AppUi.caption),
        if (missing > 0) Text('$missing missing in / out', style: AppUi.caption.copyWith(color: AppColors.error, fontWeight: FontWeight.w700)),
      ]),
      children: [for (final d in days) _day(d)],
    ));
  }

  Widget _day(Map<String, dynamic> d) {
    final sessions = WfTimekeeper.reportSessions(d);
    final red = WfTimekeeper.dayMissing(d);
    final date = DateTime.tryParse('${d['date'] ?? ''}');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.textMuted.withValues(alpha: 0.2)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(date == null ? '${d['date'] ?? ''}' : foDay(date), style: AppUi.body.copyWith(fontWeight: FontWeight.w700))),
          if (d['holiday'] != null && d['holiday'] != false) const StatusChip(label: 'Holiday', tone: ChipTone.info)
          else if (d['leave'] != null && d['leave'] != false)
            StatusChip(label: d['leave'] is Map ? WfTimekeeper.leaveWords(d['leave']) : 'Leave', tone: ChipTone.info)
          // owner 5 Nov: never "Absent" while the shift runs
          else if (isCameLeft(d)) const StatusChip(label: 'Came · clocked out', tone: ChipTone.info)
          else if (isNotInYet(d)) const StatusChip(label: 'Not in yet')
          else if ('${d['status'] ?? ''}'.isNotEmpty) StatusChip(label: dayStatusWords('${d['status']}')),
        ]),
        for (final s in sessions)
          Text('${s['inLocal'] == null ? 'Missing in' : AppDateFmt.clock(s['inLocal'])} → ${s['outLocal'] == null ? 'Missing out' : AppDateFmt.clock(s['outLocal'])}'
              '${s['minutes'] == null ? '' : ' · ${WfTimekeeper.minutesText(s['minutes'])}'}'
              '${WfTimekeeper.sessionOffline(s) ? ' · made offline' : ''}${WfTimekeeper.overtimeTag(s)}',
              style: AppUi.caption.copyWith(color: s['in'] == null || s['out'] == null ? AppColors.error : null)),
        if (sessions.isNotEmpty || (d['totalMinutes'] ?? 0) != 0)
          Text('Total ${WfTimekeeper.minutesText(d['totalMinutes'])} · ${d['sessionCount'] ?? sessions.length} '
              '${(d['sessionCount'] ?? sessions.length) == 1 ? 'session' : 'sessions'}', style: AppUi.caption),
        if (WfTimekeeper.dayOvertimeLine(d) case final ot?)
          Text(ot, style: AppUi.caption.copyWith(color: AppColors.warning, fontWeight: FontWeight.w700)),
        if (red)
          Text([if (d['missingIn'] == true) 'Missing in', if (d['missingOut'] == true) 'Missing out'].join(' · ').ifEmpty('Missing in / out'),
              style: AppUi.caption.copyWith(color: AppColors.error, fontWeight: FontWeight.w700)),
      ]),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

/// Pure: a report day status in plain words (unknown codes: underscores become spaces).
String dayStatusWords(String s) => switch (s) {
      'present' => 'Present',
      'late' => 'Late',
      'absent' => 'Absent',
      'incomplete' => 'Missing in / out',
      'missing_punch' => 'Missing in / out',
      'half_day' => 'Half day',
      'weekly_off' => 'Weekly off',
      'weekly_off_worked' => 'Worked on weekly off',
      'holiday' => 'Holiday',
      'holiday_worked' => 'Worked on holiday',
      'leave' => 'Leave',
      'in_progress' => 'In progress',
      'no_shift' => 'No shift',
      _ => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1).replaceAll('_', ' ')}',
    };
