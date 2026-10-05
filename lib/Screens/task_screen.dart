// ═══════════════════════════════════════════════════════════════════════════
// task_screen.dart — Tasks (v8, Task Manager on our server, D-90)
//
//   Replaces the old task screens (taskmanager… on the old server).
//   GET /tasks/summary · GET /tasks (Open / Overdue / Today / Done, My tasks)
//   → task detail, New task, Timesheet, Chats.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../Services/wf_tasks.dart';
import '../ui/app_ui.dart';
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'SelfService/self_service_ui.dart';
import 'Tasks/task_detail_screen.dart';
import 'Tasks/task_form_screen.dart';
import 'Tasks/task_widgets.dart';
import 'Tasks/timesheet_screen.dart';
import 'Tasks/chats_screen.dart';
import 'Tasks/task_search_screen.dart';
import 'Tasks/task_performance_screen.dart';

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

class _TaskScreenState extends State<TaskScreen> {
  // v9.1 (D-92): "Current" = open + finished in the last 30 days (status=board), so a task
  // you just finished stays on screen; "Done" lists every done task; Search finds all.
  static const _tabs = ['Current', 'Overdue', 'Today', 'Done'];
  int _tab = 0;
  bool _mine = false;
  bool _following = false;   // v9: watching=true
  bool _blocked = false;     // v9: blocked=true
  bool _topLevel = false;    // v9: topLevel=true
  bool _loading = true;
  Object? _error;
  Map<String, dynamic>? _summary;
  List<Map<String, dynamic>> _rows = [];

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
        3 => ('done', null),
        _ => ('board', null),
      };
      final results = await Future.wait([WfTasks.summary(), WfTasks.list(status: status, due: due, mine: _mine, projectId: widget.projectId,
          watching: _following, blocked: _blocked, topLevel: _topLevel)]);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _summary = results[0] as Map<String, dynamic>;
        var rows = results[1] as List<Map<String, dynamic>>;
        // v9: a person from Search — the rows the employee may see, kept to that person's tasks
        if (widget.assigneeId != null) {
          rows = rows.where((t) => (t['assignees'] as List? ?? const []).any((a) => '${(a as Map)['id']}' == widget.assigneeId)).toList();
        }
        _rows = rows;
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
    if (made == true) _load();
  }

  // One chip style for every toggle filter: mint when on, white when off, same check.
  Widget _chip(String label, bool on, void Function(bool) set) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: GestureDetector(
          onTap: () {
            setState(() => set(!on));
            _load();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? AppColors.tealDarkLt : AppColors.cardBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: on ? AppColors.tealLight.withOpacity(0.35) : AppColors.divider),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (on) ...[Icon(Icons.check_rounded, size: 14, color: AppColors.mintText), const SizedBox(width: 4)],
              Text(label,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: on ? AppColors.mintText : AppColors.textSecondary)),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final tiles = Map<String, dynamic>.from((_summary?['tiles'] as Map?) ?? const {});
    final disabled = _error is WfApiError && (_error as WfApiError).code == 'MODULE_DISABLED';
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Task Manager',
        title: widget.filterLabel ?? 'Tasks',
        subtitle: widget.filterLabel == null ? 'Your work, due dates and follow-up' : 'Filtered from Search',
        leading: widget.filterLabel == null ? null : const BannerBackButton(),
        action: Row(mainAxisSize: MainAxisSize.min, children: [
          BannerIconButton(icon: Icons.insights_rounded, tooltip: 'My performance',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TaskPerformanceScreen()))),
          const SizedBox(width: 8),
          BannerIconButton(icon: Icons.search_rounded, tooltip: 'Search',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TaskSearchScreen()))),
          const SizedBox(width: 8),
          BannerIconButton(icon: Icons.schedule_rounded, tooltip: 'Timesheet',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TimesheetScreen()))),
          const SizedBox(width: 8),
          BannerIconButton(icon: Icons.forum_rounded, tooltip: 'Chats',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ChatsScreen(standalone: true)))),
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
              StatStrip(items: [
                StatItem('${tiles['open'] ?? '–'}', 'Open'),
                StatItem('${tiles['overdue'] ?? '–'}', 'Overdue', color: AppColors.error),
                StatItem('${tiles['due_today'] ?? '–'}', 'Due today', color: AppColors.warning),
                StatItem('${tiles['done_week'] ?? '–'}', 'Done this week', color: AppColors.success),
              ]),
              AppFilterChips(labels: _tabs, index: _tab, onChanged: (i) {
                setState(() => _tab = i);
                _load();
              }),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  _chip('Mine', _mine, (v) => _mine = v),
                  _chip('Following', _following, (v) => _following = v),
                  _chip('Blocked', _blocked, (v) => _blocked = v),
                  _chip('Main tasks only', _topLevel, (v) => _topLevel = v),
                ]),
              ),
              if (_error != null)
                AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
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
              const SizedBox(height: 110), // keeps the last card clear of the floating button
            ],
    );
  }
}
