// ═══════════════════════════════════════════════════════════════════════════
// chats_screen.dart — the Chats tab (v8, D-90)
//
//   One chat per task (employee + whoever gave it + admin; a shared / team
//   task = everyone on it) and one per project. GET /chats, refreshed every
//   20 s while open; unread counts feed the badge on the Chats tab.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import '../HomeScreenComponents/app_bottom_navbar.dart';
import 'chat_thread_screen.dart';
import 'task_widgets.dart';

class ChatsScreen extends StatefulWidget {
  final int currentIndex;
  final ValueChanged<int>? onNavTap;
  /// Opened from Tasks (back button, no bottom bar) instead of the Chats tab.
  final bool standalone;
  const ChatsScreen({super.key, this.currentIndex = 12, this.onNavTap, this.standalone = false});

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen>
    with WidgetsBindingObserver {  // v10.10 (audit M14): pause polling in background
  List<Map<String, dynamic>> _chats = [];
  bool _loading = true;
  bool _unreadOnly = false;
  Object? _error;
  Map<String, dynamic>? _page;   // Audit (15 Oct): the answer as read (offline-copy note)
  String _q = '';
  Timer? _poll;
  Timer? _typing;   // v10.11 (run 1 TK13): search as you type

  @override
  void initState() {
    super.initState();
    _load();
    // v10.5 (audit MEDIUM): only while the list is on screen and the app is in front
    // v10.10 (audit M14): poll only while the app is in front; paused on
    // inactive/paused and resumed (with an immediate refresh) on resumed.
    WidgetsBinding.instance.addObserver(this);
    _startPoll();
  }

  // v10.10 (audit M14): lifecycle-aware polling.
  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      _load(quiet: true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _poll?.cancel();
      _poll = null;
    } else if (state == AppLifecycleState.resumed) {
      if (!mounted) return;
      if (_poll == null) {
        _load(quiet: true);
        _startPoll();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);  // v10.10 (audit M14)
    _poll?.cancel();
    _typing?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final j = await WfTasks.chats(q: _q.isEmpty ? null : _q, unreadOnly: _unreadOnly);
      final rows = WfTasks.rows(j, 'chats');
      if (!mounted) return;
      setState(() {
        _chats = rows;
        _page = j;
        _loading = false;
        _error = null;
      });
      if (!_unreadOnly && _q.isEmpty) {
        // v10.5: muted chats are not counted (as the server's badge); 26 Oct (stale-data audit): a
        // saved offline copy ('_cached') leaves the live badge alone
        final n = WfTasks.unreadOfChats(j);
        if (n != null) WfTasks.unreadChats.value = n;
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (!quiet) _error = e;
        _loading = false;
      });
    }
  }

  String _when(dynamic iso) {
    final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (d == null) return '';
    final now = DateTime.now();
    if (d.year == now.year && d.month == now.month && d.day == now.day) return AppDateFmt.time(d);
    if (now.difference(d).inDays < 7) return DateFormat('EEE').format(d);
    return DateFormat('dd MMM').format(d);
  }

  String _preview(Map<String, dynamic> c) {
    if (c['last_deleted'] == true) return 'This message was deleted';
    final who = c['last_sender'] != null ? '${c['last_sender']}: ' : '';
    return switch ('${c['last_kind']}') {
      // UI (15 Oct): plain words instead of emoji
      'voice' => '${who}Voice message',
      'image' => '${who}Photo',
      'file' => '${who}File',
      'location' => '${who}Location',
      'system' => humanizeDatesIn('${c['last_text'] ?? ''}'),
      _ => '$who${humanizeDatesIn('${c['last_text'] ?? ''}')}',
    };
  }

  Future<void> _open(Map<String, dynamic> c) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatThreadScreen(chatId: '${c['id']}', title: '${c['title']}', code: c['code']?.toString(),
        taskId: c['task_id']?.toString())));   // v10.11 (run 1 TK8): a way back to the task
    _load(quiet: true);
  }

  @override
  Widget build(BuildContext context) {
    final disabled = _error is WfApiError && (_error as WfApiError).code == 'MODULE_DISABLED';
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: 'Task Manager',
        title: 'Chats',
        subtitle: 'Talk to your lead and team about each task',
        leading: widget.standalone ? const BannerBackButton() : null,
      ),
      onRefresh: _load,
      bottomNavigationBar: widget.standalone || widget.onNavTap == null
          ? null
          : AppBottomNavBar(currentIndex: widget.currentIndex, onTap: widget.onNavTap!),
      children: disabled
          ? [const AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not part of your plan', message: 'Task Manager is not enabled for your company.')]
          : [
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: TextField(
                  decoration: const InputDecoration(border: InputBorder.none, icon: Icon(Icons.search_rounded), hintText: 'Search chats'),
                  textInputAction: TextInputAction.search,
                  onChanged: (v) {
                    _typing?.cancel();
                    _typing = Timer(const Duration(milliseconds: 400), () {
                      if (!mounted || v.trim() == _q) return;
                      _q = v.trim();
                      _load();
                    });
                  },
                  onSubmitted: (v) {
                    _typing?.cancel();
                    _q = v.trim();
                    _load();
                  },
                ),
              ),
              AppFilterChips(labels: const ['All', 'Unread'], index: _unreadOnly ? 1 : 0, onChanged: (i) {
                setState(() => _unreadOnly = i == 1);
                _load();
              }),
              if (_error == null) OfflineCopyNote(_page),
              // Owner (17 Oct): never an error — a failed refresh keeps the list; nothing saved yet: AppNoDataYet
              if (_error != null && _page == null)
                AppNoDataYet(what: 'your chats', onRefresh: _load)
              else if (_loading && _chats.isEmpty)
                const AppLoadingList(count: 5)
              else if (_chats.isEmpty)
                // v10.11 (run 1 TK13): the empty text matches the search / filter
                _q.isNotEmpty
                    ? AppEmptyState(icon: Icons.search_off_rounded, title: 'No matches', message: 'No chat matches "$_q".')
                    : _unreadOnly
                        ? const AppEmptyState(icon: Icons.mark_chat_read_rounded, title: 'All caught up', message: 'You have no unread messages.')
                        : const AppEmptyState(icon: Icons.forum_outlined, title: 'No chats yet', message: 'Every task has its own chat. Open a task and write to your lead.')
              else
                AppCard(
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    for (var i = 0; i < _chats.length; i++) ...[
                      if (i > 0) const Divider(height: 1, indent: 68),
                      _tile(_chats[i]),
                    ],
                  ]),
                ),
            ],
    );
  }

  Widget _tile(Map<String, dynamic> c) {
    final unread = int.tryParse('${c['unread'] ?? 0}') ?? 0;
    final project = c['kind'] == 'project';
    return ListTile(
      onTap: () => _open(c),
      leading: Container(
        width: 46, height: 46,
        decoration: BoxDecoration(
          color: project ? AppColors.tealDarkLt : null,
          gradient: project ? null : AppColors.primaryButtonGradient,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(project ? Icons.folder_rounded : (int.tryParse('${c['members'] ?? 0}') ?? 0) > 2 ? Icons.groups_rounded : Icons.task_alt_rounded,
            color: project ? AppColors.mintText : Colors.white),
      ),
      title: Row(children: [
        Expanded(child: Text('${c['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: unread > 0 ? FontWeight.w800 : FontWeight.w600))),
        const SizedBox(width: 8),
        Text(_when(c['last_message_at']), style: AppUi.caption.copyWith(color: unread > 0 ? AppColors.tealLight : null)),
      ]),
      subtitle: Row(children: [
        // v10.11 (run 1 TK12): no dangling "TSK-00013 · " when there is no message yet
        Expanded(child: Text(
            [if (c['code'] != null && '${c['code']}'.isNotEmpty) '${c['code']}', if (_preview(c).trim().isNotEmpty) _preview(c)].join(' · '),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.caption)),
        if (c['muted'] == true) Padding(padding: const EdgeInsets.only(left: 4), child: Icon(Icons.volume_off_rounded, size: 14, color: AppColors.textMuted)),
        if (unread > 0)
          Container(
            margin: const EdgeInsets.only(left: 6),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(gradient: AppColors.primaryButtonGradient, borderRadius: BorderRadius.circular(999)),
            child: Text(unread > 99 ? '99+' : '$unread', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
          ),
      ]),
    );
  }
}
