// ═══════════════════════════════════════════════════════════════════════════
// task_performance_screen.dart — My performance (v9.3, D-93, MOBILE_API.md §19.7)
//
//   GET /tasks/performance/me?period=week|month|30d|quarter: my score and band,
//   the change vs the previous period, KPIs, findings in plain words, the weekly
//   trend, "How the score works" (weights) and, for a Team Lead, the team
//   leaderboard and who needs attention (tap → that person's tasks).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import 'task_widgets.dart';
import '../SelfService/self_service_ui.dart';
import '../task_screen.dart';

const _periods = {'week': 'This week', 'month': 'This month', '30d': 'Last 30 days', 'quarter': 'This quarter'};

/// Band → (label, colour). gold ≥ 90, silver 75–89, bronze 60–74, red < 60.
(String, Color) bandOf(String? band) => switch (band) {
      'excellent' => ('Excellent', const Color(0xFFC9A227)),
      'good' => ('Good', const Color(0xFF8A9AA6)),
      'fair' => ('Fair', const Color(0xFFB0703C)),
      'attention' => ('Needs attention', AppColors.error),
      _ => ('Not enough tasks yet', AppColors.textMuted),
    };

class TaskPerformanceScreen extends StatefulWidget {
  const TaskPerformanceScreen({super.key});

  @override
  State<TaskPerformanceScreen> createState() => _TaskPerformanceScreenState();
}

class _TaskPerformanceScreenState extends State<TaskPerformanceScreen> {
  String _period = 'month';
  Map<String, dynamic>? _r;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await WfTasks.performance(period: _period);
      if (mounted) setState(() { _r = r; _error = null; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _error = e; _loading = false; });
    }
  }

  String _pct(dynamic v) => v == null ? '–' : '$v%';

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final me = r?['me'] is Map ? Map<String, dynamic>.from(r!['me'] as Map) : null;
    // v10.11 (run 1 TK4): team lines ("0 person(s) have …") only for a lead, plain plurals
    final findings = r == null ? const <Map<String, dynamic>>[] : WfTasks.rows(r, 'findings').where((f) => showFinding(f, isLead: r['isLead'] == true)).toList();
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Task Manager',
        title: 'My performance',
        // v10.11 (run 1 TK4): "1 – 10 Oct 2026", not the raw ISO range
        subtitle: r == null ? null : r['period'] is Map ? periodRangeText((r['period'] as Map)['from'], (r['period'] as Map)['to']) : '',
        leading: const BannerBackButton(),
        action: r == null ? null : BannerIconButton(icon: Icons.help_outline_rounded, tooltip: 'How the score works', onTap: () => _howItWorks(r)),
      ),
      onRefresh: _load,
      children: [
        OfflineCopyNote(r),
        // Soft fade at the right edge hints that more periods scroll into view.
        ShaderMask(
          shaderCallback: (r) => const LinearGradient(
            colors: [Colors.black, Colors.black, Colors.transparent],
            stops: [0.0, 0.88, 1.0],
          ).createShader(r),
          blendMode: BlendMode.dstIn,
          child: AppFilterChips(labels: _periods.values.toList(), index: _periods.keys.toList().indexOf(_period), onChanged: (i) {
            setState(() => _period = _periods.keys.elementAt(i));
            _load();
          }),
        ),
        // Owner (17 Oct): never an error — a failed refresh keeps the numbers; nothing saved yet: AppNoDataYet
        if (_error != null && r == null)
          AppNoDataYet(what: 'your performance', onRefresh: _load)
        else if (r == null || _loading && r.isEmpty)
          const AppLoadingList(count: 3)
        else ...[
          _scoreCard(me, r),
          _tiles(me),
          if (findings.isNotEmpty)
            SectionCard(title: 'What this means', children: [for (final f in findings) _finding(f)]),
          if ((r['trend'] as List? ?? const []).isNotEmpty) SectionCard(title: 'Week by week', children: [_trend(WfTasks.rows(r, 'trend'))]),
          if (r['isLead'] == true) ...[
            if ((r['attention'] as List? ?? const []).isNotEmpty)
              SectionCard(title: 'Needs attention', children: [for (final a in WfTasks.rows(r, 'attention')) _attentionRow(a)]),
            SectionCard(title: 'My team', children: WfTasks.rows(r, 'team').isEmpty
                ? [Text('Nobody in your teams has tasks due in this period.', style: AppUi.caption)]
                : [for (final p in WfTasks.rows(r, 'team')) _teamRow(p)]),
          ],
        ],
      ],
    );
  }

  Widget _scoreCard(Map<String, dynamic>? me, Map<String, dynamic> r) {
    final score = me == null ? null : int.tryParse('${me['score'] ?? ''}');
    final (label, color) = bandOf(score == null ? 'too_few' : '${me!['band']}');
    final change = me == null ? null : int.tryParse('${me['change'] ?? ''}');
    return AppCard(
      child: Column(children: [
        SizedBox(
          width: 150,
          height: 150,
          child: Stack(alignment: Alignment.center, children: [
            SizedBox(
              width: 150,
              height: 150,
              child: CircularProgressIndicator(value: score == null ? 0 : score / 100, strokeWidth: 12, color: color, backgroundColor: AppColors.surface),
            ),
            Column(mainAxisSize: MainAxisSize.min, children: [
              Text(score == null ? '–' : '$score', style: TextStyle(fontSize: 40, fontWeight: FontWeight.w900, color: color)),
              Text('out of 100', style: AppUi.caption),
            ]),
          ]),
        ),
        const SizedBox(height: 10),
        Text(label, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color)),
        if (score == null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tidyPlurals('A score needs at least ${r['minTasks'] ?? 3} task(s) due in the period (you have ${me?['due'] ?? 0}).'),
                textAlign: TextAlign.center, style: AppUi.caption),
          ),
        if (change != null) ...[
          const SizedBox(height: 8),
          Chip(
            avatar: Icon(change >= 0 ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 16, color: change >= 0 ? AppColors.success : AppColors.error),
            label: Text('${change >= 0 ? '+' : ''}$change vs previous period'),
            backgroundColor: change >= 0 ? AppColors.successBg : AppColors.errorBg,
            side: BorderSide.none,
          ),
        ],
        if (me?['rank'] != null) Text('Rank ${me!['rank']} in your teams', style: AppUi.caption),
      ]),
    );
  }

  Widget _tiles(Map<String, dynamic>? me) => StatStrip(items: [
        StatItem(_pct(me?['onTimeRate']), 'On time'),
        StatItem(_pct(me?['completionRate']), 'Completed'),
        StatItem('${me?['late'] ?? 0}', 'Late', color: AppColors.warning),
        // v10.11 (run 1 TK4): overdueNow = every open overdue task (the list's set); overdueOpen
        // is the period score's count and stays only in the score. Older servers: overdueOpen.
        StatItem('${overdueNow(me)}', 'Overdue now', color: AppColors.error),
        StatItem(me?['avgDelayH'] == null ? '–' : '${me!['avgDelayH']} h', 'Avg delay'),
      ]);

  Widget _finding(Map<String, dynamic> f) {
    final (icon, color, bg) = switch ('${f['tone']}') {
      'good' => (Icons.trending_up_rounded, AppColors.success, AppColors.successBg),
      'bad' => (Icons.trending_down_rounded, AppColors.error, AppColors.errorBg),
      _ => (Icons.info_outline_rounded, AppColors.tealLight, AppColors.tealSurface),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tidyPlurals('${f['title']}'), style: TextStyle(fontWeight: FontWeight.w700, color: color)),
            if ((f['detail'] ?? '').toString().isNotEmpty) Text(tidyPlurals(humanizeDatesIn('${f['detail']}')), style: AppUi.caption),
          ]),
        ),
      ]),
    );
  }

  /// Bars per week: due (grey), done (teal), on time (green). No chart package needed.
  Widget _trend(List<Map<String, dynamic>> weeks) {
    final max = weeks.fold<int>(1, (m, w) => [m, int.tryParse('${w['due'] ?? 0}') ?? 0, int.tryParse('${w['done'] ?? 0}') ?? 0].reduce((a, b) => a > b ? a : b));
    Widget bar(dynamic v, Color c) => Container(
          width: 7,
          height: 80 * ((int.tryParse('${v ?? 0}') ?? 0) / max),
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
        );
    String label(dynamic w) {
      final d = DateTime.tryParse('$w');
      return d == null ? '$w' : '${d.day}/${d.month}';
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 100,
        // a quarter has ~13 weeks: the bars scroll sideways on a narrow phone
        // (fixed-height chart: date labels keep their size at a larger text size)
        child: MediaQuery.withNoTextScaling(child: SingleChildScrollView(scrollDirection: Axis.horizontal, reverse: true, child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final w in weeks)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                bar(w['due'], AppColors.border),
                const SizedBox(width: 2),
                bar(w['done'], AppColors.tealLight),
                const SizedBox(width: 2),
                bar(w['on_time'], AppColors.success),
              ]),
              const SizedBox(height: 4),
              Text(label(w['week']), style: AppUi.caption.copyWith(fontSize: 10)),
            ])),
        ]))),
      ),
      // baseline under the bars
      Container(height: 1, color: AppColors.divider),
      if (weeks.length < 3) ...[
        const SizedBox(height: 8),
        Text('More weeks appear here as you keep working.', textAlign: TextAlign.center, style: AppUi.caption.copyWith(fontSize: 11.5)),
      ],
      const SizedBox(height: 8),
      Wrap(alignment: WrapAlignment.center, spacing: 12, children: [
        for (final (t, c) in [('Due', AppColors.border), ('Done', AppColors.tealLight), ('On time', AppColors.success)])
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 4),
            Text(t, style: AppUi.caption),
          ]),
      ]),
    ]);
  }

  void _openPerson(Map<String, dynamic> p) => Navigator.push(context, MaterialPageRoute(
      builder: (_) => TaskScreen(onNavTap: (_) => Navigator.pop(context), assigneeId: '${p['id']}', filterLabel: '${p['name']}')));

  Widget _teamRow(Map<String, dynamic> p) {
    final score = int.tryParse('${p['score'] ?? ''}');
    final (label, color) = bandOf(score == null ? 'too_few' : '${p['band']}');
    final change = int.tryParse('${p['change'] ?? ''}');
    final overdue = overdueNow(p);   // v10.11 (run 1 TK4)
    return InkWell(
      onTap: () => _openPerson(p),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          SizedBox(width: 28, child: Text(p['rank'] == null ? '–' : '#${p['rank']}', style: const TextStyle(fontWeight: FontWeight.w800))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                Text(score == null ? label : '$score · $label', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
              ]),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: score == null ? 0 : score / 100, minHeight: 6, color: color, backgroundColor: AppColors.surface),
              const SizedBox(height: 2),
              Text([
                if (change != null) '${change >= 0 ? '↑' : '↓'} ${change.abs()}',
                if (overdue > 0) '$overdue overdue now',
                '${p['due'] ?? 0} due',
              ].join(' · '), style: AppUi.caption.copyWith(color: overdue > 0 ? AppColors.error : null)),
            ]),
          ),
          Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
        ]),
      ),
    );
  }

  Widget _attentionRow(Map<String, dynamic> a) => ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        leading: Icon(Icons.warning_amber_rounded, color: AppColors.error),
        title: Text('${a['name']}'),
        subtitle: Text('${tidyPlurals('${a['reason'] ?? ''}')}${a['department'] != null ? ' · ${a['department']}' : ''}', style: AppUi.caption),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: a['type'] == 'employee' && a['id'] != null ? () => _openPerson(a) : null,
      );

  void _howItWorks(Map<String, dynamic> r) {
    final w = r['weights'] is Map ? Map<String, dynamic>.from(r['weights'] as Map) : const <String, dynamic>{};
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,   // owner (17 Oct): scrolls on a small phone / larger text (was 62 px cut)
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('How the score works', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
            const SizedBox(height: 8),
            Text('Your score (0–100) is made of the tasks due in the period:', style: AppUi.body),
            const SizedBox(height: 8),
            InfoRow('Done on time', '${w['onTime'] ?? '–'}%'),
            InfoRow('Completed', '${w['completion'] ?? '–'}%'),
            InfoRow('Nothing overdue', '${w['overdue'] ?? '–'}%'),
            InfoRow('Short delays', '${w['delay'] ?? '–'}%'),
            const SizedBox(height: 8),
            Text('Bands: 90+ Excellent · 75–89 Good · 60–74 Fair · below 60 Needs attention. '
                'With fewer than ${r['minTasks'] ?? 3} tasks due there is no score yet. Your company sets these weights.', style: AppUi.caption),
          ]),
        ),
      ),
    );
  }
}

/// v10.11 (run 1 TK4): current overdue count of a performance row (me or a team line):
/// overdueNow when the server sends it, else the older overdueOpen (pure).
int overdueNow(Map<String, dynamic>? row) => int.tryParse('${row?['overdueNow'] ?? row?['overdueOpen'] ?? 0}') ?? 0;
