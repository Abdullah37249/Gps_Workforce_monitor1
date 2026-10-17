// ═══════════════════════════════════════════════════════════════════════════
// task_screen.dart — Tasks (v8, Task Manager on our server, D-90)
//
//   Replaces the old task screens (taskmanager… on the old server).
//   GET /tasks/summary · GET /tasks (Open / Overdue / Today / Done, My tasks)
//   → task detail, New task, Timesheet, Chats.
// ═══════════════════════════════════════════════════════════════════════════
import '../Services/wf_refresh.dart';
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../Services/wf_tasks.dart';
import '../ui/app_ui.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'HomeScreenComponents/sidebar_drawer.dart';
import 'notifications_inbox_screen.dart' show NotificationBell;
import 'SelfService/self_service_ui.dart';
import 'Tasks/task_detail_screen.dart';
import 'Tasks/task_form_screen.dart';
import 'Tasks/task_widgets.dart';
import 'Tasks/timesheet_screen.dart';
import 'Tasks/chats_screen.dart';
import 'Tasks/task_search_screen.dart';
import 'Tasks/task_performance_screen.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

/// Open / overdue / due-today counts of the rows the Current list shows (pure).
///
/// v10.10 (run 1, TK9): the tiles came from /tasks/summary, which counts a different set (only
/// your own assignments, e.g. not a group task whose your part is done), so "Open 0 / Overdue 0"
/// sat over an overdue task in the list. Counted from the same rows and filters as the list,
/// they always agree with it.
({int open, int overdue, int dueToday}) taskTiles(Iterable<Map<String, dynamic>> rows, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = '${n.year.toString().padLeft(4, '0')}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  var open = 0, overdue = 0, dueToday = 0;
  for (final t in rows) {
    final st = '${t['status'] ?? ''}';
    if (st == 'done' || st == 'cancelled') continue;
    open++;
    if (t['overdue'] == true) overdue++;
    if ('${t['due_local'] ?? ''}'.startsWith(today)) dueToday++;
  }
  return (open: open, overdue: overdue, dueToday: dueToday);
}

/// Room under the last task card so the floating "New task" button never covers it (TK19):
/// the button grows with the text size.
double taskFabRoom(double textScale) => 96 + 40 * (textScale < 1 ? 1 : textScale);

class TaskScreen extends StatefulWidget {
  final int currentIndex;
  final int chatBadgeCount;
  final ValueChanged<int> onNavTap;
  /// v9: opened from Search — one project's tasks, or one person's tasks.
  final String? projectId;
  final String? assigneeId;
  final String? filterLabel;

  const TaskScreen({
    super.key,
    this.currentIndex = 3,
    this.chatBadgeCount = 0,
    required this.onNavTap,
    this.projectId,
    this.assigneeId,
    this.filterLabel,
  });

  @override
  State<TaskScreen> createState() => _TaskScreenState();
}

class _TaskScreenState extends State<TaskScreen> with WfRefreshOnChange<TaskScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'tasks'};
  @override
  void onServerChange() => _load();

  // v9.1 (D-92): "Current" = open + finished in the last 30 days (status=board), so a task
  // you just finished stays on screen; "Done" lists every done task; Search finds all.
  static const _tabs = ['Current', 'Overdue', 'Today', 'Done'];
  int _tab = 0;
  bool _mine = false;
  bool _following = false;   // v9: watching=true
  bool _blocked = false;     // v9: blocked=true
  bool _topLevel = false;    // v9: topLevel=true
  bool _doneWeek = false;    // v10.11 (run 1 TK4): Done tab kept to done=week (the "Done this week" tile)
  bool _loading = true;
  Object? _error;
  Map<String, dynamic>? _summary;
  bool _summaryFailed = false;   // Audit (15 Oct): said under the tiles, not a silent "–"
  List<Map<String, dynamic>> _rows = [];
  /// The Current list's rows with the same filters, for the Open / Overdue / Due today tiles.
  List<Map<String, dynamic>>? _boardRows;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _loadSeq = 0;   // v10.5 (audit MEDIUM): a slow answer for an earlier tab never replaces the current one

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (status, due) = switch (_tab) {
        1 => ('open', 'overdue'),
        2 => ('open', 'today'),
        3 => ('done', null),   // done=week added below when _doneWeek
        _ => ('board', null),
      };
      Future<List<Map<String, dynamic>>> list(String status, String? due) => WfTasks.list(status: status, due: due,
          done: status == 'done' && _doneWeek ? 'week' : null, mine: _mine,
          projectId: widget.projectId, watching: _following, blocked: _blocked, topLevel: _topLevel);
      final results = await Future.wait([
        // "Done this week" still comes from the summary; a failure there leaves only that tile empty
        WfTasks.summary().then<Map<String, dynamic>?>((v) => v).catchError((_) => null),
        list(status, due),
        // TK9: the tiles count the Current list's rows (already loaded on the Current tab)
        if (_tab != 0) list('board', null),
      ]);
      if (!mounted || seq != _loadSeq) return;
      // Audit (15 Oct): /tasks has no assignee/person parameter, so this stays a phone filter of the
      // loaded rows — the list says so ("Showing loaded tasks only").
      // v9: a person from Search — the rows the employee may see, kept to that person's tasks
      List<Map<String, dynamic>> keep(List<Map<String, dynamic>> rows) => widget.assigneeId == null
          ? rows
          : rows.where((t) => (t['assignees'] as List? ?? const []).any((a) => '${(a as Map)['id']}' == widget.assigneeId)).toList();
      setState(() {
        _summary = results[0] as Map<String, dynamic>?;
        _summaryFailed = _summary == null;
        _rows = keep(results[1] as List<Map<String, dynamic>>);
        _boardRows = _tab == 0 ? _rows : keep(results[2] as List<Map<String, dynamic>>);
        _loading = false;
      });
      WfTasks.refreshState(force: true);
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _open(Map<String, dynamic> t) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => TaskDetailScreen(id: '${t['id']}')));
    _load();
  }

  Future<void> _new() async {
    final made = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const TaskFormScreen()));
    if (made != true || !mounted) return;
    // v10.10 (run 1, TK15): back on the Current list, so the new task is in sight (it came back
    // to the "Done" list, where a new task never is); filters a new task cannot match go off
    setState(() {
      _tab = 0;
      _blocked = false;
      _following = false;
    });
    _load();
  }

  // One chip style for every toggle filter: mint when on, white when off, same check.
  Widget _chip(String label, bool on, void Function(bool) set) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Semantics(
          button: true,
          selected: on,
          child: GestureDetector(
          onTap: () {
            setState(() => set(!on));
            _load();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            // v10.10 (run 1, G5): grows with the text size (a fixed 32 cut the label at "Larger")
            constraints: const BoxConstraints(minHeight: 32),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            // no `alignment`: inside the Wrap it made every chip as wide as the screen
            decoration: BoxDecoration(
              color: on ? AppColors.tealDarkLt : AppColors.cardBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: on ? AppColors.tealLight.withOpacity(0.35) : AppColors.divider),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (on) ...[Icon(Icons.check_rounded, size: 14, color: AppColors.mintText), const SizedBox(width: 4)],
              Flexible(
                child: Text(label,
                    softWrap: true,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700, color: on ? AppColors.mintText : AppColors.textSecondary)),
              ),
            ]),
          ),
        ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final tiles = Map<String, dynamic>.from((_summary?['tiles'] as Map?) ?? const {});
    final board = _boardRows == null ? null : taskTiles(_boardRows!);
    final disabled = _error is WfApiError && (_error as WfApiError).code == 'MODULE_DISABLED';
    final home = widget.filterLabel == null;
    return BannerScaffold(
      scaffoldKey: _scaffoldKey,
      drawer: home ? const AppDrawer() : null,
      banner: AppBanner(
        eyebrow: 'Task Manager',
        title: widget.filterLabel ?? 'Tasks',
        subtitle: widget.filterLabel == null ? 'Your work, due dates and follow-up' : 'Filtered from Search',
        // v10.10 (run 1, TK14): menu and bell like the other tabs; performance, timesheet and
        // chats moved into a "More" menu so the header has room for them
        leading: home
            ? BannerIconButton(icon: Icons.menu_rounded, tooltip: 'Open menu', onTap: () => _scaffoldKey.currentState?.openDrawer())
            : const BannerBackButton(),
        action: Row(mainAxisSize: MainAxisSize.min, children: [
          if (home) ...[const NotificationBell(), const SizedBox(width: 8)],
          BannerIconButton(icon: Icons.search_rounded, tooltip: 'Search',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TaskSearchScreen()))),
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            tooltip: 'More',
            position: PopupMenuPosition.under,
            onSelected: (v) => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => switch (v) {
                  'performance' => const TaskPerformanceScreen(),
                  'timesheet' => const TimesheetScreen(),
                  _ => const ChatsScreen(standalone: true),
                },
              ),
            ),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'performance', child: ListTile(leading: Icon(Icons.insights_rounded), title: Text('My performance'))),
              PopupMenuItem(value: 'timesheet', child: ListTile(leading: Icon(Icons.schedule_rounded), title: Text('Timesheet'))),
              PopupMenuItem(value: 'chats', child: ListTile(leading: Icon(Icons.forum_rounded), title: Text('Chats'))),
            ],
            // the popup button handles the tap; the frosted button is only its look
            child: const IgnorePointer(child: BannerIconButton(icon: Icons.more_vert_rounded)),
          ),
        ]),
      ),
      onRefresh: _load,
      floatingActionButton: disabled
          ? null
          : FloatingActionButton.extended(
              backgroundColor: AppColors.tealLight,
              foregroundColor: Colors.white,
              onPressed: _new,
              icon: const Icon(Icons.add_task_rounded),
              label: const Text('New task'),
            ),
      bottomNavigationBar: AppBottomNavBar(currentIndex: widget.currentIndex, chatBadgeCount: widget.chatBadgeCount, onTap: widget.onNavTap),
      children: disabled
          ? [const AppEmptyState(icon: Icons.lock_outline_rounded, title: 'Not part of your plan', message: 'Task Manager is not enabled for your company.')]
          : [
              // v10.11 (run 1 TK4): tapping "Done this week" opens the Done list with done=week,
              // the same set the server counts for tiles.done_week
              Stack(children: [
                StatStrip(items: [
                  StatItem('${board?.open ?? '–'}', 'Open'),
                  StatItem('${board?.overdue ?? '–'}', 'Overdue', color: AppColors.error),
                  StatItem('${board?.dueToday ?? '–'}', 'Due today', color: AppColors.warning),
                  StatItem('${tiles['done_week'] ?? '–'}', 'Done this week', color: AppColors.success),
                ]),
                Positioned.fill(
                  child: Row(children: [
                    const Spacer(flex: 3),
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: 'Show tasks done this week',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(AppUi.rCard),
                          onTap: () {
                            setState(() {
                              _tab = 3;
                              _doneWeek = true;
                            });
                            _load();
                          },
                        ),
                      ),
                    ),
                  ]),
                ),
              ]),
              // Audit (15 Oct): offline copy (the summary is read with the list) / summary failure
              OfflineCopyNote(_summary),
              if (_summaryFailed && _error == null) loadFailedNote('"Done this week"'),
              if (widget.assigneeId != null)
                Text('Showing loaded tasks only', style: AppUi.caption),
              AppFilterChips(labels: _tabs, index: _tab, onChanged: (i) {
                setState(() {
                  _tab = i;
                  _doneWeek = false;   // v10.11 (run 1 TK4): a tab tap shows the whole list again
                });
                _load();
              }),
              // v10.10 (run 1, TK2): the chips wrap to a second line instead of "Main tasks only"
              // being cut at the screen edge
              Wrap(runSpacing: 6, children: [
                _chip('Mine', _mine, (v) => _mine = v),
                _chip('Following', _following, (v) => _following = v),
                _chip('Blocked', _blocked, (v) => _blocked = v),
                _chip('Main tasks only', _topLevel, (v) => _topLevel = v),
                if (_tab == 3) _chip('This week', _doneWeek, (v) => _doneWeek = v),   // v10.11 (run 1 TK4)
              ]),
              // Owner (17 Oct): never an error — saved copy (WfApi) or AppNoDataYet. The rows may be for
              // another tab / filter, so they are not kept here.
              if (_error != null)
                _loadProblem(_error!, 'your tasks', _load)
              else if (_loading && _rows.isEmpty)
                const AppLoadingList(count: 4)
              else if (_rows.isEmpty)
                Column(children: [
                  AppEmptyState(
                    icon: Icons.task_alt_rounded,
                    title: _tab == 1 ? 'Nothing overdue' : 'No tasks here',
                    message: _tab == 3 ? 'Finished tasks appear here.' : 'New tasks from your lead appear here. You can also add your own.',
                  ),
                  // Secondary (text) action — the floating "New task" button is the main one.
                  Transform.translate(
                    offset: const Offset(0, -24),
                    child: TextButton.icon(onPressed: _new, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('New task')),
                  ),
                ])
              else
                ..._rows.map((t) => TaskCard(task: t, onTap: () => _open(t))),
              // keeps the last card clear of the floating button (TK19: it grows with the text size)
              SizedBox(height: taskFabRoom(MediaQuery.textScalerOf(context).scale(1))),
            ],
    );
  }
}
