// ═══════════════════════════════════════════════════════════════════════════
// timesheet_screen.dart — My timesheet (v8, D-90)
//
//   Time on tasks is recorded by the server from Start / Hold / Done and the
//   task timer ("automatic"). The employee adds other work (meeting, travel …),
//   removes own entries while the day is open, and submits each day.
//   A lead may send a day back with a note ("Sent back by … : …").
// ═══════════════════════════════════════════════════════════════════════════
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_tasks.dart';
import '../../Services/wf_today.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../../ui/owned_dialog.dart';
import '../SelfService/self_service_ui.dart';
import 'task_widgets.dart';

class TimesheetScreen extends StatefulWidget {
  const TimesheetScreen({super.key});

  @override
  State<TimesheetScreen> createState() => _TimesheetScreenState();
}

class _TimesheetScreenState extends State<TimesheetScreen> with WfRefreshOnChange {
  late DateTime _weekStart;
  late DateTime _day;
  Map<String, dynamic>? _s;
  Object? _error;
  bool _busy = false;
  // v10.11 (run 1 TK1/TK6): the phone's own attendance state (the server counts closed sessions only)
  bool _clockedIn = false;
  // Phase 1 (17 Oct audit): "Add work" runs once — taken before the task lookup and the sheet.
  final _addGuard = WfBusyGuard();
  // Phase 1 (17 Oct audit): the entry's clientRef, kept for a retry of the SAME entry (never a
  // new one per tap), cleared once the server took it.
  String? _addRetryKey, _addRetryRef;

  static DateTime _d(DateTime x) => DateTime(x.year, x.month, x.day);
  // UI (15 Oct): "today" is the company's date, not the phone's.
  static DateTime get _today => _d(WfToday.lastCompanyToday ?? DateTime.now());

  @override
  void initState() {
    super.initState();
    _day = _today;
    _weekStart = _day.subtract(Duration(days: _day.weekday - 1));
    _load();
    // UI (15 Oct): settle on the company's date once it is known; reload only if it moved the day.
    WfToday.companyToday().then((t) {
      if (!mounted || t == _day) return;
      setState(() {
        _day = t;
        _weekStart = t.subtract(Duration(days: t.weekday - 1));
        _s = null;
        _error = null;
      });
      _load();
    }).catchError((_) {});
  }

  Future<void> _readClock() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      _clockedIn = prefs.getBool('isClockedIn') ?? false;
    } catch (_) {
      _clockedIn = false;
    }
  }

  int _gen = 0;   // Audit 23 Oct (F4-01): only the newest week's reply is shown

  // 26 Oct (stale-data audit): a manager approved / changed time → the open week follows
  @override
  Set<String> get refreshTopics => const {'tasks', 'timesheet'};

  @override
  void onServerChange() => _load();

  Future<void> _load() async {
    final gen = ++_gen;
    try {
      final s = await WfTasks.timesheet(_weekStart, _weekStart.add(const Duration(days: 6)));
      await _readClock();
      if (!mounted || gen != _gen) return;   // Audit 23 Oct (F4-01): an older week replied late
      setState(() {
        _s = s;
        _error = null;
      });
    } catch (e) {
      if (mounted && gen == _gen) setState(() => _error = e);
    }
  }

  void _week(int dir) {
    final next = _weekStart.add(Duration(days: 7 * dir));
    if (next.isAfter(_today)) return;
    setState(() {
      _weekStart = next;
      _day = next;
      _s = null;
      _error = null;   // Audit (15 Oct): a new week starts clean
    });
    _load();
  }

  Future<void> _run(Future<void> Function() fn, String done) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
      if (mounted) showDone(context, done);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _dayKey => WfTasks.day(_day);

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final days = s == null ? <Map<String, dynamic>>[] : WfTasks.rows(s, 'days');
    final d = days.where((x) => x['work_date'] == _dayKey).firstOrNull;
    final entries = s == null ? <Map<String, dynamic>>[] : WfTasks.rows(s, 'entries').where((e) => e['work_date'] == _dayKey).toList();
    // Run 2 (F22): the running task's time so far (the server writes it when the clock stops)
    final live = s == null ? null : runningTimesheetEntry(running: s['running'], dayEntries: entries, day: _day, now: DateTime.now());
    final liveMin = (live?['minutes'] as int?) ?? 0;
    final liveToday = s == null ? 0 : (runningTimesheetEntry(running: s['running'], dayEntries: WfTasks.rows(s, 'entries').where((e) => e['work_date'] == WfTasks.day(_today)).toList(),
        day: _today, now: DateTime.now())?['minutes'] as int? ?? 0);
    if (live != null) entries.insert(0, live);
    final week = days.fold<int>(0, (n, x) => n + (int.tryParse('${x['minutes'] ?? 0}') ?? 0)) + liveMin;
    final submitted = d?['status'] == 'submitted';
    final future = _day.isAfter(_today);
    final noEmployee = s != null && s['employee'] == null;
    // Audit (15 Oct): the server now counts today's sessions (open one too) — its value only, no phone add-on.
    final clocked = d?['clocked_minutes'] == null ? null : int.tryParse('${d!['clocked_minutes']}');
    // Audit (15 Oct): the timesheet answer has no clocked-in flag yet, so this is the phone's view — worded softly.
    final runningNotClocked = s != null && s['running'] is Map && !_clockedIn && _dayKey == WfTasks.day(_today);
    return BannerScaffold(
      banner: const AppBanner(eyebrow: 'Task Manager', title: 'My timesheet', subtitle: 'Time on tasks is recorded automatically', leading: BannerBackButton()),
      onRefresh: _load,
      bottomBar: s == null || submitted || future || noEmployee
          ? null
          : AppBottomBar(
              child: Row(children: [
                Expanded(child: AppButton(label: 'Add work', icon: Icons.add_rounded, kind: AppButtonKind.secondary, height: 46, onPressed: _busy ? null : _addWork)),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    label: 'Submit day', icon: Icons.send_rounded, height: 46, loading: _busy,
                    // Nothing to submit yet → calm outlined look instead of a washed-out primary.
                    kind: entries.isEmpty && !_busy ? AppButtonKind.secondary : AppButtonKind.primary,
                    onPressed: _busy || entries.isEmpty ? null : () => _run(() => WfTasks.submitDay(_day), 'Timesheet submitted'),
                  ),
                ),
              ]),
            ),
      // Owner (17 Oct): never an error — a failed refresh keeps the week; nothing saved yet: AppNoDataYet
      children: _error != null && s == null
          ? [AppNoDataYet(what: 'your timesheet', onRefresh: _load)]
          : s == null
              ? const [AppLoadingList(count: 3)]
              : noEmployee
                  ? [const AppEmptyState(icon: Icons.schedule_rounded, title: 'No timesheet', message: 'Timesheets are kept by employees.')]
                  : [
                      OfflineCopyNote(s),
                      StatStrip(items: [
                        StatItem(hm((int.tryParse('${d?['minutes'] ?? 0}') ?? 0) + liveMin), 'This day'),
                        StatItem(clocked == null ? '–' : hm(clocked), 'Clocked in',
                            color: clocked == null ? AppColors.textMuted : null),
                        StatItem(hm(week), 'This week'),
                        StatItem(s['running'] is Map ? '${(s['running'] as Map)['code'] ?? (s['running'] as Map)['task_code'] ?? ''}' : '–', 'Running',
                  color: s['running'] is Map ? AppColors.success : AppColors.textMuted),
                      ]),
                      AppCard(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                        child: Column(children: [
                          Row(children: [
                            IconButton(icon: const Icon(Icons.chevron_left_rounded), onPressed: () => _week(-1)),
                            Expanded(child: Text('${DateFormat('dd MMM').format(_weekStart)} – ${DateFormat('dd MMM yyyy').format(_weekStart.add(const Duration(days: 6)))}',
                                textAlign: TextAlign.center, style: AppUi.title.copyWith(fontSize: 14))),
                            IconButton(icon: const Icon(Icons.chevron_right_rounded), onPressed: () => _week(1)),
                          ]),
                          Row(children: [
                            for (var i = 0; i < 7; i++) Expanded(child: _dayChip(_weekStart.add(Duration(days: i)), days, liveMin: liveToday)),
                          ]),
                        ]),
                      ),
                      // v10.11 (run 1 TK6): a task clock running while not clocked in is called out
                      if (runningNotClocked)
                        const AppInfoBanner(icon: Icons.timer_off_rounded, tone: InfoTone.warning,
                            message: 'A task clock is running, and this phone does not show you clocked in. If that is right, clock in on Home or pause the task.'),
                      if (d?['status'] == 'returned')
                        AppInfoBanner(icon: Icons.undo_rounded, tone: InfoTone.warning, message: 'Sent back by ${d!['returned_by_label'] ?? ''}: ${d['return_note'] ?? ''}'),
                      if (submitted) const AppInfoBanner(icon: Icons.check_circle_rounded, tone: InfoTone.success, message: 'This day is submitted.'),
                      if (entries.isEmpty)
                        AppEmptyState(icon: Icons.schedule_rounded, title: 'Nothing recorded', message: 'Start a task or add other work for ${DateFormat('EEE dd MMM').format(_day)}.')
                      else
                        AppCard(
                          padding: EdgeInsets.zero,
                          child: Column(children: [
                            for (var i = 0; i < entries.length; i++) ...[
                              if (i > 0) const Divider(height: 1),
                              _entry(entries[i], canEdit: !submitted),
                            ],
                          ]),
                        ),
                    ],
    );
  }

  /// [liveMin] run 2 retest (F72): the running task's minutes, added to today's chip.
  Widget _dayChip(DateTime day, List<Map<String, dynamic>> days, {int liveMin = 0}) {
    final key = WfTasks.day(day);
    final x = days.where((d) => d['work_date'] == key).firstOrNull;
    final sel = key == _dayKey;
    final future = day.isAfter(_today);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: future ? null : () => setState(() => _day = day),
      child: Container(
        margin: const EdgeInsets.all(2),
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(gradient: sel ? AppColors.primaryButtonGradient : null, borderRadius: BorderRadius.circular(16)),
        child: Column(children: [
          Text(DateFormat('E').format(day), style: AppUi.caption.copyWith(fontSize: 11, color: sel ? Colors.white70 : null)),
          Text('${day.day}', style: TextStyle(fontWeight: FontWeight.w800, color: sel ? Colors.white : future ? AppColors.textMuted : AppColors.textPrimary)),
          Text(x == null && (key != WfTasks.day(_today) || liveMin == 0) ? '' : hm((int.tryParse('${x?['minutes'] ?? 0}') ?? 0) + (key == WfTasks.day(_today) ? liveMin : 0)), style: TextStyle(fontSize: 10.5, color: sel ? Colors.white70 : AppColors.textSecondary)),
          Icon(
            x?['status'] == 'submitted' ? Icons.check_circle_rounded : x?['status'] == 'returned' ? Icons.undo_rounded : Icons.circle_outlined,
            size: 12,
            color: x?['status'] == 'submitted' ? AppColors.success : x?['status'] == 'returned' ? AppColors.warning : AppColors.border,
          ),
        ]),
      ),
    );
  }

  Widget _entry(Map<String, dynamic> e, {required bool canEdit}) {
    final running = e['running'] == true;
    final auto = e['source'] == 'auto';
    final from = DateTime.tryParse('${e['started_at'] ?? ''}')?.toLocal();
    final to = DateTime.tryParse('${e['ended_at'] ?? ''}')?.toLocal();
    final span = from == null ? '' : '${AppDateFmt.time(from)} – ${running ? 'now' : to == null ? '' : AppDateFmt.time(to)}';
    return ListTile(
      leading: Icon(e['kind'] == 'task' ? Icons.task_alt_rounded : Icons.work_outline_rounded, color: running ? AppColors.success : AppColors.tealLight),
      title: Text(e['task_code'] != null ? '${e['task_code']} · ${e['task_title']}' : kWorkKinds['${e['kind']}'] ?? '${e['kind']}',
          maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text([
        if (auto) 'Automatic' else 'Added by you',
        if (span.isNotEmpty) span,
        if ((e['note'] ?? '').toString().isNotEmpty) '${e['note']}',
      ].join(' · '), style: AppUi.caption),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(hm(e['minutes']), style: TextStyle(fontWeight: FontWeight.w800, color: running ? AppColors.success : AppColors.textPrimary)),
        if (canEdit && !running)
          IconButton(
            icon: Icon(Icons.delete_outline_rounded, color: AppColors.error, size: 20),
            tooltip: 'Remove',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: _busy ? null : () => _confirmRemove(e),   // v10.11 (run 1 TK18): ask first
          ),
      ]),
    );
  }

  Future<void> _confirmRemove(Map<String, dynamic> e) async {
    final what = e['task_code'] != null ? '${e['task_code']}' : kWorkKinds['${e['kind']}'] ?? '${e['kind']}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this entry?'),
        content: Text('$what · ${hm(e['minutes'])} will be taken off ${DateFormat('EEE dd MMM').format(_day)}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(() => WfTasks.removeWork('${e['id']}'), 'Entry removed');
  }

  Future<void> _addWork() async {
    if (!_addGuard.enter()) return;   // Phase 1 (17 Oct audit): a second tap opened a second sheet
    try {
      await _addWorkGuarded();
    } finally {
      _addGuard.exit();
    }
  }

  Future<void> _addWorkGuarded() async {
    List<Map<String, dynamic>> tasks = const [];
    var tasksFailed = false;
    try {
      // v10.5 (audit MEDIUM): time goes on MY assignment of a group task (the group has no
      // assignees), and only open tasks can be picked
      // Phase 1 (17 Oct audit): the lookup can take up to 30 s — a wait popup shows it.
      final all = await WfWait.run(context, () => WfTasks.list(mine: true), what: WfWait.fetching);
      tasks = [
        for (final t in all)
          if (!const {'done', 'cancelled'}.contains('${(t['my_assignment'] is Map ? t['my_assignment']['status'] : null) ?? t['status']}'))
            t['is_group'] == true && t['my_assignment'] is Map
                ? {...t, 'id': (t['my_assignment'] as Map)['id'], 'code': (t['my_assignment'] as Map)['code'] ?? t['code']}
                : t,
      ];
    } catch (_) {
      tasksFailed = true;   // Audit (15 Oct): said in the sheet, not swallowed
    }
    if (!mounted) return;
    var kind = 'meeting';
    String? taskId;
    var hours = 0, minutes = 30;
    String? problem;   // v10.11 (run 1 TK5): shown in the sheet instead of a silent no-op
    final note = TextEditingController();
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Add work · ${DateFormat('EEE dd MMM').format(_day)}', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 4, children: [
              for (final k in kWorkKinds.entries)
                ChoiceChip(label: Text(k.value), selected: kind == k.key, selectedColor: AppColors.tealDarkLt, labelStyle: TextStyle(fontWeight: FontWeight.w600, color: AppColors.mintText), onSelected: (_) => set(() { kind = k.key; problem = null; })),
            ]),
            if (kind == 'task')
              DropdownButtonFormField<String>(
                value: taskId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Task *'),
                items: [for (final t in tasks) DropdownMenuItem(value: '${t['id']}', child: Text('${t['code']} · ${t['title']}', overflow: TextOverflow.ellipsis))],
                onChanged: (v) => set(() {
                  taskId = v;
                  problem = null;
                }),
              ),
            if (kind == 'task' && tasksFailed) loadFailedNote('your tasks'),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  value: hours, decoration: const InputDecoration(labelText: 'Hours'),
                  items: [for (var h = 0; h <= 12; h++) DropdownMenuItem(value: h, child: Text('$h'))],
                  onChanged: (v) => set(() { hours = v ?? 0; problem = null; }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<int>(
                  value: minutes, decoration: const InputDecoration(labelText: 'Minutes'),
                  items: [for (var m = 0; m < 60; m += 5) DropdownMenuItem(value: m, child: Text('$m'))],
                  onChanged: (v) => set(() { minutes = v ?? 0; problem = null; }),
                ),
              ),
            ]),
            TextField(
              controller: note,
              maxLength: 500,
              onChanged: (_) {
                if (problem != null) set(() => problem = null);
              },
              decoration: InputDecoration(
                labelText: kind == 'task' ? 'Note (optional)' : 'What did you do? *',
                errorText: problem != null && kind != 'task' && note.text.trim().isEmpty ? problem : null,
              ),
            ),
            if (problem != null && !(kind != 'task' && note.text.trim().isEmpty))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(problem!, style: TextStyle(color: AppColors.error, fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
            const SizedBox(height: 8),
            AppButton(label: 'Add', icon: Icons.check_rounded, onPressed: () {
              final err = addWorkError(kind: kind, taskId: taskId, minutes: hours * 60 + minutes, note: note.text);
              if (err != null) {
                set(() => problem = err);
                return;
              }
              closeOwnRoute(ctx, true);   // Phase 1 (17 Oct audit): a double tap never pops the screen too
            }),
          ]),
        ),
      ),
    );
    // v10.10 (audit M15): read the note, then dispose the per-call controller
    // once the sheet has closed (delayed past its exit animation).
    final noteText = note.text.trim();
    Future.delayed(const Duration(milliseconds: 500), note.dispose);
    if (ok != true || !mounted) return;  // v10.10 (audit M13)
    // Phase 1 (17 Oct audit): one clientRef per entry; a retry of the same entry sends it again.
    final pickedTask = kind == 'task' ? taskId : null;
    final mins = hours * 60 + minutes;
    final key = '${WfTasks.day(_day)}|$kind|$pickedTask|$mins|$noteText';
    final ref = key == _addRetryKey && _addRetryRef != null ? _addRetryRef! : WfApi.newRef();
    _addRetryKey = key;
    _addRetryRef = ref;
    await _run(() async {
      await WfTasks.addWork(date: _day, kind: kind, taskId: pickedTask, minutes: mins,
          note: noteText.isEmpty ? null : noteText, clientRef: ref);
      _addRetryKey = null;
      _addRetryRef = null;
    }, 'Work added');
  }
}

