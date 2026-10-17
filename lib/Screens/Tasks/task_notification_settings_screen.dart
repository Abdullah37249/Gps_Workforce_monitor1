// Task notification settings (v9, D-91, §19.4): GET / PUT /tasks/notifications/settings.
// One switch per event; saved at once (the server keeps them per employee).
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'task_widgets.dart';

const _labels = <String, (String, String)>{
  'assigned': ('A task is given to me', 'When someone assigns you a task'),
  'done': ('A task I gave or follow is done', 'When work you are waiting for is finished'),
  'comment': ('New comments', 'Comments on tasks you work on or follow'),
  'mention': ('Someone mentions me', 'When a comment uses @ with your name'),
  'chat': ('Chat messages', 'New messages in task and project chats'),
  'watched': ('Changes on tasks I follow', 'Status, due date and people changes'),
  'unblocked': ('A task is no longer blocked', 'When the tasks it waited for are done'),
  'due_soon': ('Due soon', 'Before a task is due'),
  'starts': ('Task starts', 'An hour before a task\'s start time'),
  'overdue': ('Overdue', 'When a task is past its due time'),
  'stuck': ('No update for days', 'When a started task has no activity'),
  'digest': ('Daily summary', 'Once a day: overdue, due and stuck tasks'),
  'reminder': ('My reminders', 'The reminders you set on tasks'),
  'timesheet': ('Timesheet', 'When your lead sends a day back'),
};

class TaskNotificationSettingsScreen extends StatefulWidget {
  const TaskNotificationSettingsScreen({super.key});

  @override
  State<TaskNotificationSettingsScreen> createState() => _TaskNotificationSettingsScreenState();
}

class _TaskNotificationSettingsScreenState extends State<TaskNotificationSettingsScreen> {
  List<Map<String, dynamic>>? _prefs;
  Object? _error;
  bool _saving = false;
  Map<String, dynamic>? _raw;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await WfTasks.notificationSettingsPage();
      if (mounted) setState(() { _raw = raw; _prefs = WfTasks.rows(raw); _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _set(Map<String, dynamic> p, bool on) async {
    final before = p['enabled'];
    // v10.12 (P1 feedback): duplicate-tap guard + online-only gate.
    if (!await OnlineGate.begin(context, _saving, (v) => setState(() => _saving = v))) return;
    setState(() => p['enabled'] = on);
    try {
      final saved = await WfTasks.saveNotificationSettings([{'event': p['event'], 'enabled': on}]);
      if (saved.isNotEmpty && mounted) setState(() { _prefs = saved; _raw = null; });
    } catch (e) {
      if (mounted) {
        setState(() => p['enabled'] = before);
        showError(context, e);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _prefs;
    return BannerScaffold(
      banner: const AppBanner(eyebrow: 'Task Manager', title: 'Task notifications', subtitle: 'Choose what the app tells you about', leading: BannerBackButton()),
      onRefresh: _load,
      // Owner (17 Oct): never an error — a failed refresh keeps the switches; nothing saved yet: AppNoDataYet
      children: _error != null && prefs == null
          ? [AppNoDataYet(what: 'your notification choices', onRefresh: _load)]
          : prefs == null
              ? const [AppLoadingList(count: 4)]
              : [
                  OfflineCopyNote(_raw),
                  if (_saving) LinearProgressIndicator(color: AppColors.tealLight),
                  AppCard(
                    padding: EdgeInsets.zero,
                    child: Column(children: [
                      for (var i = 0; i < prefs.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        SwitchListTile(
                          activeThumbColor: Colors.white, activeTrackColor: AppColors.tealLight,
                          value: prefs[i]['enabled'] == true,
                          // Audit (15 Oct): offline copy → switches are read-only.
                          onChanged: OfflineCopyNote.isOffline(_raw) ? null : (v) => _set(prefs[i], v),
                          title: Text(_labels['${prefs[i]['event']}']?.$1 ?? '${prefs[i]['event']}'.replaceAll('_', ' ')),
                          subtitle: _labels['${prefs[i]['event']}'] == null ? null : Text(_labels['${prefs[i]['event']}']!.$2, style: AppUi.caption),
                        ),
                      ],
                    ]),
                  ),
                ],
    );
  }
}
