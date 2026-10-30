// ═══════════════════════════════════════════════════════════════════════════
// chat_thread_screen.dart — one chat, WhatsApp style (v8, D-90)
//
//   Bubbles (mine right / others left, sender name in groups), ticks
//   ✓ sent · ✓✓ delivered · blue ✓✓ read, reply quotes, long-press:
//   Reply · Who read it · Delete (own, within 15 minutes).
//   Send text, photo, file, voice note (hold-free: tap mic to record, tap
//   send to stop and send), location. Older messages with "before".
//   Opening the chat marks it read on the server. Refreshes every 5 s.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../Services/wf_location_settings.dart';
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_open_temp.dart';
import '../../Services/wf_tasks.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import 'task_detail_screen.dart';
import 'task_widgets.dart';

class ChatThreadScreen extends StatefulWidget {
  /// 26 Oct (stale-data audit): sign-out / wipe — the chat photos kept in memory go too.
  static void clearImageCache() => _ChatImage._cache.clear();

  final String chatId;
  final String title;
  final String? code;
  /// v9.2 (D-92): the one shared chat of a group task (everyone with a part + the giver).
  final bool group;
  /// v10.11 (run 1 TK8): the task this chat is about (when known) — "Open task" in the header.
  final String? taskId;
  /// v10.11 (run 1 TK8): opened from that task's screen, so "Open task" goes back instead of stacking a copy.
  final bool fromTask;
  const ChatThreadScreen({super.key, required this.chatId, required this.title, this.code, this.group = false, this.taskId, this.fromTask = false});

  @override
  State<ChatThreadScreen> createState() => _ChatThreadScreenState();
}

class _ChatThreadScreenState extends State<ChatThreadScreen>
    with WidgetsBindingObserver {  // v10.10 (audit M14): pause polling in background
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _recorder = AudioRecorder();
  List<Map<String, dynamic>> _msgs = [];
  List<Map<String, dynamic>> _members = [];
  bool _muted = false;
  bool _loading = true;
  bool _older = true;
  Map<String, dynamic>? _page;    // Audit (15 Oct): first page as answered (offline-copy note)
  bool _olderFailed = false;
  bool _sending = false;
  bool _recording = false;
  // Phase 1 (17 Oct audit): "Attach" runs once — taken before the online check and the sheet.
  final _attachGuard = WfBusyGuard();
  DateTime? _recStart;
  Map<String, dynamic>? _replyTo;
  Object? _error;
  Timer? _poll;
  bool _badgeDone = false;   // 26 Oct (stale-data audit): the Chats badge is re-read once per open

  @override
  void initState() {
    super.initState();
    _load();
    // v10.5 (audit MEDIUM): only while this chat is on screen and the app is in front
    // v10.10 (audit M14): poll only while the app is in front; paused on
    // inactive/paused and resumed (with an immediate refresh) on resumed.
    WidgetsBinding.instance.addObserver(this);
    _startPoll();
    _scroll.addListener(() {
      if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 80) _loadOlder();
    });
  }

  // v10.10 (audit M14): lifecycle-aware polling.
  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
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
    _recorder.dispose();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    try {
      final j = await WfTasks.messages(widget.chatId);
      final got = WfTasks.rows(j, 'messages');
      if (!mounted) return;
      setState(() {
        // keep older pages already loaded
        final firstNew = got.isEmpty ? null : '${got.first['created_at']}';
        final older = firstNew == null ? <Map<String, dynamic>>[] : _msgs.where((m) => '${m['created_at']}'.compareTo(firstNew) < 0).toList();
        _msgs = [...older, ...got];
        _page = j;
        _members = WfTasks.rows(j, 'members');
        _muted = j['muted'] == true;
        _loading = false;
        _error = null;
        if (!quiet) _older = got.length >= 50;
      });
      if (!quiet) WfTasks.refreshState(force: true);
      // 26 Oct (stale-data audit): opening the chat read it on the server — the Chats badge follows
      // now (a saved offline copy read nothing)
      if (!_badgeDone && j['_cached'] != true) {
        _badgeDone = true;
        unawaited(WfTasks.refreshUnreadChats());
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (!quiet) _error = e;
        _loading = false;
      });
    }
  }

  bool _loadingOlder = false;
  Future<void> _loadOlder() async {
    if (!_older || _loadingOlder || _msgs.isEmpty) return;
    _loadingOlder = true;
    try {
      final j = await WfTasks.messages(widget.chatId, before: '${_msgs.first['created_at']}');
      final got = WfTasks.rows(j, 'messages');
      if (mounted) {
        setState(() {
          _msgs = [...got, ..._msgs];
          _older = got.length >= 50;
          _olderFailed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _olderFailed = true);   // Audit (15 Oct): said, not swallowed
    } finally {
      _loadingOlder = false;
    }
  }

  /// v10.5 (audit MEDIUM): true when sent. A retry of the SAME text keeps its clientRef (never a
  /// second message); the text box is cleared only after the server took it.
  String? _retryKey, _retryRef;
  Future<bool> _send(Future<void> Function(String ref, String? replyTo) fn, {String? key}) async {
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _sending, (v) => setState(() => _sending = v))) return false;
    final ref = key != null && key == _retryKey && _retryRef != null ? _retryRef! : WfApi.newRef();
    _retryKey = key;
    _retryRef = ref;
    try {
      await fn(ref, _replyTo?['id']?.toString());
      _replyTo = null;
      _retryKey = null;
      _retryRef = null;
      await _load(quiet: true);
      if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      return true;
    } catch (e) {
      if (mounted) showError(context, e);
      return false;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendText() async {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    final ok = await _send((ref, reply) => WfTasks.send(widget.chatId, clientRef: ref, text: t, replyTo: reply), key: 'text|$t');
    if (!mounted) return;  // v10.10 (audit M13): _text is disposed with the State
    if (ok && _text.text.trim() == t) _text.clear();
  }

  Future<void> _attach() async {
    if (_sending || !_attachGuard.enter()) return;   // Phase 1 (17 Oct audit): 2 taps opened 2 sheets, 2 GPS fixes
    try {
      await _attachGuarded();
    } finally {
      _attachGuard.exit();
    }
  }

  Future<void> _attachGuarded() async {
    if (!await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback): before picking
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
          ListTile(leading: const Icon(Icons.photo_library_rounded), title: const Text('Photo'), onTap: () => Navigator.pop(ctx, 'gallery')),
          ListTile(leading: const Icon(Icons.insert_drive_file_rounded), title: const Text('File'), onTap: () => Navigator.pop(ctx, 'file')),
          ListTile(leading: const Icon(Icons.location_on_rounded), title: const Text('My location'), onTap: () => Navigator.pop(ctx, 'location')),
        ]))),
      ),
    );
    if (choice == null) return;
    if (choice == 'location') {
      // v10.5 (audit MEDIUM): permission, a time limit and a clear message (it hung or crashed)
      try {
        var perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
          if (mounted) showError(context, const WfApiError(403, 'LOCATION', 'Allow location to share where you are.'));
          return;
        }
        final pos = await Geolocator.getCurrentPosition(
            locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 15)));
        await _send((ref, reply) => WfTasks.send(widget.chatId, clientRef: ref, lat: pos.latitude, lng: pos.longitude, replyTo: reply));
      } catch (_) {
        if (mounted) showError(context, const WfApiError(408, 'LOCATION', 'Could not get your position. Try again in the open.'));
      }
      return;
    }
    Uint8List? bytes;
    String name = 'file';
    // Phase 1 (17 Oct audit): a picker already open answers 'already_active' — not an error to crash on.
    try {
      if (choice == 'file') {
        final r = await FilePicker.platform.pickFiles(withData: true);
        final f = r?.files.single;
        bytes = f?.bytes;
        name = f?.name ?? name;
      } else {
        final x = await ImagePicker().pickImage(source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery, imageQuality: 75, maxWidth: 1920);
        if (x != null) {
          bytes = await x.readAsBytes();
          name = x.name;
        }
      }
    } on PlatformException catch (e) {
      if (e.code != 'already_active' && mounted) {
        showError(context, const WfApiError(400, 'FILE', 'Could not open the picker. Try again.'));
      }
      return;
    }
    if (bytes == null || !mounted) return;
    final b = bytes;
    await _send((ref, reply) => WfTasks.sendFile(widget.chatId, b, name, clientRef: ref, replyTo: reply));
  }

  Future<void> _mic() async {
    if (_recording) {
      final path = await _recorder.stop();
      final secs = DateTime.now().difference(_recStart ?? DateTime.now()).inSeconds;
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() => _recording = false);
      if (path == null || secs < 1) return;
      final bytes = await File(path).readAsBytes();
      _send((ref, reply) => WfTasks.sendFile(widget.chatId, bytes, 'voice.m4a', clientRef: ref, voice: true, durationS: secs, replyTo: reply));
      return;
    }
    if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): before recording
    if (!await _recorder.hasPermission()) {
      if (mounted) showError(context, const WfApiError(403, 'MIC', 'Allow the microphone to record a voice note.'));
      return;
    }
    final dir = await getTemporaryDirectory();
    await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 22050),
        path: '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a');
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() {
      _recording = true;
      _recStart = DateTime.now();
    });
  }

  Future<void> _cancelRecording() async {
    await _recorder.cancel();
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() => _recording = false);
  }

  Future<void> _menu(Map<String, dynamic> m) async {
    final at = DateTime.tryParse('${m['created_at']}');
    final canDelete = m['mine'] == true && m['deleted_at'] == null && at != null && DateTime.now().toUtc().difference(at.toUtc()).inMinutes < 15;
    final a = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListTileTheme(
          iconColor: AppColors.tealLight,
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(children: [
          if (m['deleted_at'] == null) ListTile(leading: const Icon(Icons.reply_rounded), title: const Text('Reply'), onTap: () => Navigator.pop(ctx, 'reply')),
          if (m['mine'] == true) ListTile(leading: const Icon(Icons.done_all_rounded), title: const Text('Who read it'), onTap: () => Navigator.pop(ctx, 'readers')),
          if (canDelete) ListTile(leading: Icon(Icons.delete_outline_rounded, color: AppColors.error), title: const Text('Delete for everyone'), onTap: () => Navigator.pop(ctx, 'delete')),
        ]))),
      ),
    );
    if (a == 'reply') setState(() => _replyTo = m);
    if (a == 'delete') {
      try {
        await WfTasks.deleteMessage(widget.chatId, '${m['id']}');
        await _load(quiet: true);
      } catch (e) {
        if (mounted) showError(context, e);
      }
    }
    if (a == 'readers') {
      try {
        final r = await WfTasks.readers(widget.chatId, '${m['id']}');
        if (!mounted) return;
        await showModalBottomSheet(
          context: context,
          builder: (ctx) => SafeArea(
            child: ListView(shrinkWrap: true, children: [
              Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text('Message info', style: AppUi.title.copyWith(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2))),
              for (final x in r)
                ListTile(
                  leading: Icon(x['read_at'] != null ? Icons.done_all_rounded : x['delivered_at'] != null ? Icons.done_all_rounded : Icons.done_rounded,
                      color: x['read_at'] != null ? AppColors.tealLighter : AppColors.textMuted),
                  title: Text('${x['name']}'),
                  subtitle: Text(x['read_at'] != null ? 'Read ${niceDate(x['read_at'], withTime: true)}'
                      : x['delivered_at'] != null ? 'Delivered ${niceDate(x['delivered_at'], withTime: true)}' : 'Not delivered yet'),
                ),
            ]),
          ),
        );
      } catch (e) {
        if (mounted) showError(context, e);
      }
    }
  }

  Future<void> _toggleMute() async {
    try {
      await WfTasks.mute(widget.chatId, !_muted);
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() => _muted = !_muted);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// v10.11 (run 1 TK8): back to the task (its Comments are a separate place, not copied here).
  void _openTask() {
    if (widget.fromTask) {
      Navigator.of(context).maybePop();
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => TaskDetailScreen(id: widget.taskId!)));
  }

  @override
  Widget build(BuildContext context) {
    final group = _members.length > 2;
    // v10.11 (run 1 TK3): a system line repeated back to back is shown once
    final list = dedupeSystemMessages(_msgs).reversed.toList();
    // v10.11 (run 1 F19): the app's shared banner header instead of a plain AppBar
    return BannerScaffold(
      banner: AppBanner(
        eyebrow: widget.taskId != null ? 'Task chat' : (widget.group || group ? 'Group chat' : 'Chat'),
        title: widget.title,
        subtitle: [
          if (widget.group || _members.length > 2) 'Group chat · ${_members.length} people' else if (widget.code != null) widget.code!,
          if (_members.isNotEmpty) _members.map((m) => '${m['name']}').join(', '),
        ].join(' · '),
        leading: const BannerBackButton(),
        action: Row(mainAxisSize: MainAxisSize.min, children: [
          // v10.11 (run 1 TK8): a way back to the task this chat is about
          if (widget.taskId != null) ...[
            BannerIconButton(icon: Icons.assignment_rounded, tooltip: 'Open task', onTap: _openTask),
            const SizedBox(width: 8),
          ],
          BannerIconButton(icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, tooltip: _muted ? 'Unmute' : 'Mute', onTap: _toggleMute),
        ]),
      ),
      body: Column(children: [
        // Audit (15 Oct): offline copy / older-page failure shown above the list
        if (_error == null && OfflineCopyNote.isOffline(_page))
          Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 0), child: OfflineCopyNote(_page)),
        if (_olderFailed && _error == null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: InkWell(onTap: () { setState(() => _olderFailed = false); _loadOlder(); }, child: Padding(   // Owner (17 Oct): never an error — a quiet note
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text('Older messages show when the phone is connected — tap to load them.', style: AppUi.caption.copyWith(color: AppColors.textMuted)),
            )),
          ),
        // Owner (17 Oct): never an error — a failed refresh keeps the messages; nothing saved yet: AppNoDataYet
        Expanded(child: _error != null && _page == null
              ? AppNoDataYet(what: 'the messages', onRefresh: _load)
              : _loading
                  ? const Center(child: CircularProgressIndicator())
                  : list.isEmpty
                      ? const AppEmptyState(icon: Icons.forum_outlined, title: 'No messages yet', message: 'Say hello — your lead and the admin see this chat.')
                      : ListView.builder(
                          controller: _scroll,
                          reverse: true,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final bubble = _Bubble(chatId: widget.chatId, m: list[i], showSender: group, onLongPress: () => _menu(list[i]));
                            // v10.11 (run 1 TK7): a day line above the first message of each day
                            final at = DateTime.tryParse('${list[i]['created_at']}')?.toLocal();
                            final older = i + 1 < list.length ? DateTime.tryParse('${list[i + 1]['created_at']}')?.toLocal() : null;
                            if (at == null || !startsNewDay(older, at)) return bubble;
                            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_DaySeparator(chatDayLabel(at, DateTime.now())), bubble]);
                          },
                        )),
      ]),
      // the composer stays below the lifted body (not shifted under the list)
      bottomBar: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_replyTo != null)
          Container(
            color: AppColors.cardBg,
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
            child: Row(children: [
              Container(width: 3, height: 36, color: AppColors.tealLight),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${_replyTo!['sender_label']}', style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.tealLight, fontSize: 12.5)),
                  Text('${_replyTo!['body'] ?? _replyTo!['kind']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppUi.caption),
                ]),
              ),
              IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() => _replyTo = null)),
            ]),
          ),
        SafeArea(
          top: false,
          child: Container(
            color: AppColors.cardBg,
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
            child: Row(children: [
              if (_recording) ...[
                IconButton(icon: Icon(Icons.delete_outline_rounded, color: AppColors.error), onPressed: _cancelRecording),
                Icon(Icons.fiber_manual_record_rounded, color: AppColors.error, size: 14),
                const SizedBox(width: 6),
                Expanded(child: Text('Recording… tap send to finish', style: AppUi.body)),
              ] else ...[
                IconButton(icon: Icon(Icons.attach_file_rounded, color: AppColors.textSecondary), onPressed: _sending ? null : _attach),
                Expanded(
                  child: TextField(
                    controller: _text,
                    minLines: 1,
                    maxLines: 5,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Message',
                      isDense: true,
                      filled: true,
                      fillColor: AppColors.surface,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Container(
                width: 44, height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(gradient: AppColors.primaryButtonGradient, shape: BoxShape.circle, boxShadow: AppColors.cyanGlow),
                child: _sending
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : IconButton(
                        icon: Icon(_recording || _text.text.trim().isNotEmpty ? Icons.send_rounded : Icons.mic_rounded, color: Colors.white),
                        onPressed: _recording || _text.text.trim().isEmpty ? _mic : _sendText,
                      ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// v10.11 (run 1 TK7): "Today" / "Yesterday" / "Thu 1 Oct" between days.
class _DaySeparator extends StatelessWidget {
  final String label;
  const _DaySeparator(this.label);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Expanded(child: Divider(color: AppColors.divider)),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(999), border: Border.all(color: AppColors.divider)),
            child: Text(label, style: AppUi.caption.copyWith(fontWeight: FontWeight.w700)),
          ),
          Expanded(child: Divider(color: AppColors.divider)),
        ]),
      );
}

class _Bubble extends StatelessWidget {
  final String chatId;
  final Map<String, dynamic> m;
  final bool showSender;
  final VoidCallback onLongPress;
  const _Bubble({required this.chatId, required this.m, required this.showSender, required this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final kind = '${m['kind']}';
    final time = AppDateFmt.time(DateTime.tryParse('${m['created_at']}') ?? DateTime.now());
    if (kind == 'system') {
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: AppColors.tealDarkLt, borderRadius: BorderRadius.circular(999)),
          child: Text(humanizeDatesIn('${m['body'] ?? ''}'), textAlign: TextAlign.center, style: AppUi.caption.copyWith(color: AppColors.textPrimary)),
        ),
      );
    }
    final mine = m['mine'] == true;
    final deleted = m['deleted_at'] != null;
    Widget content;
    if (deleted) {
      content = Text('This message was deleted', style: TextStyle(fontStyle: FontStyle.italic, color: AppColors.textMuted));
    } else {
      content = switch (kind) {
        'image' => _ChatImage(chatId: chatId, messageId: '${m['id']}'),
        'voice' => _VoiceNote(chatId: chatId, messageId: '${m['id']}', seconds: int.tryParse('${m['duration_s'] ?? 0}') ?? 0,
            mime: '${m['mime'] ?? m['mime_type'] ?? m['file_mime'] ?? ''}', fileName: '${m['file_name'] ?? m['fileName'] ?? ''}'),
        'file' => _FileChip(chatId: chatId, m: m),
        'location' => InkWell(
            onTap: () async {   // v10.5: no Google link — a map app (geo:) or OpenStreetMap
              if (!await launchUrl(WfGeo.mapLink(m['lat'], m['lng']), mode: LaunchMode.externalApplication)) {
                await launchUrl(WfGeo.osmLink(m['lat'], m['lng']), mode: LaunchMode.externalApplication);
              }
            },
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.location_on_rounded, color: AppColors.error),
              const SizedBox(width: 6),
              const Text('Location — tap to open', style: TextStyle(decoration: TextDecoration.underline)),
            ]),
          ),
        _ => const SizedBox.shrink(),
      };
      final body = '${m['body'] ?? ''}';
      if (body.isNotEmpty) {
        content = kind == 'text'
            ? Text(body, style: AppUi.body)
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [content, const SizedBox(height: 4), Text(body, style: AppUi.body)]);
      }
    }
    final ticks = '${m['ticks'] ?? ''}';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 7),
          decoration: BoxDecoration(
            color: mine ? AppColors.tealDarkLt : AppColors.cardBg,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18), topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(mine ? 18 : 4), bottomRight: Radius.circular(mine ? 4 : 18),
            ),
            border: Border.all(color: mine ? AppColors.tealLight.withOpacity(0.18) : AppColors.divider),
            boxShadow: AppColors.cardShadow,
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (showSender && !mine)
              Text('${m['sender_label']}', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: AppColors.tealLight)),
            if (m['reply_text'] != null || m['reply_sender'] != null)
              Container(
                margin: const EdgeInsets.only(top: 2, bottom: 4),
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.05),
                  borderRadius: BorderRadius.circular(6),
                  border: Border(left: BorderSide(color: AppColors.tealLight, width: 3)),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${m['reply_sender'] ?? ''}', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: AppColors.tealLight)),
                  Text('${m['reply_text'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: AppUi.caption),
                ]),
              ),
            content,
            const SizedBox(height: 2),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text(time, style: TextStyle(fontSize: 10.5, color: AppColors.textMuted)),
              if (mine && !deleted) ...[
                const SizedBox(width: 3),
                Icon(ticks == 'sent' ? Icons.done_rounded : Icons.done_all_rounded, size: 15, color: ticks == 'read' ? AppColors.tealLighter : AppColors.textMuted),
              ],
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Photos are fetched with the sign-in token and kept in memory while the app runs.
class _ChatImage extends StatefulWidget {
  final String chatId, messageId;
  const _ChatImage({required this.chatId, required this.messageId});
  static final Map<String, Uint8List> _cache = {};

  @override
  State<_ChatImage> createState() => _ChatImageState();
}

class _ChatImageState extends State<_ChatImage> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _bytes = _ChatImage._cache[widget.messageId];
    if (_bytes == null) _fetch();
  }

  void _fetch() {
    WfTasks.messageFile(widget.chatId, widget.messageId).then((r) {
      _ChatImage._cache[widget.messageId] = r.$1;
      if (mounted) setState(() => _bytes = r.$1);
    }).catchError((_) {
      if (mounted) setState(() => _failed = true);   // Audit (15 Oct): no endless spinner
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes == null && _failed) {
      return InkWell(
        onTap: () { setState(() => _failed = false); _fetch(); },
        child: SizedBox(width: 200, height: 150, child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(Icons.broken_image_outlined, size: 36, color: AppColors.textMuted),
          const SizedBox(height: 4),
          Text('Tap to try again', style: AppUi.caption),
        ])),
      );
    }
    if (_bytes == null) return const SizedBox(width: 200, height: 150, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    return GestureDetector(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
            body: Center(child: InteractiveViewer(child: Image.memory(_bytes!))),
          ))),
      child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(_bytes!, width: 220, fit: BoxFit.cover)),
    );
  }
}

class _FileChip extends StatelessWidget {
  final String chatId;
  final Map<String, dynamic> m;
  const _FileChip({required this.chatId, required this.m});
  static final WfBusyGuard _guard = WfBusyGuard();   // v10.12 (P1 feedback): one file open at a time

  @override
  Widget build(BuildContext context) {
    final size = int.tryParse('${m['file_size'] ?? 0}') ?? 0;
    return InkWell(
      onTap: () async {
        if (!_guard.enter()) return;
        try {
          if (!await OnlineGate.require(context) || !context.mounted) return;   // v10.12 (P1 feedback)
          final (bytes, _) = await WfWait.run(context, () => WfTasks.messageFile(chatId, '${m['id']}'), what: WfWait.downloading);
          // Audit 23 Oct (F4-04): one pruned temp subfolder
          final path = (await WfOpenTemp.fileFor(WfTasks.safeFileName(m['file_name']))).path;   // Phase 0 (audit M4)
          await File(path).writeAsBytes(bytes);
          await OpenFile.open(path);
        } catch (e) {
          if (context.mounted) showError(context, e);
        } finally {
          _guard.exit();
        }
      },
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.insert_drive_file_rounded, color: AppColors.tealLight, size: 30),
        const SizedBox(width: 8),
        Flexible(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${m['file_name'] ?? 'File'}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (size > 0) Text('${(size / 1024).ceil()} KB', style: AppUi.caption),
          ]),
        ),
      ]),
    );
  }
}

/// Contract (15 Oct): a voice note's file extension from its own BYTES (sniffed), else the
/// message's own type / file name — never the HTTP Content-Type. Default '.m4a'.
String voiceNoteExtension(List<int> bytes, {String? mime, String? fileName}) {
  bool at(int o, String tag) => bytes.length >= o + tag.length &&
      List.generate(tag.length, (i) => bytes[o + i]).every((b) => b < 128) &&
      String.fromCharCodes(bytes.sublist(o, o + tag.length)) == tag;
  if (at(4, 'ftyp')) return '.m4a';                                              // MP4 / M4A container
  if (bytes.length >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xF6) == 0xF0) return '.aac';   // ADTS AAC
  if (at(0, 'ADIF')) return '.aac';
  if (at(0, 'OggS')) return '.ogg';
  if (at(0, 'RIFF') && at(8, 'WAVE')) return '.wav';
  if (at(0, 'ID3') || (bytes.length >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0)) return '.mp3';
  final t = '${mime ?? ''} ${fileName ?? ''}'.toLowerCase();
  if (t.contains('aac')) return '.aac';
  if (t.contains('ogg') || t.contains('opus')) return '.ogg';
  if (t.contains('wav')) return '.wav';
  if (t.contains('mpeg') || t.contains('.mp3')) return '.mp3';
  return '.m4a';
}

/// Voice note: downloaded once with the token, then played from the phone.
class _VoiceNote extends StatefulWidget {
  final String chatId, messageId;
  final int seconds;
  final String? mime, fileName;
  const _VoiceNote({required this.chatId, required this.messageId, required this.seconds, this.mime, this.fileName});

  @override
  State<_VoiceNote> createState() => _VoiceNoteState();
}

class _VoiceNoteState extends State<_VoiceNote> {
  final _player = AudioPlayer();
  bool _playing = false;
  bool _loading = false;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  String? _path;

  @override
  void initState() {
    super.initState();
    _dur = Duration(seconds: widget.seconds);
    _player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _playing = s == PlayerState.playing);
    });
    _player.onDurationChanged.listen((d) {
      if (mounted && d > Duration.zero) setState(() => _dur = d);
    });
    _player.onPositionChanged.listen((p) {
      if (mounted) setState(() => _pos = p);
    });
    _player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _pos = Duration.zero);
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) return _player.pause();
    if (_loading) return;   // v10.12 (P1 feedback): duplicate-tap guard
    try {
      // Audit 23 Oct (F4-04): an old copy may have been pruned; download again
      if (_path != null && !File(_path!).existsSync()) _path = null;
      if (_path == null) {
        if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback)
        setState(() => _loading = true);
        final (bytes, _) = await WfTasks.messageFile(widget.chatId, widget.messageId);
        // Contract (15 Oct): play the downloaded bytes; the extension comes from the bytes / message
        // Audit 23 Oct (F4-04): one pruned temp subfolder
        final f = await WfOpenTemp.fileFor(WfTasks.safeFileName('vn_${widget.messageId}${voiceNoteExtension(bytes, mime: widget.mime, fileName: widget.fileName)}'));   // Phase 0 (audit M4)
        await f.writeAsBytes(bytes);
        _path = f.path;
        if (mounted) setState(() => _loading = false);
      }
      await _player.play(DeviceFileSource(_path!));
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showError(context, e);
      }
    }
  }

  String _fmt(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final max = _dur.inMilliseconds <= 0 ? 1.0 : _dur.inMilliseconds.toDouble();
    return SizedBox(
      width: 220,
      child: Row(children: [
        _loading
            ? const SizedBox(width: 36, height: 36, child: Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator(strokeWidth: 2)))
            : IconButton(icon: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: AppColors.tealLight), onPressed: _toggle),
        Expanded(
          child: Slider(
            value: _pos.inMilliseconds.clamp(0, max.toInt()).toDouble(),
            max: max,
            activeColor: AppColors.tealLight,
            onChanged: (v) => _player.seek(Duration(milliseconds: v.toInt())),
          ),
        ),
        Text(_fmt(_playing || _pos > Duration.zero ? _pos : _dur), style: AppUi.caption),
      ]),
    );
  }
}
