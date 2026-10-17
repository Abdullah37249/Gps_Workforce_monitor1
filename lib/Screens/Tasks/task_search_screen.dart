// ═══════════════════════════════════════════════════════════════════════════
// task_search_screen.dart — Task Manager search (v9, D-91, §19.5)
//
//   GET /tasks/search/all?q= (2+ characters): tasks, projects, comments, files,
//   people — only what the employee may see. Task → the task; comment / file →
//   the task on its Comments tab; project → that project's tasks; person →
//   that person's tasks.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import '../task_screen.dart';
import 'task_detail_screen.dart';
import 'task_widgets.dart';

class TaskSearchScreen extends StatefulWidget {
  const TaskSearchScreen({super.key});

  @override
  State<TaskSearchScreen> createState() => _TaskSearchScreenState();
}

class _TaskSearchScreenState extends State<TaskSearchScreen> {
  final _q = TextEditingController();
  Timer? _debounce;
  Map<String, dynamic>? _r;
  bool _loading = false;
  Object? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _changed(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _search(v.trim()));
  }

  Future<void> _search(String q) async {
    if (q.length < 2) {
      setState(() { _r = null; _error = null; _loading = false; });   // v10.5: never a spinner left on
      return;
    }
    setState(() => _loading = true);
    try {
      final r = await WfTasks.search(q);
      if (!mounted) return;
      // v10.5 (audit MEDIUM): an answer for an older text is dropped, but the spinner always stops
      setState(() {
        if (_q.text.trim() == q) { _r = r; _error = null; }
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _error = e; _loading = false; });
    }
  }

  void _task(String id, {int tab = 0}) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => TaskDetailScreen(id: id, initialTab: tab)));

  void _filtered({String? projectId, String? assigneeId, required String label}) => Navigator.push(context, MaterialPageRoute(
      builder: (_) => TaskScreen(onNavTap: (_) => Navigator.pop(context), projectId: projectId, assigneeId: assigneeId, filterLabel: label)));

  Widget _group(String title, List<Map<String, dynamic>> rows, Widget Function(Map<String, dynamic>) tile) => rows.isEmpty
      ? const SizedBox.shrink()
      : SectionCard(title: '$title (${rows.length})', children: [for (final r in rows) tile(r)]);

  @override
  Widget build(BuildContext context) {
    final r = _r;
    List<Map<String, dynamic>> g(String k) => r == null ? const [] : WfTasks.rows(r, k);
    final empty = r != null && ['tasks', 'projects', 'comments', 'files', 'people'].every((k) => g(k).isEmpty);
    return BannerScaffold(
      banner: const AppBanner(eyebrow: 'Task Manager', title: 'Search', subtitle: 'Tasks, projects, comments, files and people', leading: BannerBackButton()),
      children: [
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: TextField(
            controller: _q,
            autofocus: true,
            onChanged: _changed,
            onSubmitted: (v) => _search(v.trim()),
            decoration: const InputDecoration(border: InputBorder.none, icon: Icon(Icons.search_rounded), hintText: 'Type at least 2 letters'),
          ),
        ),
        if (_loading) LinearProgressIndicator(color: AppColors.tealLight),
        // Owner (17 Oct): never an error — earlier results stay; nothing to show yet: AppNoDataYet
        if (_error != null && r == null) AppNoDataYet(what: 'search results', onRefresh: () => _search(_q.text.trim())),
        if (empty) const AppEmptyState(icon: Icons.search_off_rounded, title: 'Nothing found', message: 'Try other words.'),
        _group('Tasks', g('tasks'), (t) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.task_alt_rounded, color: priorityColor('${t['priority']}')),
              title: Text('${t['code']} · ${t['title']}', maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text([kTaskStatus['${t['status']}'] ?? '${t['status']}', if (t['archived'] == true) 'archived'].join(' · '), style: AppUi.caption),
              onTap: () => _task('${t['id']}'),
            )),
        _group('Projects', g('projects'), (p) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.folder_rounded, color: AppColors.tealLight),
              title: Text('${p['code']} · ${p['name']}'),
              subtitle: Text('${p['progress'] ?? 0}% done', style: AppUi.caption),
              onTap: () => _filtered(projectId: '${p['id']}', label: '${p['code']} · ${p['name']}'),
            )),
        _group('Comments', g('comments'), (c) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.comment_rounded, color: AppColors.tealLight),
              title: Text('${c['task_code']} · ${c['task_title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${c['author_label']}: ${c['body'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption),
              onTap: () => _task('${c['task_id']}', tab: 1),
            )),
        _group('Files', g('files'), (f) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.insert_drive_file_rounded, color: AppColors.tealLight),
              title: Text('${f['file_name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${f['task_code']} · ${f['task_title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.caption),
              onTap: () => _task('${f['task_id']}', tab: f['source'] == 'comment' ? 1 : 0),
            )),
        _group('People', g('people'), (p) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: AppAvatar(name: '${p['full_name']}', size: 34),
              title: Text('${p['full_name']}'),
              subtitle: Text(tidyPlurals('${p['code']}${p['department_name'] != null ? ' · ${p['department_name']}' : ''} · ${p['open_tasks'] ?? 0} open task(s)'), style: AppUi.caption),
              onTap: () => _filtered(assigneeId: '${p['id']}', label: '${p['full_name']}'),
            )),
      ],
    );
  }
}
