// ═══════════════════════════════════════════════════════════════════════════
// task_form_screen.dart — New task (v8, D-90)
//
//   Title, description, priority, due date + time and who does it are required.
//   People come from /tasks/options: an employee only themselves, a Team Lead
//   also their team. Several people: one task each or one shared task.
//   The draft's clientRef is kept until the server accepts it (safe re-send).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import 'task_widgets.dart';
import '../../ui/online_gate.dart';
import '../../ui/unsaved_guard.dart';
import '../SelfService/self_service_ui.dart';
import 'task_custom_fields.dart';

class TaskFormScreen extends StatefulWidget {
  /// v9: a subtask of this main task (the project and milestone come from it).
  final String? parentId;
  final String? parentLabel;
  const TaskFormScreen({super.key, this.parentId, this.parentLabel});

  /// Pure (build 99, iPhone test 23 Nov, owner approved): a new task's default due time. It was now + 4 h,
  /// so a task made at 8:14 PM was due at 12:14 AM. Now 6 PM today, or 6 PM the next day from 5 PM on.
  /// (The server's due-soon reminder uses the company's window, 24 h unless set otherwise — it reaches the
  /// app with server 1.39; until then a default inside it still gets that reminder soon after creation.)
  static DateTime defaultDue(DateTime now) {
    final today6pm = DateTime(now.year, now.month, now.day, 18);
    return now.hour < 17 ? today6pm : DateTime(now.year, now.month, now.day + 1, 18);
  }

  @override
  State<TaskFormScreen> createState() => _TaskFormScreenState();
}

class _TaskFormScreenState extends State<TaskFormScreen> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _item = TextEditingController();

  // v10.10 (audit M15): release the controllers this State owns.
  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _item.dispose();
    super.dispose();
  }
  final _checklist = <String>[];
  String _priority = 'medium';
  DateTime _due = TaskFormScreen.defaultDue(DateTime.now());   // build 99: 6 PM, never midnight
  final Set<String> _people = {};
  bool _shared = false;
  String? _projectId;
  Map<String, dynamic>? _opts;
  Object? _error;
  bool _busy = false;
  String _ref = WfSelf.newDraftRef();
  final WfDraft _templateDraft = WfDraft();   // v10.6: one ref per template form; new when its values change after a failure
  // v9 (D-91)
  DateTime? _start;
  List<Map<String, dynamic>> _fields = [];
  final Map<String, dynamic> _custom = {};
  List<Map<String, dynamic>> _templates = [];
  bool _templatesFailed = false, _fieldsFailed = false;   // Audit (15 Oct): said, not silently empty
  Map<String, dynamic>? _template;   // "From a template" chosen
  Map<String, String?>? _startValues;   // v10.10 (run 1, G3): the form as it opened (null = still loading)

  /// Every value the person can change, as text (for "has anything changed?").
  Map<String, String?> _values() => {
        'title': _title.text, 'desc': _desc.text, 'item': _item.text, 'checklist': _checklist.join('\n'),
        'priority': _priority, 'due': _due.toIso8601String(), 'start': _start?.toIso8601String(),
        'people': (_people.toList()..sort()).join(','), 'shared': '$_shared', 'project': _projectId,
        'template': _template == null ? null : '${_template!['id']}', 'custom': _custom.isEmpty ? null : '$_custom',
      };

  bool get _dirty => !_busy && _startValues != null && UnsavedGuard.changed(_startValues!, _values());

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final o = await WfTasks.options();
      // v9: custom fields and templates (a subtask inherits its main task's values; templates only for a main task)
      var fields = <Map<String, dynamic>>[], templates = <Map<String, dynamic>>[];
      // Audit (15 Oct): fields / templates are optional — a failure is said under the form, the form still opens
      if (widget.parentId == null) {
        try { fields = await WfTasks.fields(); _fieldsFailed = false; } catch (_) { _fieldsFailed = true; }
        try { templates = await WfTasks.templates(); _templatesFailed = false; } catch (_) { _templatesFailed = true; }
      }
      if (!mounted) return;
      _fields = fields;
      _templates = templates;
      setState(() {
        _opts = o;
        _error = null;
        if (o['employeeId'] != null && _people.isEmpty) _people.add('${o['employeeId']}');
        _startValues ??= _values();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Map<String, dynamic>> get _peopleList => WfTasks.rows(_opts ?? const {}, 'people');

  Future<void> _reloadFields() async {
    try {
      final f = await WfTasks.fields(projectId: _projectId);
      if (!mounted) return;
      setState(() {
        _fields = f;
        _fieldsFailed = false;
        _custom.removeWhere((k, _) => !f.any((x) => '${x['id']}' == k));
      });
    } catch (_) {
      if (mounted) setState(() => _fieldsFailed = true);
    }
  }

  Future<void> _pickStart() async {
    final base = _start ?? _due.subtract(const Duration(hours: 1));
    final d = await showDatePicker(context: context, initialDate: base, firstDate: DateTime.now().subtract(const Duration(days: 365)), lastDate: _due);
    if (d == null || !mounted) return;
    final tm = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (tm == null) return;
    final v = DateTime(d.year, d.month, d.day, tm.hour, tm.minute);
    if (v.isAfter(_due)) {
      if (mounted) showError(context, const WfApiError(400, 'V', 'The start cannot be after the due date.'));
      return;
    }
    setState(() => _start = v);
  }

  Future<void> _pickDue() async {
    final d = await showDatePicker(context: context, initialDate: _due, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 730)));
    if (d == null || !mounted) return;
    final tm = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_due));
    if (tm == null || !mounted) return;  // v10.10 (audit M13)
    setState(() => _due = DateTime(d.year, d.month, d.day, tm.hour, tm.minute));
  }

  Future<void> _pickPeople() async {
    final chosen = Set<String>.from(_people);
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (_, sc) => Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(children: [
                Text('Who does it? (${chosen.length})', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
                const Spacer(),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: AppColors.tealLight, shape: const StadiumBorder(), minimumSize: const Size(88, 40)),
                  onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
              ]),
            ),
            Expanded(
              child: ListView(controller: sc, children: [
                for (final p in _peopleList)
                  CheckboxListTile(
                    activeColor: AppColors.tealLight,
                    value: chosen.contains('${p['id']}'),
                    onChanged: (v) => set(() => v == true ? chosen.add('${p['id']}') : chosen.remove('${p['id']}')),
                    title: Text('${p['full_name']}'),
                    subtitle: Text('${p['code']}${p['department_name'] != null ? ' · ${p['department_name']}' : ''}', style: AppUi.caption),
                  ),
              ]),
            ),
          ]),
        ),
      ),
    );
    setState(() {
      _people
        ..clear()
        ..addAll(chosen);
    });
  }

  Future<void> _save() async {
    if (_template == null) {
      if (_title.text.trim().length < 2) return showError(context, const WfApiError(400, 'V', 'Enter the title.'));
      if (_desc.text.trim().length < 2) return showError(context, const WfApiError(400, 'V', 'Describe the task.'));
      final miss = CustomFieldEditors.missing(_fields, _custom);
      if (miss.isNotEmpty) return showError(context, WfApiError(400, 'V', 'Fill in: ${miss.join(', ')}.'));
      final bad = CustomFieldEditors.invalid(_fields, _custom);
      if (bad != null) return showError(context, WfApiError(400, 'V', bad));
    }
    if (_people.isEmpty) return showError(context, const WfApiError(400, 'V', 'Choose who does the task.'));
    if (_start != null && _start!.isAfter(_due)) return showError(context, const WfApiError(400, 'V', 'The start cannot be after the due date.'));
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      final r = _template != null
          ? await WfWait.run(context, () => WfTasks.useTemplate('${_template!['id']}', due: _due, start: _start, assigneeIds: _people.toList(), shared: _shared, projectId: _projectId,
              clientRef: _templateDraft.refFor(['${_template!['id']}', _due, _start, (_people.toList()..sort()), _shared, _projectId])), what: WfWait.saving)
          : await WfWait.run(context, () => WfTasks.create(
              clientRef: _ref, title: _title.text.trim(), description: _desc.text.trim(), priority: _priority, due: _due,
              assigneeIds: _people.toList(), shared: _shared, projectId: widget.parentId == null ? _projectId : null, checklist: _checklist,
              start: _start, parentId: widget.parentId, custom: _custom,
            ), what: WfWait.saving);
      _ref = WfSelf.newDraftRef();
      if (!mounted) return;
      final n = (r['created'] as List? ?? const []).length;
      showDone(context, r['duplicate'] == true ? 'Already created — nothing new was added' : n > 1 ? '$n tasks created' : 'Task created');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);   // offline: the same clientRef is sent again on retry
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final names = _peopleList.where((p) => _people.contains('${p['id']}')).map((p) => '${p['full_name']}').toList();
    final projects = WfTasks.rows(_opts ?? const {}, 'projects');
    return UnsavedGuard(
      isDirty: () => _dirty,
      child: BannerScaffold(
      banner: AppBanner(eyebrow: widget.parentId == null ? 'Task Manager' : 'Subtask of ${widget.parentLabel ?? ''}',
          title: widget.parentId == null ? 'New task' : 'New subtask', leading: const BannerBackButton()),
      bottomBar: AppBottomBar(child: AppButton(label: 'Create task', icon: Icons.check_rounded, loading: _busy, onPressed: _busy || _opts == null ? null : _save)),
      // Owner (17 Oct): never an error — nothing saved yet for the form's lists: AppNoDataYet
      children: _error != null && _opts == null
          ? [AppNoDataYet(what: 'the task form', onRefresh: _load)]
          : _opts == null
              ? const [AppLoadingList(count: 2)]
              : [
                  if (_templatesFailed) loadFailedNote('templates'),
                  if (_fieldsFailed) loadFailedNote('extra fields'),
                  // v9: "From a template" — the template gives title, details, checklist, subtasks and field values
                  if (_templates.isNotEmpty)
                    AppCard(
                      onTap: _chooseTemplate,
                      child: Row(children: [
                        Icon(Icons.copy_all_rounded, color: AppColors.tealLight),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(_template == null ? 'From a template' : '${_template!['code']} · ${_template!['name']}',
                                style: const TextStyle(fontWeight: FontWeight.w700)),
                            Text(_template == null ? tidyPlurals('${_templates.length} template(s) from your company')
                                : '${_template!['description'] ?? 'Title, details, checklist and subtasks come from the template.'}', style: AppUi.caption),
                          ]),
                        ),
                        if (_template != null) IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(() => _template = null))
                        else const Icon(Icons.chevron_right_rounded),
                      ]),
                    ),
                  SectionCard(number: 1, title: _template == null ? 'The task' : 'When', children: [
                    if (_template == null) ...[
                    TextField(controller: _title, maxLength: 200, decoration: const InputDecoration(labelText: 'Title *')),
                    TextField(controller: _desc, minLines: 2, maxLines: 6, maxLength: 10000, decoration: const InputDecoration(labelText: 'Description *')),
                    const SizedBox(height: 8),
                    Text('Priority *', style: AppUi.caption),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      for (final e in kTaskPriority.entries)
                        ChoiceChip(label: Text(e.value), selected: _priority == e.key, selectedColor: AppColors.tealSurface, onSelected: (_) => setState(() => _priority = e.key)),
                    ]),
                    const SizedBox(height: 8),
                    ],
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.event_rounded, color: AppColors.tealLight),
                      title: const Text('Due *'),
                      subtitle: Text(DateFormat('EEE dd MMM yyyy, hh:mm a').format(_due)),
                      onTap: _pickDue,
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.play_circle_outline_rounded, color: AppColors.tealLight),
                      title: const Text('Start (optional)'),
                      subtitle: Text(_start == null ? 'Not set' : DateFormat('EEE dd MMM yyyy, hh:mm a').format(_start!)),
                      trailing: _start == null ? null : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(() => _start = null)),
                      onTap: _pickStart,
                    ),
                  ]),
                  SectionCard(number: 2, title: 'Who does it', children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.group_add_rounded, color: AppColors.tealLight),
                      title: Text(names.isEmpty ? 'Choose people *' : names.join(', ')),
                      subtitle: _opts!['canAssignOthers'] == true ? Text('You can choose your team members', style: AppUi.caption)
                          : Text('You can give tasks only to yourself', style: AppUi.caption),
                      trailing: _opts!['canAssignOthers'] == true ? const Icon(Icons.chevron_right_rounded) : null,
                      onTap: _opts!['canAssignOthers'] == true ? _pickPeople : null,
                    ),
                    if (_people.length > 1)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        activeThumbColor: Colors.white, activeTrackColor: AppColors.tealLight,
                        value: _shared,
                        onChanged: (v) => setState(() => _shared = v),
                        title: const Text('One shared task (group chat)'),
                        subtitle: Text('Off: one task for each person', style: AppUi.caption),
                      ),
                    if (projects.isNotEmpty && widget.parentId == null)   // a subtask takes its main task's project
                      DropdownButtonFormField<String?>(
                        value: _projectId,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Project (optional)'),
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('No project')),
                          for (final p in projects) DropdownMenuItem<String?>(value: '${p['id']}', child: Text('${p['code']} · ${p['name']}', overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (v) {
                          setState(() => _projectId = v);
                          _reloadFields();   // v9: fields can belong to a project
                        },
                      ),
                  ]),
                  if (_template == null && _fields.isNotEmpty)
                    SectionCard(title: 'More details', children: [
                      CustomFieldEditors(fields: _fields, values: _custom, people: WfTasks.rows(_opts!, 'people')),
                    ]),
                  if (_template == null)
                  SectionCard(number: 3, title: 'Checklist (optional)', children: [
                    for (var i = 0; i < _checklist.length; i++)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.check_box_outline_blank_rounded),
                        title: Text(_checklist[i]),
                        trailing: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(() => _checklist.removeAt(i))),
                      ),
                    TextField(
                      controller: _item,
                      decoration: InputDecoration(
                        labelText: 'Add an item',
                        suffixIcon: IconButton(icon: const Icon(Icons.add_rounded), onPressed: _addItem),
                      ),
                      onSubmitted: (_) => _addItem(),
                    ),
                  ]),
                  const SizedBox(height: 8),
                ],
      ),
    );
  }

  Future<void> _chooseTemplate() async {
    final t = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, sc) => ListView(controller: sc, children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Choose a template', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2))),
          for (final x in _templates)
            ListTile(
              leading: Icon(Icons.copy_all_rounded, color: AppColors.tealLight),
              title: Text('${x['code']} · ${x['name']}'),
              subtitle: x['description'] == null ? null : Text('${x['description']}', maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(ctx, x),
            ),
        ]),
      ),
    );
    if (t != null) setState(() => _template = t);
  }

  void _addItem() {
    final v = _item.text.trim();
    if (v.isEmpty) return;
    setState(() {
      _checklist.add(v);
      _item.clear();
    });
  }
}
