// ═══════════════════════════════════════════════════════════════════════════
// task_detail_screen.dart — one task (v8, D-90)
//
//   Status buttons (start · hold · resume · done · cancel · reopen), proof photo
//   at the place when the task needs it (POST /files kind task_proof + GPS),
//   timer, checklist, files, "post an update", and the task's chat.
// ═══════════════════════════════════════════════════════════════════════════
import '../../Services/wf_refresh.dart';
import 'dart:async';
import 'dart:io';

import '../../Services/wf_location_settings.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:open_file/open_file.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_open_temp.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'chat_thread_screen.dart';
import 'task_widgets.dart';
import 'task_comments_tab.dart';
import 'task_custom_fields.dart';
import 'task_form_screen.dart';

class TaskDetailScreen extends StatefulWidget {
  final String id;
  /// v9: 0 = Details, 1 = Comments, 2 = Activity (inbox comment / mention notices open Comments).
  final int initialTab;
  /// v9.2: an assignment opened from the inbox goes straight to its group.
  final bool openGroup;
  const TaskDetailScreen({super.key, required this.id, this.initialTab = 0, this.openGroup = false});

  /// 26 Oct (stale-data audit): sign-out / wipe — the copies kept for a quick reopen go, so the
  /// next person signed in never sees the last one's tasks.
  static void clearCache() => _TaskDetailScreenState._cache.clear();

  @override
  State<TaskDetailScreen> createState() => _TaskDetailScreenState();
}

class _TaskDetailScreenState extends State<TaskDetailScreen> with WfRefreshOnChange<TaskDetailScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'tasks'};
  @override
  void onServerChange() => _load();

  Map<String, dynamic>? _t;
  Object? _error;
  bool _busy = false;
  bool _running = false;
  // v9 (D-91)
  late int _tab = widget.initialTab;
  List<Map<String, dynamic>> _fields = [];
  List<Map<String, dynamic>> _people = [];
  List<Map<String, dynamic>> _reminders = [];
  int? _groupSize;
  Map<String, dynamic>? _mine;   // v9.2: my own assignment when this is a group (D-92)
  bool _redirected = false;   // v9.1: people in the group this assignment belongs to (null = the group is not visible to me)
  // v10.11 (run 1, TK17): the task opens at once from the last copy seen in this session, and the
  // optional parts (fields, people, reminders, my part, group, clock) load beside it in the background.
  static final Map<String, Map<String, dynamic>> _cache = {};
  bool _fresh = false;     // the task itself came from the server on this visit
  List<String> _extrasFailed = const [];   // Audit (15 Oct): optional sections that did not load
  bool _extras = false;    // my part / clock / fields loaded (a group's buttons wait for my part)
  int _loadGen = 0;        // a newer load wins over an older one still running
  bool _asking = false;    // v10.11 (run 1, G4): one note dialog at a time
  bool _loading = false;
  // Phase 1 (17 Oct audit): one tap-started flow at a time (clock, reminder, file, checklist item,
  // update) — taken on entry, before the first await or dialog.
  final _flow = WfBusyGuard();

  @override
  void initState() {
    super.initState();
    _t = _cache[widget.id];
    _load();
  }

  static const _errorText = {
    'BLOCKED': 'This task waits for other tasks.',
    'OPEN_SUBTASKS': 'Finish the subtasks first.',
    'TASK_ARCHIVED': 'This task is archived and cannot change.',
    'GROUP_STATUS_AUTO': 'A group task follows its people\'s assignments.',
  };

  /// v9: the three task rules get a clear title before the server's message.
  void _showTaskError(Object e) {
    if (e is WfApiError && _errorText.containsKey(e.code)) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [_popIcon(Icons.block_rounded, AppColors.error), Text(_errorText[e.code]!)]),
          content: Text(errorText(e)),   // owner (19 Oct, errors): mapper words only
          actions: [FilledButton(style: _popPrimary, onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
      return;
    }
    showError(context, e);
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    _loading = true;   // shown with the next frame (called from initState too, where setState is not allowed)
    final Map<String, dynamic> t;
    try {
      t = await WfTasks.get(widget.id);
    } catch (e) {
      // Owner (17 Oct): never an error — a copy already on screen is kept quietly; otherwise AppNoDataYet
      if (!mounted || gen != _loadGen) return;
      _loading = false;
      if (_t != null) {
        setState(() {});
      } else {
        setState(() => _error = e);
      }
      return;
    }
    if (!mounted || gen != _loadGen) return;
    // v9.2: the inbox opens the group of an assignment
    if (widget.openGroup && !_redirected && t['parent_is_group'] == true && t['parent_id'] != null) {
      _redirected = true;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => TaskDetailScreen(id: '${t['parent_id']}', initialTab: widget.initialTab)));
      return;
    }
    _cache[widget.id] = t;
    setState(() {
      _t = t;
      _fresh = true;
      _error = null;
    });
    // v9: field names, people for person fields, my reminders, my part of a group, the group's size and
    // the clock — each optional (a failure leaves its section empty), all at the same time.
    Future<T?> opt<T>(Future<T> f) => f.then<T?>((v) => v).catchError((Object _) => null);
    final mineRow = t['is_group'] == true && t['my_assignment'] is Map ? Map<String, dynamic>.from(t['my_assignment'] as Map) : null;
    final now = DateTime.now();
    final r = await Future.wait<Object?>([
      opt(WfTasks.fields(projectId: t['project_id']?.toString())),
      opt(WfTasks.options()),
      opt(WfTasks.reminders(widget.id)),
      mineRow == null ? Future<Object?>.value(null) : opt(WfTasks.get('${mineRow['id']}')),
      t['parent_is_group'] == true && t['parent_id'] != null ? opt(WfTasks.get('${t['parent_id']}')) : Future<Object?>.value(null),
      opt(WfTasks.timesheet(now, now)),
    ]);
    if (!mounted || gen != _loadGen) return;
    final mine = mineRow == null ? null : (r[3] as Map<String, dynamic>?) ?? mineRow;
    final s = r[5] as Map<String, dynamic>?;
    setState(() {
      _extrasFailed = [if (r[0] == null) 'extra fields', if (r[1] == null) 'people', if (r[2] == null) 'reminders', if (r[5] == null) 'the task clock'];
      _fields = (r[0] as List<Map<String, dynamic>>?) ?? [];
      _people = r[1] == null ? [] : WfTasks.rows(r[1] as Map<String, dynamic>, 'people');
      _reminders = (r[2] as List<Map<String, dynamic>>?) ?? [];
      _mine = mine;
      _groupSize = r[4] == null ? null : int.tryParse('${(r[4] as Map)['subtask_total'] ?? ''}');
      // v10.5 (audit MEDIUM): for a group task the clock runs on MY assignment
      _running = s != null && s['running'] is Map && '${(s['running'] as Map)['task_id']}' == '${mine?['id'] ?? widget.id}';
      _extras = true;
      _loading = false;
    });
  }

  /// v10.11 (run 1, G4): the note / reason dialog of a status change. It is not closed by a tap
  /// outside it, so the 2nd tap of a double tap on Done (or Hold, Cancel, Reopen) cannot dismiss it.
  /// null = cancelled.
  Future<String?> _askNote({required String title, String? message, required String okLabel, bool required = true}) async {
    final c = TextEditingController();
    String? problem;
    final out = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(title),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (message != null) ...[Text(message, style: AppUi.caption), const SizedBox(height: 8)],
            TextField(
              controller: c, autofocus: true, maxLines: 3, minLines: 1,
              onChanged: (_) {
                if (problem != null) set(() => problem = null);
              },
              decoration: InputDecoration(hintText: required ? 'Reason' : 'Note (optional)', errorText: problem),
            ),
          ]),
          actions: [
            TextButton(style: _popCancel, onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: _popPrimary,
              onPressed: () {
                if (required && c.text.trim().length < 2) {
                  set(() => problem = 'Write at least 2 characters.');
                  return;
                }
                Navigator.pop(ctx, c.text.trim());
              },
              child: Text(okLabel),
            ),
          ],
        ),
      ),
    );
    Future.delayed(const Duration(milliseconds: 500), c.dispose);   // after the dialog's exit animation
    return out;
  }

  Future<void> _run(Future<void> Function() fn, [String? done]) async {
    // v10.12 (P1 feedback): every task action is online-only — busy guard first, then the gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      await fn();
      if (done != null && mounted) showDone(context, done);
      await _load();
    } catch (e) {
      if (mounted) _showTaskError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Phase 1 (17 Oct audit): text the person typed is never dropped because another action was
  /// still running — wait for it (requests have their own time limits) before [_run].
  Future<bool> _whenIdle() async {
    final until = DateTime.now().add(const Duration(seconds: 60));
    while (_busy && mounted && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (!mounted) return false;
    if (_busy) {
      showError(context, const WfApiError(409, 'BUSY', 'Another action is still running. Try again in a moment.'));
      return false;
    }
    return true;
  }

  /// Phase 1 (17 Oct audit): asks for a text, then runs [fn] with it — one dialog per tap.
  Future<void> _askThenRun(String title, Future<void> Function(String text) fn, [String? done]) async {
    if (!_flow.enter()) return;
    try {
      final text = await askText(context, title: title);
      if (!mounted) return;  // v10.10 (audit M13)
      if (text == null || text.trim().isEmpty) return;
      if (!await _whenIdle()) return;
      await _run(() => fn(text.trim()), done);
    } finally {
      _flow.exit();
    }
  }

  /// v10.11 (run 1 TK6): starting a task clock while not clocked in asks first —
  /// the time would be recorded on the task but the day has no attendance.
  Future<bool> _okToStartClock() async {
    var clockedIn = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      clockedIn = prefs.getBool('isClockedIn') ?? false;
    } catch (_) {}
    if (clockedIn || !mounted) return mounted;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,   // v10.11 (run 1, G4): a double tap's 2nd tap must not answer
      builder: (ctx) => AlertDialog(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
            children: [_popIcon(Icons.timer_off_rounded, AppColors.warning), const Text('You are not clocked in')]),
        content: const Text('Time on this task will be recorded, but your attendance shows no work today. Clock in on Home first, or start anyway.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(style: _popPrimary, onPressed: () => Navigator.pop(ctx, true), child: const Text('Start anyway')),
        ],
      ),
    );
    return ok == true && mounted;
  }

  Future<void> _toggleClock() async {
    if (_busy || !_flow.enter()) return;   // Phase 1 (17 Oct audit): guard on entry, not after the questions
    try {
      if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): before the question
      if (!_running && !await _okToStartClock()) return;
      await _run(() => WfTasks.timer('${_mine?['id'] ?? widget.id}', !_running), _running ? 'Clock paused' : 'Clock started');
    } finally {
      _flow.exit();
    }
  }

  /// [target]: the task the action is for (default this one; on a group: my assignment).
  Future<void> _move(String action, {Map<String, dynamic>? target}) async {
    final t = target ?? _t!;
    final targetId = '${t['id'] ?? widget.id}';
    if (_busy || _asking) return;
    String? note;
    _asking = true;
    try {
      if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): before the questions
      if ((action == 'start' || action == 'resume') && !await _okToStartClock()) return;
      if (!mounted) return;
      if (action == 'hold' || action == 'cancel' || action == 'reopen') {
        note = await _askNote(
          title: switch (action) { 'hold' => 'Why on hold?', 'cancel' => 'Why cancel?', _ => 'Why reopen?' },
          okLabel: switch (action) { 'hold' => 'Put on hold', 'cancel' => 'Cancel task', _ => 'Reopen' },
        );
        if (note == null) return;
      }
      if (action == 'done') {
        // v10.11 (run 1, G4): Done asks first ("Mark ... done?") with an optional completion note
        note = await _askNote(
          title: 'Mark this task done?',
          message: t['require_proof'] == true ? 'Next, take the proof photo at the place.' : null,
          okLabel: 'Mark done',
          required: false,
        );
        if (note == null) return;
      }
    } finally {
      _asking = false;
    }
    if (!mounted) return;
    await _run(() async {
      String? proofId;
      double? lat, lng;
      if (action == 'done' && t['require_proof'] == true) {
        final shot = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 70, maxWidth: 1600);
        if (shot == null) throw const WfApiError(400, 'PROOF', 'Take the proof photo at the place to finish this task.');
        // Phase 1 (17 Oct audit): a time limit — without one a fix that never came kept every button disabled.
        final Position pos;
        try {
          pos = await Geolocator.getCurrentPosition(
              locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 20)));
        } on TimeoutException {
          throw const WfApiError(408, 'LOCATION', 'Could not get your position. Try again in the open.');
        }
        lat = pos.latitude;
        lng = pos.longitude;
        proofId = await WfSelf.uploadDocument(await shot.readAsBytes(), kind: 'task_proof', fileName: 'proof.jpg');
      }
      await WfTasks.move(targetId, action, note: note?.isEmpty == true ? null : note, proofFileId: proofId, lat: lat, lng: lng);
    }, switch (action) { 'start' => 'Started — the clock is running', 'done' => 'Task done', 'hold' => 'On hold', 'cancel' => 'Task cancelled', _ => 'Saved' });
  }

  Future<void> _attach() async {
    if (_busy || !_flow.enter()) return;   // Phase 1 (17 Oct audit): one picker at a time
    try {
      final FilePickerResult? r;
      try {
        r = await FilePicker.platform.pickFiles(withData: true);
      } on PlatformException catch (e) {
        if (e.code == 'already_active') return;   // a picker is already open
        if (mounted) showError(context, const WfApiError(400, 'FILE', 'Could not open the file picker. Try again.'));
        return;
      }
      final f = r?.files.single;
      if (f?.bytes == null || !mounted) return;  // v10.10 (audit M13)
      await _run(() => WfTasks.attach(widget.id, f!.bytes!, f.name), 'File added');
    } finally {
      _flow.exit();
    }
  }

  Future<void> _openFile(Map<String, dynamic> f) async {
    await _run(() async {
      final (bytes, _) = await WfTasks.file(widget.id, '${f['id']}');
      // Audit 23 Oct (F4-04): one pruned temp subfolder
      final path = (await WfOpenTemp.fileFor(WfTasks.safeFileName(f['file_name']))).path;   // Phase 0 (audit M4)
      await File(path).writeAsBytes(bytes);
      await OpenFile.open(path);
    });
  }

  void _chat() {
    final t = _t!;
    if (t['chat_id'] == null) return;
    final group = t['is_group'] == true || t['parent_is_group'] == true;
    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatThreadScreen(chatId: '${t['chat_id']}', title: '${t['title']}',
        code: group && t['parent_code'] != null ? '${t['parent_code']}' : '${t['code']}', group: group,
        // v10.11 (run 1 TK8): opened from the task — "Open task" just goes back here
        taskId: widget.id, fromTask: true)));
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    return BannerScaffold(
      banner: AppBanner(
        // v10.11 (run 1, TK17): the banner has one line; the full title is shown (wrapped) in the first card
        eyebrow: 'Task',
        title: t == null ? 'Task' : '${t['code'] ?? 'Task'}',
        subtitle: t == null ? null : 'Due ${dueText(t['due_local'])}',
        leading: const BannerBackButton(),
        action: t == null ? null : Row(mainAxisSize: MainAxisSize.min, children: [
          BannerIconButton(
            icon: t['watching'] == true ? Icons.visibility_rounded : Icons.visibility_outlined,
            tooltip: t['watching'] == true ? 'Unfollow' : 'Follow',
            onTap: () => _run(() => WfTasks.watch(widget.id, t['watching'] != true), t['watching'] == true ? 'You no longer follow this task' : 'You follow this task'),
          ),
          if (t['chat_id'] != null) ...[const SizedBox(width: 8), BannerIconButton(icon: Icons.forum_rounded, tooltip: 'Chat', onTap: _chat)],
        ]),
      ),
      onRefresh: _tab == 0 ? _load : null,
      // the buttons wait for the server's copy (a cached copy may be out of date), and a group's for my part
      bottomBar: t == null || _tab != 0 || !_fresh || (t['is_group'] == true && !_extras) ? null : _actions(t),
      // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet (a refusal such as "not found" is explained neutrally)
      body: _error != null
          ? ListView(children: [
              _error is WfApiError && !isPassingProblem(_error!)
                  ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(_error!))
                  : AppNoDataYet(what: 'this task', onRefresh: _load),
            ])
          : t == null
              ? ListView(children: const [AppLoadingList(count: 3)])
              : Column(children: [
                  if (_loading) const LinearProgressIndicator(minHeight: 2),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: AppTabs(labels: const ['Details', 'Comments', 'Activity'],
                        icons: const [Icons.info_outline_rounded, Icons.comment_rounded, Icons.history_rounded],
                        index: _tab, onChanged: (i) => setState(() => _tab = i)),
                  ),
                  Expanded(
                    child: switch (_tab) {
                      // v10.11 (run 1 TK8): the Comments tab links to the task chat
                      1 => TaskCommentsTab(taskId: widget.id, people: _people, onOpenChat: t['chat_id'] != null ? _chat : null),
                      2 => TaskActivityTab(taskId: widget.id),
                      _ => RefreshIndicator(
                          color: AppColors.tealLight,
                          onRefresh: _load,
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                            children: [for (final w in _body(t)) Padding(padding: const EdgeInsets.only(bottom: 12), child: w)],
                          ),
                        ),
                    },
                  ),
                ]),
    );
  }

  List<Widget> _body(Map<String, dynamic> t) {
    final checklist = WfTasks.rows(t, 'checklist');
    final files = WfTasks.rows(t, 'files');
    final people = (t['assignees'] as List? ?? const []).map((a) => '${(a as Map)['name']}').join(', ');
    return [
      if (OfflineCopyNote.isOffline(t)) OfflineCopyNote(t),
      if (_extrasFailed.isNotEmpty) loadFailedNote(_extrasFailed.join(', ')),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${t['title'] ?? ''}', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
          const SizedBox(height: 10),
          // owner (17 Oct): both shrink on a narrow phone instead of overflowing
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: statusChip(t))),
            const SizedBox(width: 8),
            Flexible(child: Text(kTaskPriority['${t['priority']}'] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w700, color: priorityColor('${t['priority']}'))))]),
          const SizedBox(height: 10),
          Text('${t['description'] ?? ''}', style: AppUi.body),
          const SizedBox(height: 10),
          InfoRow('Assigned to', people.isEmpty ? 'Not assigned' : people, color: people.isEmpty ? AppColors.textMuted : null),
          InfoRow('Given by', '${t['created_by_label'] ?? '–'}'),
          if (t['project_name'] != null) InfoRow('Project', '${t['project_code']} · ${t['project_name']}'),
          if (t['link'] is Map && (t['link'] as Map)['name'] != null) InfoRow('Linked to', '${(t['link'] as Map)['name']}'),
          if (t['require_proof'] == true) const InfoRow('Proof', 'Photo at the place when done'),
          InfoRow('Due', dueText(t['due_local']), color: t['overdue'] == true ? AppColors.error : null),
          if (t['start_local'] != null) InfoRow('Planned start', dueText(t['start_local'])),
          // v9.1: actual times
          if (t['started_at'] != null) InfoRow('Started', niceDate(t['started_at'], withTime: true)),
          if (t['completed_at'] != null) InfoRow(t['status'] == 'cancelled' ? 'Closed' : 'Completed',
              '${niceDate(t['completed_at'], withTime: true)}${t['completed_by_label'] != null ? ' · ${t['completed_by_label']}' : ''}'),
          if (t['milestone_code'] != null) InfoRow('Milestone', '${t['milestone_code']} · ${t['milestone_name'] ?? ''}'),
          if (t['archived_at'] != null) InfoRow('Archived', 'This task is archived and cannot change', color: AppColors.textMuted),
          if (t['hold_reason'] != null && t['status'] == 'on_hold') InfoRow('On hold', '${t['hold_reason']}', color: AppColors.warning),
          if (t['completion_note'] != null) InfoRow('Completion note', '${t['completion_note']}'),
        ]),
      ),
      ..._structure(t),
      if (t['chat_id'] != null)
        AppCard(
          onTap: _chat,
          child: Row(children: [
            Icon(Icons.forum_rounded, color: AppColors.tealLight),
            const SizedBox(width: 10),
            const Expanded(child: Text('Chat about this task', style: TextStyle(fontWeight: FontWeight.w700))),
            Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
          ]),
        ),
      if ((_mine ?? t)['status'] == 'in_progress' && ((_mine ?? t)['canWork'] == true || _mine != null))
        AppCard(
          child: Row(children: [
            Icon(_running ? Icons.timer_rounded : Icons.timer_off_rounded, color: _running ? AppColors.success : AppColors.textMuted),
            const SizedBox(width: 10),
            Expanded(child: Text(_running ? 'The clock is running on this task' : 'The clock is paused', style: AppUi.body)),
            // UI (15 Oct): raw TextButton → AppButton
            AppButton(label: _running ? 'Pause' : 'Start clock', kind: AppButtonKind.secondary, height: 40,
                onPressed: _busy ? null : _toggleClock),
          ]),
        ),
      SectionCard(
        title: 'Checklist',
        trailing: t['canWork'] == true
            // Phase 1 (17 Oct audit): one dialog per tap, and the item is kept if an action was running
            ? IconButton(icon: const Icon(Icons.add_rounded), onPressed: _busy ? null
                : () => _askThenRun('Add a checklist item', (text) => WfTasks.checklistAdd(widget.id, text)))
            : null,
        children: checklist.isEmpty
            ? [Text('No checklist.', style: AppUi.caption)]
            : checklist
                .map((c) => CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeColor: AppColors.tealLight,
                      value: c['done_at'] != null,
                      onChanged: t['canWork'] == true && !_busy ? (_) => _run(() => WfTasks.checklistToggle(widget.id, '${c['id']}')) : null,
                      title: Text('${c['text']}'),
                      subtitle: c['done_by_label'] != null ? Text('${c['done_by_label']}', style: AppUi.caption) : null,
                    ))
                .toList(),
      ),
      SectionCard(
        title: 'Files',
        trailing: t['canWork'] == true ? IconButton(icon: const Icon(Icons.attach_file_rounded), onPressed: _busy ? null : _attach) : null,
        children: files.isEmpty
            ? [Text('No files.', style: AppUi.caption)]
            : files
                .map((f) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(Icons.insert_drive_file_rounded, color: AppColors.tealLight),
                      title: Text('${f['file_name']}'),
                      subtitle: Text('${f['created_by_label'] ?? ''} · ${niceDate(f['created_at'], withTime: true)}', style: AppUi.caption),
                      onTap: () => _openFile(f),
                    ))
                .toList(),
      ),
      // v10.5 (§24): the person doing the task posts an update — it goes into the task's chat
      if (t['canWork'] == true || _mine != null)
        AppButton(
          label: 'Post an update',
          icon: Icons.campaign_rounded,
          kind: AppButtonKind.secondary,
          // Phase 1 (17 Oct audit): one dialog per tap, and the update is kept if an action was running
          onPressed: _busy ? null : () => _askThenRun('Update for your lead',
              (text) => WfTasks.remind('${_mine?['id'] ?? widget.id}', kind: 'update', text: text), 'Update posted in the task chat'),
        ),
      const SizedBox(height: 8),
    ];
  }

  Widget? _actions(Map<String, dynamic> t) {
    if (t['archived_at'] != null) return null;
    if (t['is_group'] != true && t['canWork'] != true) return null;   // v9.2: a group's buttons act on my own part
    final s = '${t['status']}';
    // v9: Start / Resume / Done wait while a task this one depends on is open
    final blocked = (int.tryParse('${t['blocked_by_open'] ?? 0}') ?? 0) > 0;
    // v9.1 (D-92): a group's status follows its assignments — only Cancel (managers) is offered
    if (t['is_group'] == true) {
      // v9.2: the buttons act on MY part (my_assignment); the group's own status follows everyone
      final m = _mine;
      if (m != null && m['archived_at'] == null) {
        final ms = '${m['status']}';
        final mb = (int.tryParse('${m['blocked_by_open'] ?? 0}') ?? 0) > 0;
        final mine = <Widget>[
          if (ms == 'todo') _btn('Start my part', Icons.play_arrow_rounded, mb ? null : () => _move('start', target: m)),
          if (ms == 'on_hold') _btn('Resume', Icons.play_arrow_rounded, mb ? null : () => _move('resume', target: m)),
          if (ms == 'in_progress') _btn('Hold', Icons.pause_rounded, () => _move('hold', target: m), kind: AppButtonKind.secondary),
          if (ms == 'in_progress' || ms == 'todo' || ms == 'on_hold') _btn('Done', Icons.check_rounded, mb ? null : () => _move('done', target: m)),
        ];
        if (mine.isNotEmpty) {
          return AppBottomBar(
            summary: mb ? Text(tidyPlurals('Your part waits for ${m['blocked_by_open']} open task(s)'), style: AppUi.caption.copyWith(color: AppColors.error)) : null,
            child: Row(children: [for (var i = 0; i < mine.length; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: mine[i])]]),
          );
        }
      }
      if (t['canEdit'] != true || !(s == 'todo' || s == 'in_progress' || s == 'on_hold')) return null;
      return AppBottomBar(child: _btn('Cancel group task', Icons.close_rounded, () => _move('cancel'), kind: AppButtonKind.ghost));
    }
    final buttons = <Widget>[
      if (s == 'todo') _btn('Start', Icons.play_arrow_rounded, blocked ? null : () => _move('start')),
      if (s == 'on_hold') _btn('Resume', Icons.play_arrow_rounded, blocked ? null : () => _move('resume')),
      if (s == 'in_progress') _btn('Hold', Icons.pause_rounded, () => _move('hold'), kind: AppButtonKind.secondary),
      if (s == 'in_progress' || s == 'todo' || s == 'on_hold') _btn('Done', Icons.check_rounded, blocked ? null : () => _move('done')),
      // v10.5 (audit MEDIUM): a task in progress can be cancelled too (the server allows it)
      if ((s == 'todo' || s == 'on_hold' || s == 'in_progress') && t['canEdit'] == true) _btn('Cancel', Icons.close_rounded, () => _move('cancel'), kind: AppButtonKind.ghost),
      if ((s == 'done' || s == 'cancelled') && t['canEdit'] == true) _btn('Reopen', Icons.replay_rounded, () => _move('reopen'), kind: AppButtonKind.secondary),
    ];
    if (buttons.isEmpty) return null;
    return AppBottomBar(
      summary: blocked ? Text(tidyPlurals('Waits for ${t['blocked_by_open']} open task(s) — see "Waits for"'), style: AppUi.caption.copyWith(color: AppColors.error)) : null,
      child: Row(children: [
        for (var i = 0; i < buttons.length; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: buttons[i])],
      ]),
    );
  }

  Widget _btn(String label, IconData icon, VoidCallback? onTap, {AppButtonKind kind = AppButtonKind.primary}) =>
      AppButton(label: label, icon: icon, kind: kind, height: 46, loading: _busy && kind == AppButtonKind.primary, onPressed: _busy ? null : onTap);

  // ── v9 (D-91): parent, subtasks, dependencies, followers, fields, reminders ──
  void _open(String id) => Navigator.push(context, MaterialPageRoute(builder: (_) => TaskDetailScreen(id: id))).then((_) => _load());

  Widget _relRow(Map<String, dynamic> r, {String? extra}) => ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        leading: Icon(r['status'] == 'done' ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
            color: r['status'] == 'done' ? AppColors.success : (r['overdue'] == true ? AppColors.error : AppColors.textMuted)),
        title: Text('${r['code']} · ${r['title']}', maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text([kTaskStatus['${r['status']}'] ?? '${r['status']}', 'due ${dueText(r['due_local'])}', if (extra != null) extra].join(' · '), style: AppUi.caption),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _open('${r['id']}'),
      );

  List<Widget> _structure(Map<String, dynamic> t) {
    final subs = WfTasks.rows(t, 'subtasks');
    final waits = WfTasks.rows(t, 'blockedBy');
    final blocking = WfTasks.rows(t, 'blocking');
    final watchers = WfTasks.rows(t, 'watcherList');
    final total = int.tryParse('${t['subtask_total'] ?? 0}') ?? 0, done = int.tryParse('${t['subtask_done'] ?? 0}') ?? 0;
    final openWaits = int.tryParse('${t['blocked_by_open'] ?? 0}') ?? 0;
    final custom = t['custom'] is Map ? Map<String, dynamic>.from(t['custom'] as Map) : <String, dynamic>{};
    return [
      if (t['parent_id'] != null && t['parent_is_group'] == true)
        AppInfoBanner(
          icon: Icons.groups_rounded,
          message: 'Part of group ${t['parent_code']}${_groupSize != null ? ' · $_groupSize people' : ''} — this is your own part.',
          actionLabel: 'Open group',
          onAction: () => _open('${t['parent_id']}'),
        ),
      if (t['parent_id'] != null && t['parent_is_group'] != true)
        AppCard(
          onTap: () => _open('${t['parent_id']}'),
          child: Row(children: [
            Icon(Icons.subdirectory_arrow_left_rounded, color: AppColors.tealLight),
            const SizedBox(width: 10),
            Expanded(child: Text('Subtask of ${t['parent_code']} · ${t['parent_title'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600))),
            Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
          ]),
        ),
      if (openWaits > 0)
        AppInfoBanner(icon: Icons.block_rounded, tone: InfoTone.danger,
            message: tidyPlurals('Blocked: this task waits for $openWaits open task(s). Start and Done are available once they are finished.')),
      if (t['is_group'] == true && _mine != null) _yourPart(_mine!),
      if (t['is_group'] == true)
        SectionCard(
          title: "Everyone's progress · $done/$total done",
          children: [
            if (total > 0) ...[
              LinearProgressIndicator(value: done / total, color: AppColors.tealLight, backgroundColor: AppColors.tealSurface),
              const SizedBox(height: 8),
            ],
            for (final r in subs) _personRow(r),
            Text('The group\'s status follows everyone\'s part. Only your own part can be opened.', style: AppUi.caption),
          ],
        ),
      if (t['parent_id'] == null && t['is_group'] != true)
        SectionCard(
          title: total > 0 ? 'Subtasks · $done/$total done' : 'Subtasks',
          trailing: t['canEdit'] == true || t['canWork'] == true
              ? AppButton( // UI (15 Oct): raw TextButton → AppButton
                  icon: Icons.add_rounded,
                  label: 'Add subtask',
                  kind: AppButtonKind.ghost,
                  height: 36,
                  onPressed: () => Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => TaskFormScreen(parentId: widget.id, parentLabel: '${t['code']}')))
                      .then((made) { if (made == true) _load(); }),
                )
              : null,
          children: [
            if (total > 0) ...[
              LinearProgressIndicator(value: total == 0 ? 0 : done / total, color: AppColors.tealLight, backgroundColor: AppColors.tealSurface),
              const SizedBox(height: 6),
            ],
            if (subs.isEmpty) Text('No subtasks.', style: AppUi.caption)
            else for (final r in subs) _relRow(r, extra: r['assignee_names']?.toString()),
          ],
        ),
      if (waits.isNotEmpty) SectionCard(title: 'Waits for', children: [for (final r in waits) _relRow(r)]),
      if (blocking.isNotEmpty) SectionCard(title: 'Blocking', children: [for (final r in blocking) _relRow(r)]),
      if (_fields.isNotEmpty && custom.isNotEmpty)
        SectionCard(title: 'More details', children: [CustomFieldValues(fields: _fields, values: custom, people: _people)]),
      SectionCard(
        title: 'Followers (${watchers.length})',
        trailing: AppButton( // UI (15 Oct): raw TextButton → AppButton
          label: t['watching'] == true ? 'Unfollow' : 'Follow',
          kind: AppButtonKind.ghost,
          height: 36,
          onPressed: _busy ? null : () => _run(() => WfTasks.watch(widget.id, t['watching'] != true), t['watching'] == true ? 'You no longer follow this task' : 'You follow this task'),
        ),
        children: [
          Text(watchers.isEmpty ? 'Nobody follows this task.' : watchers.map((w) => '${w['name']}').join(', '), style: AppUi.caption),
        ],
      ),
      SectionCard(
        title: 'My reminders',
        trailing: IconButton(icon: const Icon(Icons.alarm_add_rounded), onPressed: _busy ? null : _addReminder),
        children: _reminders.where((r) => r['cancelled_at'] == null).isEmpty
            ? [Text('No reminders. Tap the clock to add one — only you get it.', style: AppUi.caption)]
            : [
                for (final r in _reminders.where((r) => r['cancelled_at'] == null))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(r['sent_at'] != null ? Icons.alarm_on_rounded : Icons.alarm_rounded,
                        color: r['sent_at'] != null ? AppColors.textMuted : AppColors.tealLight),
                    title: Text(dueText(r['remind_local'])),
                    subtitle: Text([if (r['sent_at'] != null) 'Sent', if ((r['note'] ?? '').toString().isNotEmpty) '${r['note']}'].join(' · '), style: AppUi.caption),
                    trailing: r['sent_at'] != null ? null : IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: 'Cancel reminder',
                      onPressed: () => _run(() => WfTasks.cancelReminder(widget.id, '${r['id']}'), 'Reminder cancelled'),
                    ),
                  ),
              ],
      ),
    ];
  }

  // ── v9.2 (D-92): my part of a group, and everyone's progress (read-only) ──
  Widget _yourPart(Map<String, dynamic> m) => AppCard(
        borderColor: AppColors.tealLight,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.person_pin_rounded, color: AppColors.tealLight),
            const SizedBox(width: 8),
            const Expanded(child: Text('Your part', style: TextStyle(fontWeight: FontWeight.w800))),
            statusChip(m),
          ]),
          const SizedBox(height: 6),
          Text('${m['code'] ?? ''}', style: AppUi.mono),
          if (m['started_at'] != null) InfoRow('Started', niceDate(m['started_at'], withTime: true)),
          if (m['completed_at'] != null) InfoRow('Completed', niceDate(m['completed_at'], withTime: true)),
          if ((int.tryParse('${m['blocked_by_open'] ?? 0}') ?? 0) > 0)
            Text(tidyPlurals('Waits for ${m['blocked_by_open']} open task(s).'), style: AppUi.caption.copyWith(color: AppColors.error)),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton( // UI (15 Oct): raw TextButton → AppButton
              icon: Icons.checklist_rounded,
              label: 'Checklist, files and time',
              kind: AppButtonKind.ghost,
              height: 40,
              onPressed: () => _open('${m['id']}'),
            ),
          ),
        ]),
      );

  Widget _personRow(Map<String, dynamic> r) {
    final late = int.tryParse('${r['late_hours'] ?? ''}');
    final timing = r['on_time'] == true ? 'On time' : late != null && late > 0 ? 'Late by ${late >= 24 ? '${late ~/ 24} d ${late % 24} h' : '$late h'}' : null;
    final isMine = _mine != null && '${_mine!['id']}' == '${r['id']}';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(r['status'] == 'done' ? Icons.check_circle_rounded : r['status'] == 'in_progress' ? Icons.play_circle_fill_rounded : Icons.radio_button_unchecked_rounded,
          color: r['status'] == 'done' ? AppColors.success : (r['overdue'] == true ? AppColors.error : AppColors.textMuted)),
      title: Text('${r['assignee_names'] ?? r['code']}${isMine ? ' (you)' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text([
        kTaskStatus['${r['status']}'] ?? '${r['status']}',
        if (r['started_at'] != null) 'started ${niceDate(r['started_at'], withTime: true)}',
        if (r['completed_at'] != null) 'completed ${niceDate(r['completed_at'], withTime: true)}',
        if (timing != null) timing,
      ].join(' · '), style: AppUi.caption.copyWith(color: timing != null && timing.startsWith('Late') ? AppColors.error : null)),
      trailing: isMine ? const Icon(Icons.chevron_right_rounded) : null,
      onTap: isMine ? () => _open('${r['id']}') : null,   // other people's parts are not visible to me
    );
  }

  Future<void> _addReminder() async {
    if (_busy || !_flow.enter()) return;   // Phase 1 (17 Oct audit): a second tap opened a second picker chain
    try {
      await _addReminderGuarded();
    } finally {
      _flow.exit();
    }
  }

  Future<void> _addReminderGuarded() async {
    if (!await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback): before the pickers
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: now, firstDate: now, lastDate: now.add(const Duration(days: 730)));
    if (d == null || !mounted) return;
    final tm = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))));
    if (tm == null || !mounted) return;
    final at = DateTime(d.year, d.month, d.day, tm.hour, tm.minute);
    if (!at.isAfter(DateTime.now())) {
      showError(context, const WfApiError(400, 'V', 'Choose a time in the future.'));
      return;
    }
    final note = await askText(context, title: 'Note (optional)', required: false);
    if (note == null || !mounted) return;  // v10.10 (audit M13)
    await _run(() => WfTasks.addReminder(widget.id, at, note: note.isEmpty ? null : note), 'Reminder set');
  }
}


// ── Pop-up style (shared look for every dialog in the app) ──────────────────
final ButtonStyle _popCancel = TextButton.styleFrom(
  foregroundColor: AppColors.textPrimary,
  minimumSize: const Size(96, 48),
  padding: const EdgeInsets.symmetric(horizontal: 20),
  shape: StadiumBorder(side: BorderSide(color: AppColors.border)),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
final ButtonStyle _popPrimary = FilledButton.styleFrom(
  backgroundColor: AppColors.tealLight,
  foregroundColor: Colors.white,
  minimumSize: const Size(110, 48),
  padding: const EdgeInsets.symmetric(horizontal: 22),
  shape: const StadiumBorder(),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
Widget _popIcon(IconData icon, Color color) => Container(
      width: 56,
      height: 56,
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(color: color.withOpacity(0.12), borderRadius: BorderRadius.circular(18)),
      child: Icon(icon, size: 28, color: color),
    );
