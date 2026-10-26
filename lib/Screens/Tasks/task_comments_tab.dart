// ═══════════════════════════════════════════════════════════════════════════
// task_comments_tab.dart — Comments and Activity of a task (v9, D-91, §19.4)
//
//   Comments: GET /tasks/:id/comments; composer = multipart body + mentions
//   (JSON, from "@" autocomplete of /tasks/options people) + clientRef + up to
//   10 files (camera, gallery, file). Own comments: edit (PUT) / delete.
//   Deleted comments keep their place ("This comment was deleted").
//   Activity: GET /tasks/:id/activity, newest first, as a timeline.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:open_file/open_file.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_open_temp.dart';
import '../../Services/wf_refresh.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';

class TaskCommentsTab extends StatefulWidget {
  final String taskId;
  final List<Map<String, dynamic>> people;
  /// v10.11 (run 1 TK8): opens this task's chat; null when the task has no chat.
  final VoidCallback? onOpenChat;
  const TaskCommentsTab({super.key, required this.taskId, required this.people, this.onOpenChat});

  @override
  State<TaskCommentsTab> createState() => _TaskCommentsTabState();
}

class _TaskCommentsTabState extends State<TaskCommentsTab> with WfRefreshOnChange {
  final _text = TextEditingController();
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  bool _sending = false;
  Object? _error;
  final List<(Uint8List, String)> _files = [];
  final Map<String, Map<String, dynamic>> _mentioned = {};   // name → person, from "@" autocomplete
  String? _mentionQuery;
  String _ref = WfApi.newRef();   // kept until the comment is accepted (safe re-send)

  @override
  void initState() {
    super.initState();
    _load();
    _text.addListener(_onTyping);
  }

  // 26 Oct (stale-data audit): a new comment on the task shows without reopening it (the typed
  // text and picked files stay)
  @override
  Set<String> get refreshTopics => const {'tasks'};

  @override
  void onServerChange() => _load();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = await WfTasks.comments(widget.taskId);
      if (!mounted) return;
      setState(() {
        _items = c;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() { _error = e; _loading = false; });
    }
  }

  /// "@" + letters at the cursor opens the people suggestions.
  void _onTyping() {
    final sel = _text.selection.baseOffset;
    if (sel < 0) return;
    final before = _text.text.substring(0, sel);
    final m = RegExp(r'@([^\s@]{0,30})$').firstMatch(before);
    final q = m?.group(1);
    if (q != _mentionQuery) setState(() => _mentionQuery = q);
  }

  void _pickMention(Map<String, dynamic> p) {
    final sel = _text.selection.baseOffset;
    final before = _text.text.substring(0, sel);
    final after = _text.text.substring(sel);
    final name = '${p['full_name']}';
    final start = before.lastIndexOf('@');
    final nt = '${before.substring(0, start)}@$name $after';
    _mentioned[name] = p;
    _text.value = TextEditingValue(text: nt, selection: TextSelection.collapsed(offset: start + name.length + 2));
    setState(() => _mentionQuery = null);
  }

  Future<void> _attach() async {
    if (_files.length >= 10) return showError(context, const WfApiError(400, 'V', 'At most 10 files per comment.'));
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListTileTheme(
          iconColor: AppColors.tealLight,
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(children: [
          ListTile(leading: const Icon(Icons.photo_camera_rounded), title: const Text('Camera'), onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(leading: const Icon(Icons.photo_library_rounded), title: const Text('Gallery'), onTap: () => Navigator.pop(ctx, 'gallery')),
          ListTile(leading: const Icon(Icons.insert_drive_file_rounded), title: const Text('File'), onTap: () => Navigator.pop(ctx, 'file')),
        ]))),
      ),
    );
    if (choice == null) return;
    if (choice == 'file') {
      final r = await FilePicker.platform.pickFiles(withData: true, allowMultiple: true);
      for (final f in r?.files ?? const <PlatformFile>[]) {
        if (f.bytes != null && _files.length < 10) _files.add((f.bytes!, f.name));
      }
    } else if (choice == 'gallery') {
      final xs = await ImagePicker().pickMultiImage(imageQuality: 75, maxWidth: 1920);
      for (final x in xs) {
        if (_files.length < 10) _files.add((await x.readAsBytes(), x.name));
      }
    } else {
      final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 75, maxWidth: 1920);
      if (x != null) _files.add((await x.readAsBytes(), x.name));
    }
    if (mounted) setState(() {});
  }

  Future<void> _send() async {
    if (_sending) return;   // v10.10: a fast double tap posted the comment twice
    final body = _text.text.trim();
    if (body.isEmpty && _files.isEmpty) {
      // v10.11 (run 1 TK20): say why nothing was sent
      showError(context, const WfApiError(400, 'EMPTY', 'Write a comment or attach a file first.'));
      return;
    }
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _sending, (v) => setState(() => _sending = v))) return;
    try {
      // only names still in the text count as mentions
      final mentions = [
        for (final e in _mentioned.entries)
          if (body.contains('@${e.key}')) {'type': 'employee', 'id': '${e.value['id']}'},
      ];
      await WfTasks.addComment(widget.taskId, clientRef: _ref, body: body, mentions: mentions, files: List.of(_files));
      _ref = WfApi.newRef();
      _text.clear();
      _files.clear();
      _mentioned.clear();
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);   // the same clientRef is sent again on retry
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  bool _acting = false;   // v10.12 (P1 feedback): edit / delete / open file, one at a time

  Future<void> _edit(Map<String, dynamic> c) async {
    // v10.12 (P1 feedback): one comment action at a time, set before the dialog; online only.
    if (_acting) return;
    _acting = true;
    try {
    if (!await OnlineGate.require(context) || !mounted) return;
    final ctl = TextEditingController(text: '${c['body'] ?? ''}');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit comment'),
        content: TextField(controller: ctl, minLines: 2, maxLines: 8, autofocus: true),
        actions: [
          TextButton(style: _popCancel, onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(style: _popPrimary,
              onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v == null || v.isEmpty) return;
      await WfTasks.editComment(widget.taskId, '${c['id']}', v);
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      _acting = false;
    }
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    if (_acting) return;   // v10.12 (P1 feedback)
    _acting = true;
    try {
    if (!await OnlineGate.require(context) || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this comment?'),
        content: const Text('Everyone will see "This comment was deleted".'),
        actions: [
          TextButton(style: _popCancel, onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(style: _popDanger, onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
      await WfTasks.deleteComment(widget.taskId, '${c['id']}');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      _acting = false;
    }
  }

  Future<void> _openFile(Map<String, dynamic> c, Map<String, dynamic> f) async {
    if (_acting) return;   // v10.12 (P1 feedback)
    _acting = true;
    try {
      if (!await OnlineGate.require(context) || !mounted) return;
      final (bytes, _) = await WfWait.run(context, () => WfTasks.commentFile(widget.taskId, '${c['id']}', '${f['id']}'), what: WfWait.downloading);
      // Audit 23 Oct (F4-04): one pruned temp subfolder
      final path = (await WfOpenTemp.fileFor(WfTasks.safeFileName(f['name']))).path;   // Phase 0 (audit M4)
      await File(path).writeAsBytes(bytes);
      await OpenFile.open(path);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      _acting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = _mentionQuery == null
        ? const <Map<String, dynamic>>[]
        : widget.people.where((p) => '${p['full_name']}'.toLowerCase().contains(_mentionQuery!.toLowerCase())).take(6).toList();
    return Column(children: [
      // v10.11 (run 1 TK8): comments and the task chat are separate (comments are not copied
      // into the chat) — say so, and link to the chat for quick back-and-forth.
      // owner (17 Oct): hidden while typing — on a small phone it left no room for the comments
      if (widget.onOpenChat != null && MediaQuery.viewInsetsOf(context).bottom == 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: AppInfoBanner(
            icon: Icons.forum_rounded,
            message: 'Comments stay on the task record. For quick back-and-forth, use the task chat — comments are not copied there.',
            actionLabel: 'Discuss in task chat',
            onAction: widget.onOpenChat,
          ),
        ),
      Expanded(
        // Owner (17 Oct): never an error — a failed refresh keeps the comments; nothing saved yet: AppNoDataYet
        child: _error != null && _items.isEmpty
            ? ListView(children: [AppNoDataYet(what: 'the comments', onRefresh: _load)])
            : _loading
                ? ListView(children: const [AppLoadingList(count: 3)])
                : RefreshIndicator(
                    color: AppColors.tealLight,
                    onRefresh: _load,
                    child: _items.isEmpty
                        ? ListView(children: const [AppEmptyState(icon: Icons.comment_outlined, title: 'No comments yet', message: 'Write an update, a question or attach files. Type @ to mention someone.')])
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            itemCount: _items.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 10),
                            itemBuilder: (_, i) => _comment(_items[i]),
                          ),
                  ),
      ),
      if (suggestions.isNotEmpty)
        Container(
          color: AppColors.cardBg,
          constraints: const BoxConstraints(maxHeight: 200),
          child: ListView(shrinkWrap: true, children: [
            for (final p in suggestions)
              ListTile(dense: true, leading: const Icon(Icons.alternate_email_rounded), title: Text('${p['full_name']}'),
                  subtitle: Text('${p['code']}', style: AppUi.caption), onTap: () => _pickMention(p)),
          ]),
        ),
      if (_files.isNotEmpty)
        Container(
          color: AppColors.cardBg,
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
          child: Wrap(spacing: 6, runSpacing: 4, children: [
            for (var i = 0; i < _files.length; i++)
              InputChip(label: Text(_files[i].$2, overflow: TextOverflow.ellipsis), onDeleted: () => setState(() => _files.removeAt(i))),
          ]),
        ),
      SafeArea(
        top: false,
        child: Container(
          color: AppColors.cardBg,
          padding: const EdgeInsets.all(6),
          child: Row(children: [
            IconButton(tooltip: 'Attach a file', icon: Badge(isLabelVisible: _files.isNotEmpty, label: Text('${_files.length}'), child: const Icon(Icons.attach_file_rounded)),
                onPressed: _sending ? null : _attach),
            Expanded(
              child: TextField(
                controller: _text,
                minLines: 1,
                maxLines: 5,
                maxLength: 10000,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: 'Write a comment… (@ to mention)',
                  counterText: '',
                  isDense: true,
                  filled: true,
                  fillColor: AppColors.surface,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                ),
              ),
            ),
            const SizedBox(width: 6),
            CircleAvatar(
              radius: 24,   // 48 dp tap target
              backgroundColor: AppColors.tealLight,
              child: _sending
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : IconButton(tooltip: 'Send', icon: const Icon(Icons.send_rounded, color: Colors.white), onPressed: _send),
            ),
          ]),
        ),
      ),
    ]);
  }

  Widget _comment(Map<String, dynamic> c) {
    final deleted = c['deleted_at'] != null;
    final files = (c['files'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    return AppCard(
      color: c['mine'] == true ? AppColors.tealSurface.withValues(alpha: 0.5) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          AppAvatar(name: '${c['author_label'] ?? '?'}', size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${c['author_label'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text([niceDate(c['created_at'], withTime: true), if (c['edited_at'] != null && !deleted) 'edited'].join(' · '), style: AppUi.caption),
            ]),
          ),
          if (!deleted && (c['canEdit'] == true || c['canDelete'] == true))
            PopupMenuButton<String>(
              onSelected: (v) => v == 'edit' ? _edit(c) : _delete(c),
              itemBuilder: (_) => [
                if (c['canEdit'] == true) const PopupMenuItem(value: 'edit', child: Text('Edit')),
                if (c['canDelete'] == true) const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
        ]),
        const SizedBox(height: 8),
        deleted
            ? Text('This comment was deleted', style: TextStyle(fontStyle: FontStyle.italic, color: AppColors.textMuted))
            : Text('${c['body'] ?? ''}', style: AppUi.body),
        if (!deleted && files.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final f in files)
              ActionChip(
                avatar: const Icon(Icons.download_rounded, size: 16),
                label: Text('${f['name']}', overflow: TextOverflow.ellipsis),
                onPressed: () => _openFile(c, f),
              ),
          ]),
        ],
      ]),
    );
  }
}

/// Activity: every change, comment, file and time entry, newest first.
class TaskActivityTab extends StatefulWidget {
  final String taskId;
  const TaskActivityTab({super.key, required this.taskId});

  @override
  State<TaskActivityTab> createState() => _TaskActivityTabState();
}

class _TaskActivityTabState extends State<TaskActivityTab> with WfRefreshOnChange {
  List<Map<String, dynamic>>? _rows;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): the task's history follows a change made elsewhere
  @override
  Set<String> get refreshTopics => const {'tasks'};

  @override
  void onServerChange() => _load();

  Future<void> _load() async {
    try {
      final r = await WfTasks.activity(widget.taskId);
      if (mounted) setState(() { _rows = r; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  static const _hiddenFields = {'code', 'id', 'task_id'};

  static const _icons = {'change': Icons.edit_note_rounded, 'comment': Icons.comment_rounded, 'file': Icons.attach_file_rounded, 'time': Icons.timer_rounded};

  /// "status: To do → In progress" lines from a change's {field: {before, after}}.
  String _detail(Map<String, dynamic> a) {
    final d = a['detail'];
    if (d is! Map) return '';
    if (a['kind'] == 'time') {
      final m = int.tryParse('${d['minutes'] ?? 0}') ?? 0;
      return '${m == 0 ? 'Less than a minute' : hm(m)} · ${kWorkKinds['${d['kind']}'] ?? ''}${d['removed'] == true ? ' (removed)' : ''}';
    }
    if (a['kind'] == 'change') {
      // v10.11 (run 1 TK11): readable labels and dates; the task code is in the header already
      return d.entries.where((e) => !_hiddenFields.contains('${e.key}')).map((e) {
        final v = e.value;
        if (v is Map) {
          // Display only: "user:Afaq" → "Afaq"; an empty "before" shows just the new value.
          String f(dynamic x) => x == null
              ? ''
              : (kTaskStatus['$x'] ?? kTaskPriority['$x'] ?? (x is List ? x.join(', ') : '$x').replaceAll(RegExp(r'\buser:'), ''));
          final label = activityFieldLabel('${e.key}');
          final before = humanizeDatesIn(f(v['before'])), after = humanizeDatesIn(f(v['after']));
          if (before.isEmpty) return '$label: ${after.isEmpty ? '—' : after}';
          return '$label: $before → ${after.isEmpty ? '—' : after}';
        }
        return '${activityFieldLabel('${e.key}')}: ${humanizeDatesIn(kTaskStatus['$v'] ?? kTaskPriority['$v'] ?? '$v')}';
      }).join('\n');
    }
    return d.entries.map((e) => '${e.value}').where((x) => x.isNotEmpty && x != 'null').join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    // Owner (17 Oct): never an error — a failed refresh keeps the history; nothing saved yet: AppNoDataYet
    if (_error != null && rows == null) {
      return ListView(children: [AppNoDataYet(what: 'the task history', onRefresh: _load)]);
    }
    if (rows == null) return ListView(children: const [AppLoadingList(count: 4)]);
    return RefreshIndicator(
      color: AppColors.tealLight,
      onRefresh: _load,
      child: rows.isEmpty
          ? ListView(children: const [AppEmptyState(icon: Icons.history_rounded, title: 'No activity yet', message: 'Changes, comments, files and time appear here.')])
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final a = rows[i];
                final detail = _detail(a);
                return IntrinsicHeight(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    SizedBox(
                      width: 36,
                      child: Column(children: [
                        CircleAvatar(radius: 14, backgroundColor: AppColors.tealSurface,
                            child: Icon(_icons['${a['kind']}'] ?? Icons.circle, size: 15, color: AppColors.tealLight)),
                        if (i < rows.length - 1) Expanded(child: Container(width: 2, color: AppColors.divider)),
                      ]),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${a['who'] ?? ''} · ${activityActionLabel('${a['action'] ?? ''}')}', style: const TextStyle(fontWeight: FontWeight.w700)),
                          Text(niceDate(a['at'], withTime: true), style: AppUi.caption),
                          if (detail.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(detail, style: AppUi.body)),
                        ]),
                      ),
                    ),
                  ]),
                );
              },
            ),
    );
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
final ButtonStyle _popDanger = FilledButton.styleFrom(
  backgroundColor: AppColors.error,
  foregroundColor: Colors.white,
  minimumSize: const Size(110, 48),
  padding: const EdgeInsets.symmetric(horizontal: 22),
  shape: const StadiumBorder(),
  textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
);
