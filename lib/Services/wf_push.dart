// ═════════════════════════════════════════════════════════════════════════════
// wf_push.dart — push messages from Work-Force (FCM data messages; contract agreed 17 Oct).
//
//   data: { v: "1", type, id, at, employeeId, payload: "{...}" }   (all strings)
//
// • Commands (SIGN_OUT, WIPE, SESSION_CLOSED, SYNC_NOW, RELOAD_CONFIG, SEND_LOGS, UPDATE_APP) run
//   exactly like the heartbeat's — the SAME command id is used in both, so it runs once
//   ([WfCommandSeen]). With the app closed they run in the background (recording stops at once;
//   the sign-out / local close finishes when the app is opened).
// • NOTIFY = the employee inbox: shown on the phone; a tap opens the inbox.
// • A push for another employee, or an older/newer shape than we understand, is ignored. The
//   heartbeat stays as the backup for everything.
// The live Play Store app is never reached: Work-Force sends only to tokens this app registered.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_background_sync.dart';
import 'wf_outbox.dart';
import 'wf_refresh.dart';
import 'wf_session_end.dart';
import 'wf_shift_clock.dart';

/// Commands already run (push and heartbeat share the id) — the last 100.
class WfCommandSeen {
  WfCommandSeen._();
  static const String kSeen = 'wf_commands_seen';

  /// Pure: is [id] in [seen]?
  static bool contains(List<String> seen, String id) => id.isNotEmpty && seen.contains(id);

  /// true the first time [id] is claimed (empty id = no dedupe → always true).
  static Future<bool> claim(String? id) async {
    if (id == null || id.isEmpty) return true;
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final l = p.getStringList(kSeen) ?? <String>[];
      if (l.contains(id)) return false;
      l.add(id);
      await p.setStringList(kSeen, l.length > 100 ? l.sublist(l.length - 100) : l);
      return true;
    } catch (_) {
      return true;
    }
  }
}

class WfPush {
  WfPush._();

  static const Set<String> commands = {
    'SIGN_OUT', 'WIPE', 'SESSION_CLOSED', 'SYNC_NOW', 'RELOAD_CONFIG', 'SEND_LOGS', 'UPDATE_APP', 'SIGNED_IN_ELSEWHERE',
    'REFRESH',   // owner (17 Oct): HR changed something — {topics:[…]}
  };
  static const String _channel = 'wf_inbox';
  static const String payloadPrefix = 'inbox:';

  /// Pure: the parsed message, or null when it is not a v1 Work-Force push for [myEmployeeId].
  static ({String type, String id, Map<String, dynamic> payload})? parse(Map<String, dynamic> data, String? myEmployeeId) {
    if ('${data['v'] ?? ''}' != '1') return null;
    final type = '${data['type'] ?? ''}'.trim().toUpperCase();
    if (type.isEmpty) return null;
    final emp = '${data['employeeId'] ?? ''}'.trim();
    if (emp.isEmpty || myEmployeeId == null || myEmployeeId.isEmpty || emp != myEmployeeId) return null;
    Map<String, dynamic> payload = const {};
    try {
      final raw = data['payload'];
      if (raw is String && raw.isNotEmpty) payload = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
    return (type: type, id: '${data['id'] ?? ''}', payload: payload);
  }

  static Future<String?> _myEmployeeId() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final v = p.getString('wf_employee_id');
      if (v != null && v.isNotEmpty) return v;
    } catch (_) {}
    return WfIds.employeeId;
  }

  /// Handles one push. [background] = no screen (FCM background isolate).
  /// Returns true when it was a Work-Force push (handled or deduped).
  static Future<bool> handle(Map<String, dynamic> data, {required bool background}) async {
    // 21 Oct (iPhone): on iOS the FCM background handler can run in the SCREEN isolate — it must
    // not mark that isolate "no screen" for good (later server replies were then parked as a
    // pending sign-out instead of being handled on screen)
    if (background && !WfBackgroundSync.hasScreen) WfBackgroundSync.inBackground = true;
    final m = parse(data, await _myEmployeeId());
    if (m == null) return false;
    if (commands.contains(m.type)) {
      if (!await WfCommandSeen.claim(m.id)) return true;   // the heartbeat already ran it
      debugPrint('📨 [PUSH] command ${m.type}');
      if (m.type == 'SYNC_NOW' && background) {
        try { await WfOutbox.syncAll(); } catch (_) {}   // awaited: the isolate may end afterwards
        return true;
      }
      // push audit (20 Oct): with no screen the reload is awaited — handleCommand starts it
      // unawaited, and the FCM background isolate could end before /config was saved
      if (background && (m.type == 'REFRESH' || m.type == 'RELOAD_CONFIG')) {
        final topics = m.type == 'REFRESH' ? WfRefresh.topicsOf(m.payload) : WfRefresh.configTopics;
        try { await WfRefresh.apply(topics, source: 'push'); } catch (_) {}
        // 26 Oct (stale-data audit): this isolate has no screens — the open app replays it on resume
        if (!WfBackgroundSync.hasScreen) await keepForResume(topics);
        // the new shift end is saved before the isolate ends (the /config load re-arms unawaited)
        if (WfRefresh.matches(topics, WfRefresh.configTopics)) {
          try { await WfShiftClock.arm(); } catch (_) {}
        }
        return true;
      }
      await WfApi.handleCommand(m.type, {...m.payload, 'id': m.id, 'source': 'push'});
      return true;
    }
    if (m.type == 'NOTIFY') {
      // prod v1.9.0 (Work-Force 21 Oct): an approval sends NOTIFY + REFRESH by design; only NOTIFY is
      // shown, and once per inbox row (a repeat push / heartbeat copy is not shown or counted again)
      if (!await WfCommandSeen.claim(notifyKey(m.id, m.payload))) return true;
      // server batch: account_deactivated / app_access_off / password_reset_by_admin /
      // phone_revoked come just before SIGN_OUT — their text is what the sign-in screen says
      await WfSessionEnd.noteNotice(m.payload['event']?.toString(), m.payload['body']?.toString());
      // 22 Oct (iPhone): a push with an APNs alert was already shown by iOS — no second banner
      if (data['_wf_system_shown'] != '1') await _show(m.id, m.payload, background: background);
      // push audit (20 Oct): the bell follows at once on screen (the next heartbeat sets the exact count)
      if (!background && shows(m.payload)) WfInbox.unread.value = WfInbox.unread.value + 1;
      // owner (17 Oct): a decision / payslip / correction notice also refreshes what it is about
      final topic = WfRefresh.topicOfNotice(m.payload['event']?.toString(), m.payload['refType']?.toString());
      if (topic != null) {
        await WfRefresh.apply({topic}, source: 'NOTIFY');
        // 26 Oct (stale-data audit): no screen here — the open app replays it on resume
        if (background && !WfBackgroundSync.hasScreen) await keepForResume({topic});
      }
      return true;
    }
    return true;   // a newer type this build does not know: ignored (the heartbeat / inbox has it)
  }

  // ── 26 Oct (stale-data audit): a refresh run with no screen (FCM background isolate) reached no
  // open screen, and the heartbeat skips the same command id — it is kept and replayed on resume ──
  static const String kPendingTopics = 'wf_refresh_pending_topics';

  /// Pure: [saved] plus [add] — trimmed, lower-case, de-duplicated, first-seen order kept.
  static List<String> mergeTopics(List<String>? saved, Iterable<String> add) {
    final out = <String>[];
    for (final t in [...?saved, ...add]) {
      final k = t.trim().toLowerCase();
      if (k.isNotEmpty && !out.contains(k)) out.add(k);
    }
    return out;
  }

  /// Saves [topics] for the open app (merged with any still waiting).
  static Future<void> keepForResume(Set<String> topics) async {
    if (topics.isEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      await p.setStringList(kPendingTopics, mergeTopics(p.getStringList(kPendingTopics), topics));
    } catch (_) {}
  }

  /// The topics kept by [keepForResume], cleared (empty = none waiting).
  static Future<Set<String>> takePending() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final l = p.getStringList(kPendingTopics);
      if (l == null) return const {};
      await p.remove(kPendingTopics);
      return mergeTopics(l, const []).toSet();
    } catch (_) {
      return const {};
    }
  }

  /// push audit (20 Oct): the tap handler of the open app (set by FcmService). The plugin keeps
  /// only the LAST initialize() handler — initialising here without it made every later tap
  /// (inbox, CRM, surveys) do nothing while the app stayed open.
  static Future<void> Function(String? payload)? onTap;

  /// Pure: the dedupe key of a shown NOTIFY — its inbox row id, else the push id ('' = no dedupe).
  static String notifyKey(String id, Map<String, dynamic> p) {
    final inbox = '${p['inboxId'] ?? ''}'.trim();
    final k = inbox.isNotEmpty ? inbox : id.trim();
    return k.isEmpty ? '' : 'notify:$k';
  }

  /// Pure: a NOTIFY with neither title nor body is not shown (it is still in the inbox).
  static bool shows(Map<String, dynamic> p) =>
      '${p['title'] ?? ''}'.trim().isNotEmpty || '${p['body'] ?? ''}'.trim().isNotEmpty;

  static Future<void> _show(String id, Map<String, dynamic> p, {bool background = false}) async {
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      final tap = background ? null : onTap;
      await plugin.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
          onDidReceiveNotificationResponse: tap == null ? null : (r) => tap(r.payload));
      await plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.createNotificationChannel(
          const AndroidNotificationChannel(_channel, 'Messages from your company',
              description: 'Leave, loan and expense decisions, tasks, tickets, chats and notices', importance: Importance.high));
      final title = '${p['title'] ?? ''}'.trim();
      final body = '${p['body'] ?? ''}'.trim();
      if (title.isEmpty && body.isEmpty) return;
      await plugin.show(
        id.hashCode & 0x7fffffff,
        title.isEmpty ? 'GPS WorkForce Monitor' : title,
        body,
        NotificationDetails(android: AndroidNotificationDetails(_channel, 'Messages from your company',
            importance: Importance.high, priority: Priority.high, styleInformation: BigTextStyleInformation(body),
            // owner (19 Oct, MASVS): chats, payslips and decisions are personal — on a locked screen
            // Android shows only "Contents hidden" (plugin 18.0.1 has no publicVersion)
            visibility: NotificationVisibility.private)),
        payload: '$payloadPrefix${p['inboxId'] ?? ''}',
      );
    } catch (e) {
      debugPrint('⚠️ [PUSH] notification not shown: $e');
    }
  }
}
