// ═════════════════════════════════════════════════════════════════════════════
// WfTasks — Task Manager on our server (v8, D-90, MOBILE_API.md §19)
//
//   /mobile/tasks/*      the employee's tasks (list, detail, create, status,
//                        checklist, files, remind, timer)
//   /mobile/chats/*      WhatsApp-style chats per task / project
//   /mobile/timesheet/*  the daily timesheet
//
// Replaces the old task server (/taskmanager…): nothing
// about tasks goes anywhere but our server (WfServer).
// Shown only when /config.features.tasks (chats, timesheet) is true; a
// 403 MODULE_DISABLED hides the screens again at once.
// ═════════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_auth.dart';
import 'wf_errors.dart';

class WfTasks {
  WfTasks._();

  /// Company has the Task Manager (from /config.features.tasks).
  static final RxBool enabled = false.obs;

  /// Unread chat messages → the Chats tab badge.
  static final RxInt unreadChats = 0.obs;

  /// 17 Oct (owner's design): unread task notifications (heartbeat unreadTaskNotifications; null
  /// = no Task Manager → 0) — the badge on "Task notifications" in the side menu.
  static final RxInt unreadTaskNotifications = 0.obs;

  static void taskNotificationsFromHeartbeat(dynamic v) =>
      unreadTaskNotifications.value = v is int ? v : (int.tryParse('${v ?? ''}') ?? 0);

  /// When a task / chat screen opens: module on/off from /config.features.tasks.
  /// v8.1: no network call — the unread count comes from /heartbeat (fromHeartbeat)
  /// and from the chat list while it is open (20 s poll).
  static Future<void> refreshState({bool force = false}) async {
    final on = await WfFeatures.on('tasks');
    enabled.value = on;
    if (!on) unreadChats.value = 0;
  }

  /// v8.1: POST /heartbeat returns unreadChats (null when the company has no Task Manager).
  static void fromHeartbeat(dynamic v) {
    if (v == null) {
      enabled.value = false;
      unreadChats.value = 0;
      return;
    }
    enabled.value = true;
    unreadChats.value = v is int ? v : int.tryParse('$v') ?? 0;
  }

  // ── low level ─────────────────────────────────────────────────────────────

  static Map<String, dynamic> _json(http.Response r) {
    dynamic j;
    try {
      j = r.body.isEmpty ? {} : jsonDecode(r.body);
    } catch (_) {
      j = {};
    }
    if (r.statusCode >= 200 && r.statusCode < 300) {
      return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{'items': j};
    }
    final code = j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}';
    var msg = j is Map && j['message'] != null ? j['message'].toString() : '';
    if (j is Map && j['message'] is List) msg = (j['message'] as List).join('\n');
    if (code == 'MODULE_DISABLED') {
      enabled.value = false;
      msg = msg.isEmpty ? 'Task Manager is not enabled for your company.' : msg;
    }
    if (msg.isEmpty) {
      msg = switch (r.statusCode) {
        401 => 'Please sign in again.',
        403 => 'You cannot do this.',
        404 => 'Not found.',
        423 => 'Your company account is on hold. Please contact your HR.',
        _ => 'Something went wrong (${r.statusCode}). Please try again.',
      };
    }
    // owner (19 Oct, errors): a server reply — shown only through WfErrors' allow-list.
    throw WfApiError(r.statusCode, code, msg, fromServer: true, referenceId: WfErrors.referenceIn(j));
  }

  /// Run 2 (F36): every task read keeps its last answer; offline (no internet / server not
  /// reachable) the saved copy is shown with '_cached': true instead of "Could not load".
  /// Searches are not kept.
  static Future<Map<String, dynamic>> _get(String path) async {
    // Audit (15 Oct): older chat pages (?before=…) are not kept — only the first page — so prefs stay small.
    final keep = !path.startsWith('/tasks/search') && !(path.startsWith('/chats/') && path.contains('before='));
    final key = 'wf_tasks_cache_$path';
    await _dropPagedCacheOnce();
    try {
      final j = _json(await WfApi.get(path));
      if (keep) {
        // Audit (15 Oct): the saved time goes with the copy so screens can say "last updated …".
        try { await (await SharedPreferences.getInstance()).setString(key, jsonEncode({...j, '_savedAt': DateTime.now().toIso8601String()})); } catch (_) {}
      }
      return j;
    } on SocketException {
      return await _saved(key) ?? (throw const SocketException('offline'));
    } on TimeoutException {
      return await _saved(key) ?? (throw const SocketException('offline'));
    } on http.ClientException {
      return await _saved(key) ?? (throw const SocketException('offline'));
    }
  }

  static bool _pagedCleaned = false;
  // Audit (15 Oct): one-time clean-up of chat-page copies saved by older builds.
  static Future<void> _dropPagedCacheOnce() async {
    if (_pagedCleaned) return;
    _pagedCleaned = true;
    try {
      final p = await SharedPreferences.getInstance();
      if (p.getBool('wf_tasks_cache_paged_cleaned') == true) return;
      for (final k in p.getKeys().where((k) => k.startsWith('wf_tasks_cache_/chats/') && k.contains('before=')).toList()) {
        await p.remove(k);
      }
      await p.setBool('wf_tasks_cache_paged_cleaned', true);
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> _saved(String key) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key);
      if (raw == null) return null;
      return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true};
    } catch (_) {
      return null;
    }
  }
  static Future<Map<String, dynamic>> _post(String path, [Object? body]) async => _json(await WfApi.post(path, body ?? {}));
  static Future<Map<String, dynamic>> _put(String path, [Object? body]) async => _json(await WfApi.put(path, body ?? {}));

  static String _q(Map<String, String?> q) {
    final parts = q.entries.where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}').toList();
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  /// Audit 2: lists come as bare arrays (wrapped as `items` by _json) or under [key]; anything
  /// that is not a list of maps is skipped instead of throwing.
  static List<Map<String, dynamic>> rows(Map<String, dynamic> j, [String key = 'items']) {
    final l = j[key];
    return l is List ? [for (final e in l) if (e is Map) Map<String, dynamic>.from(e)] : <Map<String, dynamic>>[];
  }

  /// Phase 0 (17 Oct audit M4): a downloaded file's name (from the server or another user) is
  /// reduced to a plain file name — no folders, no "..", no control characters — so it can never
  /// be written outside the temporary folder (for example over the app's settings file).
  static String safeFileName(Object? raw, {String fallback = 'file'}) {
    var n = '${raw ?? ''}'.replaceAll('\\', '/').split('/').last;
    n = n.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
    while (n.startsWith('.')) {
      n = n.substring(1);
    }
    if (n.isEmpty) return fallback;
    if (n.length > 120) {
      final dot = n.lastIndexOf('.');
      final ext = dot > 0 && n.length - dot <= 10 ? n.substring(dot) : '';
      n = n.substring(0, 120 - ext.length) + ext;
    }
    return n;
  }

  /// Company-local "YYYY-MM-DDTHH:mm" (what the server expects for dueAt).
  static String localDue(DateTime d) => DateFormat("yyyy-MM-dd'T'HH:mm").format(d);
  static String day(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  static Future<Map<String, dynamic>> _multipart(String path, Uint8List bytes, String fileName, Map<String, String> fields) async {
    if (bytes.length > 15 * 1024 * 1024) throw const WfApiError(413, 'FILE_TOO_LARGE', 'The file must be 15 MB or smaller.');
    final h = await WfAuth.headers();
    h.remove('Content-Type');
    final req = http.MultipartRequest('POST', Uri.parse('${WfApi.base}$path'))
      ..headers.addAll(h)
      ..fields.addAll(fields);
    req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: fileName));
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 120))).timeout(const Duration(seconds: 120));
    } on TimeoutException {
      throw const SocketException('timeout');
    } on http.ClientException catch (e) {
      throw SocketException(e.message);
    }
    return _json(r);
  }

  static Future<(Uint8List, String)> download(String path) async {
    final r = await WfApi.get(path);
    if (r.statusCode != 200) _json(r);
    return (r.bodyBytes, r.headers['content-type'] ?? 'application/octet-stream');
  }

  // ── tasks ────────────────────────────────────────────────────────────────
  /// {tiles:{open, overdue, due_today, stuck, done_week, onTimeRate}, followUp, unreadMessages, …}
  static Future<Map<String, dynamic>> summary() => _get('/tasks/summary');

  /// {employeeId, canAssignOthers, people:[{id, code, full_name}], teams, projects:[{id, code, name}], stages, categories, unreadMessages}
  static Future<Map<String, dynamic>> options() => _get('/tasks/options');

  /// status: open|todo|in_progress|on_hold|done|cancelled; due: overdue|today|week|stuck
  /// v10.11 (run 1 TK4): done: week = the tasks the summary's tiles.done_week counts
  static Future<List<Map<String, dynamic>>> list({String? status, String? due, String? done, bool mine = false, String? q,
          String? projectId, String? parentId, bool topLevel = false, bool watching = false, bool blocked = false}) async =>
      rows(await _get('/tasks${_q({
        'status': status, 'due': due, 'done': done, 'mine': mine ? 'true' : null, 'q': q, 'projectId': projectId, 'parentId': parentId,
        'topLevel': topLevel ? 'true' : null, 'watching': watching ? 'true' : null, 'blocked': blocked ? 'true' : null,
      })}'));

  static Future<Map<String, dynamic>> get(String id) => _get('/tasks/$id');

  /// Returns {created:[{id, code}], duplicate}. Keep [clientRef] for re-sends of the same draft.
  static Future<Map<String, dynamic>> create({
    required String clientRef, required String title, required String description, required String priority,
    required DateTime due, required List<String> assigneeIds, bool shared = false, String? projectId, List<String> checklist = const [],
    DateTime? start, String? parentId, String? milestoneId, Map<String, dynamic>? custom,
  }) =>
      _post('/tasks', {
        'clientRef': clientRef, 'title': title, 'description': description, 'priority': priority, 'dueAt': localDue(due),
        'assigneeIds': assigneeIds, 'shared': assigneeIds.length > 1 && shared, 'projectId': projectId, 'checklist': checklist,
        'startAt': start == null ? null : localDue(start), 'parentId': parentId, 'milestoneId': milestoneId,
        if (custom != null && custom.isNotEmpty) 'custom': custom,
      });

  // ── v9 (D-91): project-management features, MOBILE_API.md §19.4–19.5 ──────
  static Future<Map<String, dynamic>> watch(String id, bool on) => _post('/tasks/$id/watch', {'on': on});

  /// [{id, author_label, body, mentions, files[{id,name,type,size}], created_at, edited_at, deleted_at, mine, canEdit, canDelete, edits}]
  static Future<List<Map<String, dynamic>>> comments(String id) async => rows(await _get('/tasks/$id/comments'));

  /// Multipart when there are files (≤ 10, 15 MB each); mentions = [{type:'employee', id}].
  static Future<Map<String, dynamic>> addComment(String id, {required String clientRef, required String body,
      List<Map<String, String>> mentions = const [], List<(Uint8List, String)> files = const []}) async {
    if (files.isEmpty) {
      return _post('/tasks/$id/comments', {'body': body, 'mentions': mentions, 'clientRef': clientRef});
    }
    if (files.length > 10) throw const WfApiError(400, 'TOO_MANY_FILES', 'Attach at most 10 files.');
    for (final f in files) {
      if (f.$1.length > 15 * 1024 * 1024) throw WfApiError(413, 'FILE_TOO_LARGE', '${f.$2} is larger than 15 MB.');
    }
    final h = await WfAuth.headers();
    h.remove('Content-Type');
    final req = http.MultipartRequest('POST', Uri.parse('${WfApi.base}/tasks/$id/comments'))
      ..headers.addAll(h)
      ..fields['body'] = body
      ..fields['mentions'] = jsonEncode(mentions)
      ..fields['clientRef'] = clientRef;
    for (final f in files) {
      req.files.add(http.MultipartFile.fromBytes('files', f.$1, filename: f.$2));
    }
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 180))).timeout(const Duration(seconds: 180));
    } on TimeoutException {
      throw const SocketException('timeout');
    } on http.ClientException catch (e) {
      throw SocketException(e.message);
    }
    return _json(r);
  }

  static Future<Map<String, dynamic>> editComment(String id, String commentId, String body) => _put('/tasks/$id/comments/$commentId', {'body': body});
  static Future<Map<String, dynamic>> deleteComment(String id, String commentId) => _post('/tasks/$id/comments/$commentId/delete');
  static Future<(Uint8List, String)> commentFile(String id, String commentId, String fileId) => download('/tasks/$id/comments/$commentId/files/$fileId');

  /// Newest first: [{kind: change|comment|file|time, at, who, action, detail}]
  static Future<List<Map<String, dynamic>>> activity(String id) async => rows(await _get('/tasks/$id/activity'));

  /// My reminders on the task: [{id, remind_at, remind_local, note, sent_at, cancelled_at, created_at}]
  static Future<List<Map<String, dynamic>>> reminders(String id) async => rows(await _get('/tasks/$id/reminders'));
  static Future<Map<String, dynamic>> addReminder(String id, DateTime at, {String? note}) =>
      _post('/tasks/$id/reminders', {'remindAt': localDue(at), 'note': note});
  static Future<Map<String, dynamic>> cancelReminder(String id, String reminderId) => _post('/tasks/$id/reminders/$reminderId/cancel');

  /// Active task custom fields [{id, name, name_ar, field_type, options[], required, project_id}]
  static Future<List<Map<String, dynamic>>> fields({String? projectId}) async => rows(await _get('/tasks/fields/list${_q({'projectId': projectId})}'));

  /// Active task templates [{id, code, name, description, body}]
  static Future<List<Map<String, dynamic>>> templates() async => rows(await _get('/tasks/templates/list'));
  static Future<Map<String, dynamic>> useTemplate(String templateId, {required DateTime due, DateTime? start,
      required List<String> assigneeIds, bool shared = false, String? projectId, String? clientRef}) =>
      _post('/tasks/templates/$templateId/use', {
        // v10.6 (§24): a re-send with the same clientRef returns the first tasks (duplicate: true)
        if (clientRef != null) 'clientRef': clientRef,
        'dueAt': localDue(due), 'startAt': start == null ? null : localDue(start), 'assigneeIds': assigneeIds,
        'shared': assigneeIds.length > 1 && shared, 'projectId': projectId,
      });

  /// v9.3 (D-93, §19.7): {period, previous, weights, minTasks, isLead, me, team, kpis, findings, attention, trend}
  static Future<Map<String, dynamic>> performance({String period = 'month'}) => _get('/tasks/performance/me${_q({'period': period})}');

  /// {tasks[], projects[], comments[], files[], people[]} — at least 2 characters.
  static Future<Map<String, dynamic>> search(String q) => _get('/tasks/search/all${_q({'q': q})}');

  // Audit (15 Oct): the whole answer (keeps '_cached' / '_savedAt' for the offline note).
  static Future<Map<String, dynamic>> notificationSettingsPage() => _get('/tasks/notifications/settings');
  static Future<List<Map<String, dynamic>>> saveNotificationSettings(List<Map<String, dynamic>> prefs) async =>
      rows(await _put('/tasks/notifications/settings', {'prefs': prefs}));

  /// start · hold · resume · done · cancel · reopen
  static Future<Map<String, dynamic>> move(String id, String action, {String? note, String? proofFileId, double? lat, double? lng}) =>
      _post('/tasks/$id/status/$action', {'note': note, 'proofFileId': proofFileId, 'lat': lat, 'lng': lng});

  static Future<Map<String, dynamic>> checklistAdd(String id, String text) => _post('/tasks/$id/checklist', {'add': text});
  static Future<Map<String, dynamic>> checklistToggle(String id, String itemId) => _post('/tasks/$id/checklist', {'toggle': itemId});
  static Future<Map<String, dynamic>> attach(String id, Uint8List bytes, String fileName) => _multipart('/tasks/$id/files', bytes, fileName, const {});
  static Future<(Uint8List, String)> file(String id, String fileId) => download('/tasks/$id/files/$fileId');
  static Future<Map<String, dynamic>> remind(String id, {String kind = 'update', String? text}) => _post('/tasks/$id/remind', {'kind': kind, 'text': text});
  static Future<Map<String, dynamic>> timer(String id, bool start) => _post('/tasks/$id/timer', {'action': start ? 'start' : 'pause'});

  // ── chats ────────────────────────────────────────────────────────────────
  /// {chats:[{id, kind, code, title, last_message_at, last_sender, last_kind, last_text, last_deleted, unread, muted, members, task_id, project_id}]}
  static Future<Map<String, dynamic>> chats({String? q, bool unreadOnly = false}) =>
      _get('/chats${_q({'q': q, 'unread': unreadOnly ? 'true' : null})}');

  /// Pure (26 Oct, stale-data audit): the Chats badge from a GET /chats reply (muted chats are not
  /// counted, as the server's badge); null for a saved offline copy ('_cached') — an old count
  /// must not replace the live one.
  static int? unreadOfChats(Map<String, dynamic> j) {
    if (j['_cached'] == true) return null;
    return rows(j, 'chats').fold<int>(0, (n, c) => c['muted'] == true ? n : n + (int.tryParse('${c['unread'] ?? 0}') ?? 0));
  }

  /// 26 Oct (stale-data audit): a chat was read — the Chats badge follows now (not at the next
  /// heartbeat). Quiet: offline or a failure keeps the badge as it is.
  static Future<void> refreshUnreadChats() async {
    try {
      final n = unreadOfChats(await chats());
      if (n != null) unreadChats.value = n;
    } catch (_) {}
  }

  /// {chat, member, muted, members, messages:[oldest … newest]}. [before] = created_at of the oldest message shown.
  static Future<Map<String, dynamic>> messages(String chatId, {String? before, int limit = 50}) =>
      _get('/chats/$chatId/messages${_q({'before': before, 'limit': '$limit'})}');

  static Future<Map<String, dynamic>> send(String chatId, {required String clientRef, String? text, String? replyTo, double? lat, double? lng}) =>
      _post('/chats/$chatId/messages', {
        'kind': lat != null ? 'location' : 'text', 'body': text, 'replyTo': replyTo, 'lat': lat, 'lng': lng, 'clientRef': clientRef,
      });

  static Future<Map<String, dynamic>> sendFile(String chatId, Uint8List bytes, String fileName,
      {required String clientRef, bool voice = false, int? durationS, String? caption, String? replyTo}) =>
      _multipart('/chats/$chatId/files', bytes, fileName, {
        'clientRef': clientRef,
        if (voice) 'voice': 'true',
        if (durationS != null) 'durationS': '$durationS',
        if (caption != null && caption.isNotEmpty) 'body': caption,
        if (replyTo != null) 'replyTo': replyTo,
      });

  static Future<(Uint8List, String)> messageFile(String chatId, String messageId) => download('/chats/$chatId/messages/$messageId/file');
  static Future<List<Map<String, dynamic>>> readers(String chatId, String messageId) async =>
      rows(await _get('/chats/$chatId/messages/$messageId/readers'));
  static Future<Map<String, dynamic>> deleteMessage(String chatId, String messageId) => _post('/chats/$chatId/messages/$messageId/delete');
  static Future<Map<String, dynamic>> mute(String chatId, bool muted) => _post('/chats/$chatId/mute', {'muted': muted});

  /// The URL of a chat file with the sign-in token (audioplayers streams it).
  static Future<(String, Map<String, String>)> fileUrl(String chatId, String messageId) async =>
      ('${WfApi.base}/chats/$chatId/messages/$messageId/file', await WfAuth.headers());

  // ── timesheet ────────────────────────────────────────────────────────────
  /// {employee, days:[{work_date, status, minutes, clocked_minutes, returned_by_label, return_note}], entries:[…], running}
  static Future<Map<String, dynamic>> timesheet(DateTime from, DateTime to) => _get('/timesheet${_q({'from': day(from), 'to': day(to)})}');

  /// Phase 1 (17 Oct audit): [clientRef] is made once per entry and sent again on a retry, so the
  /// server can drop a duplicate (it ignores the key until then).
  static Future<Map<String, dynamic>> addWork({required DateTime date, required String kind, String? taskId, required int minutes, String? note,
          required String clientRef}) =>
      _post('/timesheet/entries', {'date': day(date), 'kind': kind, 'taskId': taskId, 'minutes': minutes, 'note': note, 'clientRef': clientRef});

  static Future<Map<String, dynamic>> removeWork(String entryId) => _put('/timesheet/entries/$entryId', {'remove': true});
  static Future<Map<String, dynamic>> submitDay(DateTime date, {String? note}) => _post('/timesheet/submit', {'date': day(date), 'note': note});
}

/// Labels shared by the task screens.
const kTaskStatus = {'todo': 'To do', 'in_progress': 'In progress', 'on_hold': 'On hold', 'done': 'Done', 'cancelled': 'Cancelled'};
const kTaskPriority = {'low': 'Low', 'medium': 'Medium', 'high': 'High', 'urgent': 'Urgent'};
const kWorkKinds = {'task': 'Task', 'meeting': 'Meeting', 'travel': 'Travel', 'training': 'Training', 'admin': 'Admin work', 'other': 'Other'};

String hm(dynamic minutes) {
  final m = int.tryParse('${minutes ?? 0}') ?? 0;
  return '${m ~/ 60}:${(m % 60).toString().padLeft(2, '0')}';
}

// ── v10.11 (test run 1): pure helpers for the task / timesheet / chat screens ──

/// "Clocked in" minutes for [day] on My timesheet (TK1). The server counts only
/// closed attendance sessions, so it says 0:00 while the employee is clocked in.
/// The phone adds the open session (from its clock-in, clipped to [day] and [now]).
/// Never adds the two up: the larger wins, so a server that later counts the open
/// session too is not doubled. null = nothing to show ("–").
// Audit (15 Oct): no longer used by My timesheet (the server now counts today's open session);
// kept because tests use it.
int? liveClockedMinutes({required dynamic serverMinutes, required DateTime day, DateTime? clockIn,
    required bool clockedIn, required DateTime now}) {
  final server = serverMinutes == null ? null : int.tryParse('$serverMinutes');
  var open = 0;
  if (clockedIn && clockIn != null) {
    final start = DateTime(day.year, day.month, day.day);
    final end = start.add(const Duration(days: 1));
    final from = clockIn.isAfter(start) ? clockIn : start;
    final to = now.isBefore(end) ? now : end;
    if (to.isAfter(from)) open = to.difference(from).inMinutes;
  }
  if (server == null && open == 0) return null;
  final s = server ?? 0;
  return s > open ? s : open;
}

/// Add work (timesheet) check — the message shown under the sheet, null = OK (TK5).
String? addWorkError({required String kind, String? taskId, required int minutes, required String note}) {
  if (minutes <= 0) return 'Choose how long you worked.';
  if (kind == 'task' && (taskId == null || taskId.isEmpty)) return 'Choose the task.';
  if (kind != 'task' && note.trim().isEmpty) return 'Write what you did.';
  return null;
}

/// The same system line twice in a row ("The task is overdue …") is shown once (TK3).
List<Map<String, dynamic>> dedupeSystemMessages(List<Map<String, dynamic>> msgs) {
  final out = <Map<String, dynamic>>[];
  for (final m in msgs) {
    final prev = out.isEmpty ? null : out.last;
    if (prev != null && m['kind'] == 'system' && prev['kind'] == 'system' && '${m['body']}' == '${prev['body']}') continue;
    out.add(m);
  }
  return out;
}

DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

/// Chat day separator label: Today · Yesterday · Thu 1 Oct · 1 Oct 2025 (TK7).
String chatDayLabel(DateTime d, DateTime now) {
  final diff = _dayOf(now).difference(_dayOf(d)).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (d.year == now.year) return DateFormat('EEE dd MMM').format(d);
  return DateFormat('dd MMM yyyy').format(d);
}

/// True when [cur] starts a new day after [prev] (local time). [prev] null = first message.
bool startsNewDay(DateTime? prev, DateTime cur) => prev == null || _dayOf(prev.toLocal()) != _dayOf(cur.toLocal());

/// Server text with raw "2026-10-10 16:21" / "2026-10-10T16:21" / "2026-10-10" → "10 Oct 2026, 04:21 PM" / "10 Oct 2026" (TK11/TK12).
String humanizeDatesIn(String text, {DateTime? now}) {
  var s = text.replaceAllMapped(RegExp(r'\b(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::\d{2}(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?\b'), (m) {
    final d = DateTime.tryParse(m.group(0)!.replaceFirst(' ', 'T'));
    if (d == null) return m.group(0)!;
    final l = m.group(6) != null ? d.toLocal() : d;
    return AppDateFmt.dateTime(l);
  });
  s = s.replaceAllMapped(RegExp(r'\b(\d{4})-(\d{2})-(\d{2})\b'), (m) {
    final d = DateTime.tryParse(m.group(0)!);
    return d == null ? m.group(0)! : DateFormat('dd MMM yyyy').format(d);
  });
  return s;
}

/// "3 task(s)" → "3 tasks", "1 task(s)" → "1 task", "2 person(s)" → "2 people" (TK4).
String tidyPlurals(String text) {
  var s = text.replaceAllMapped(RegExp(r'\b(\d+)(\s+)person\(s\)'), (m) => '${m[1]}${m[2]}${m[1] == '1' ? 'person' : 'people'}');
  s = s.replaceAllMapped(RegExp(r'\b(\d+)(\s+)(\w+)\(s\)'), (m) => '${m[1]}${m[2]}${m[3]}${m[1] == '1' ? '' : 's'}');
  return s.replaceAll('person(s)', 'people').replaceAllMapped(RegExp(r'(\w+)\(s\)'), (m) => '${m[1]}s');
}

/// A performance finding meant for a lead ("0 person(s) have 3 or more overdue") is
/// not shown on an employee's own page, and a lead's team line with 0 people is dropped (TK4).
bool showFinding(Map<String, dynamic> f, {required bool isLead}) {
  final t = '${f['title'] ?? ''} ${f['detail'] ?? ''}';
  final team = RegExp(r'person\(s\)|\bpeople\b|\bpersons?\b|\bteam\b', caseSensitive: false).hasMatch(t);
  if (!team) return true;
  if (!isLead) return false;
  return !RegExp(r'^\s*0\s+(person|people)', caseSensitive: false).hasMatch('${f['title'] ?? ''}');
}

/// "2026-10-01" – "2026-10-10" → "1 – 10 Oct 2026" (TK4).
String periodRangeText(dynamic from, dynamic to) {
  final a = DateTime.tryParse('${from ?? ''}'), b = DateTime.tryParse('${to ?? ''}');
  if (a == null || b == null) return [if (from != null) '$from', if (to != null) '$to'].join(' – ');
  if (a.year == b.year && a.month == b.month) return '${a.day.toString().padLeft(2, '0')} – ${DateFormat('dd MMM yyyy').format(b)}';
  if (a.year == b.year) return '${DateFormat('dd MMM').format(a)} – ${DateFormat('dd MMM yyyy').format(b)}';
  return '${DateFormat('dd MMM yyyy').format(a)} – ${DateFormat('dd MMM yyyy').format(b)}';
}

/// Activity field key → label ("due_at" → "Due", "assignees" → "People") (TK11).
String activityFieldLabel(String key) {
  const known = {
    'due': 'Due', 'due_at': 'Due', 'start': 'Start', 'start_at': 'Start', 'status': 'Status', 'priority': 'Priority',
    'title': 'Title', 'description': 'Description', 'assignees': 'People', 'project': 'Project', 'project_id': 'Project',
    'milestone': 'Milestone', 'parent': 'Parent task', 'watchers': 'Followers', 'stage': 'Stage', 'category': 'Category',
  };
  final k = known[key];
  if (k != null) return k;
  final words = key.replaceAll('_', ' ').trim();
  return words.isEmpty ? key : '${words[0].toUpperCase()}${words.substring(1)}';
}

/// Activity action → words ("auto_time" → "time recorded automatically") (TK11).
String activityActionLabel(String action) => switch (action) {
      'auto_time' => 'time recorded automatically',
      'manual_time' => 'time added',
      _ => action.replaceAll('_', ' '),
    };

/// Run 2 (F22): the running task clock as a timesheet row for [day]. The server writes an entry
/// only when the clock stops (Hold / Done), so a running task showed "This day 0:00 · Nothing
/// recorded". Returns null when the day already has a running entry from the server, the task
/// is not running, or it did not run on [day]. Minutes are clipped to [day] and [now].
Map<String, dynamic>? runningTimesheetEntry({required dynamic running, required List<Map<String, dynamic>> dayEntries,
    required DateTime day, required DateTime now}) {
  if (running is! Map) return null;
  if (dayEntries.any((e) => e['running'] == true)) return null;
  final started = DateTime.tryParse('${running['started_at'] ?? ''}')?.toLocal();
  final start = DateTime(day.year, day.month, day.day);
  final end = start.add(const Duration(days: 1));
  if (started != null && !started.isBefore(end)) return null;
  if (started == null && !(now.isAfter(start) && now.isBefore(end))) return null;
  final from = started == null || started.isBefore(start) ? start : started;
  final to = now.isBefore(end) ? now : end;
  return {
    'kind': 'task',
    'running': true,
    'source': 'auto',
    'task_code': running['code'] ?? running['task_code'],
    'task_title': running['title'] ?? running['task_title'] ?? '',
    'started_at': started == null ? null : from.toIso8601String(),
    'minutes': started == null || !to.isAfter(from) ? 0 : to.difference(from).inMinutes,
  };
}
