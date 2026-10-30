// ═════════════════════════════════════════════════════════════════════════════
// WfHelpDesk — Help Desk & Complaint Management on our server (v10.10, D-109, MOBILE_API.md §26)
//
// Shown only when /config.features.helpdesk is true; a 403 MODULE_DISABLED hides it too.
// The signed-in employee is the agent / technician; the server decides what each one may see and do
// (`can` on a ticket) — the app shows only those actions.
//
//   • home()                 GET  /helpdesk/home         counts, teams, leads, lists (categories,
//                                                         priorities, hold / resolution reasons, canned)
//   • tickets(tab, q)        GET  /helpdesk/tickets      tab mine | queue | resolved | all
//   • ticket(id)             GET  /helpdesk/tickets/:id  messages, assignments, statuses, can{…}
//   • createTicket           POST /helpdesk/tickets      (works offline: clientRef + recordedAt;
//                                                         409 POSSIBLE_DUPLICATE → candidates)
//   • take / accept / start / hold / resume / resolve   POST /helpdesk/tickets/:id/<action>  (online)
//   • assignable / assign / escalate                    (online)
//   • message                POST /helpdesk/tickets/:id/messages  agent_reply | internal_note, ≤ 5
//                                                         photos (POST /files kind helpdesk_photo);
//                                                         works offline
//   • customers / createCustomer  GET/POST /helpdesk/customers  (create works offline)
//   • fileUrl                GET  /helpdesk/tickets/:id/files/:fileId
//   • v10.10 (HD 3, §26.7–26.8) — home.features { assets, fieldJobs }:
//       assets(contactId)  GET /helpdesk/assets       a customer's assets with warranty_state;
//                                                      createTicket body `assetId`
//       jobs / job         GET /helpdesk/jobs(/:id)   the technician's field jobs (kept for offline)
//       onTheWay / checkIn / addPhotos / addPart / removePart / checkOut   POST /helpdesk/jobs/:id/…
//                          — all work offline (clientRef + recordedAt); check-in is never blocked
//                          (the server answers distanceM + flags); a done check-out carries the
//                          customer's signature (POST /files kind helpdesk_signature).
//   • v10.10 (HD 2, §26.6) — Help Desk ADVANCED companies (home.features { sla, customFields }):
//       SLA on every ticket (the phone never computes due times: only now vs *_due_at / *_breached_at
//       → slaPill), custom fields (home.fields[] → applicableFields; createTicket body `custom`;
//       saveFields  POST /helpdesk/tickets/:id/fields { custom }  online only).
//
// Offline items use the Field Operations queue (one clientRef per item, replay-safe; captured into
// the send-only store at a sign-out like CRM). Status moves and assignment need a connection.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_evidence.dart';
import 'wf_field_ops.dart';
import 'wf_identity.dart';

class WfHelpDesk {
  WfHelpDesk._();

  static const String _base = '/helpdesk';

  /// /config.features.helpdesk (the hub and its menu entries are hidden when false).
  static Future<bool> enabled() async => WfFeatures.on('helpdesk');

  /// A 403 (MODULE_DISABLED or not entitled) means "hide Help Desk".
  /// Contract (15 Oct): only a module / plan 403 hides Help Desk — a coded refusal (NOT_YOURS …) does not.
  static bool disabled(Object e) =>
      e is WfApiError && e.status == 403 && const {'MODULE_DISABLED', 'FEATURE_NOT_ENTITLED', 'HTTP_403'}.contains(e.code);

  /// Pure. prod v1.9.0 (Work-Force 21 Oct): non-empty `custom` without the customFields feature →
  /// 403 FEATURE_NOT_ENTITLED. Only then (custom was sent) it is about the fields, not Help Desk.
  static bool customRefused(Object e, Map body) =>
      e is WfApiError && e.status == 403 && e.code == 'FEATURE_NOT_ENTITLED' && body['custom'] is Map && (body['custom'] as Map).isNotEmpty;

  /// Contract (15 Oct): Help Desk sub-features come from GET /helpdesk/home `features` (cached
  /// with the home), not /config.
  static Future<bool> slaOn() async => feature(await cachedHome(), 'sla');
  static Future<bool> customFieldsOn() async => feature(await cachedHome(), 'customFields');
  static Future<bool> assetsOn() async => feature(await cachedHome(), 'assets');
  static Future<bool> fieldJobsOn() async => feature(await cachedHome(), 'fieldJobs');

  static Map<String, dynamic> _json(http.Response r) => WfFieldOps.decode(r, module: 'Help Desk');

  static List<Map<String, dynamic>> items(Map<String, dynamic> j, [String key = 'items']) {
    final l = j[key];
    return l is List ? [for (final e in l) Map<String, dynamic>.from(e as Map)] : const [];
  }

  static String _q(Map<String, String?> q) {
    final parts = q.entries.where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}').toList();
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  // ── reads ────────────────────────────────────────────────────────────────

  static const String _kHome = 'wf_hd_home';

  /// Home: counts and the company lists. Kept for offline use (a new ticket offline needs the
  /// categories and priorities).
  static Future<Map<String, dynamic>> home() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('$_base/home'));
      await prefs.setString(_kHome, jsonEncode(j));
      await WfIdentity.apply(j['identity']);
      // Run 2 (F33): keep the customer list ready — a ticket made offline needs a customer, and
      // the list was only saved after the picker had been opened online once.
      unawaited(customers().then((_) {}, onError: (_) {}));
      unawaited(jobs().then((_) {}, onError: (_) {}));   // F32: field jobs ready offline too
      unawaited(tickets().then((_) {}, onError: (_) {}));
      return j;
    } on Exception catch (e) {
      // Audit (15 Oct): a timeout / client error is offline too, like tickets()
      if (e is! SocketException && e is! TimeoutException && e is! http.ClientException) rethrow;
      final c = await cachedHome();
      if (c != null) return {...c, '_cached': true};
      rethrow;
    }
  }

  static Future<Map<String, dynamic>?> cachedHome() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kHome);
    if (raw == null) return null;
    try { return Map<String, dynamic>.from(jsonDecode(raw) as Map); } catch (_) { return null; }
  }

  /// [tab] mine | queue | resolved | all → { counts, items }.
  /// Run 2 (F32): each tab's last list is kept and shown offline (marked '_cached').
  static Future<Map<String, dynamic>> tickets({String tab = 'mine', String? q}) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'wf_hd_tickets_$tab';
    try {
      final j = _json(await WfApi.get('$_base/tickets${_q({'tab': tab, 'q': q})}'));
      if ((q ?? '').trim().isEmpty) await prefs.setString(key, jsonEncode(j));
      return j;
    } on SocketException {
      return _saved(prefs, key) ?? (throw const SocketException('offline'));
    } on TimeoutException {
      return _saved(prefs, key) ?? (throw const SocketException('offline'));
    } on http.ClientException {
      return _saved(prefs, key) ?? (throw const SocketException('offline'));
    }
  }

  static Map<String, dynamic>? _saved(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null) return null;
    try { return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true}; } catch (_) { return null; }
  }

  /// One ticket. v10.10 (phone test): a copy is kept so the ticket still shows offline (and after
  /// a reply was saved offline) — with '_cached': true; actions that need a connection then fail
  /// with the usual offline message.
  static Future<Map<String, dynamic>> ticket(String id) async {
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic>? saved() {
      final raw = prefs.getString('wf_hd_ticket_$id');
      if (raw == null) return null;
      try { return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true}; } catch (_) { return null; }
    }
    try {
      final j = _json(await WfApi.get('$_base/tickets/$id'));
      await prefs.setString('wf_hd_ticket_$id', jsonEncode(j));
      return j;
    } on SocketException {
      return saved() ?? (throw const SocketException('offline'));
    } on TimeoutException {
      // v10.10 (run 1, H1): a slow / half-open network is offline too (the saved copy and its banner)
      return saved() ?? (throw const SocketException('offline'));
    } on http.ClientException {
      return saved() ?? (throw const SocketException('offline'));
    }
  }

  /// v10.10 (run 1, H1): replies and notes of ticket [id] still waiting on the phone, oldest first,
  /// shown in the conversation as "Waiting to send".
  static Future<List<Map<String, dynamic>>> queuedMessages(String id) async =>
      queuedMessagesOf(await WfFieldOps.queuedItems(), id);

  /// Pure: the queued messages of ticket [id] in [queue] (queuedItems: newest first).
  static List<Map<String, dynamic>> queuedMessagesOf(List<Map<String, dynamic>> queue, String id) => [
        for (final q in queue.reversed)
          if (q['kind'] == 'hd_message' && q['path'] == '$_base/tickets/$id/messages' && q['body'] is Map)
            {
              'kind': '${(q['body'] as Map)['kind'] ?? 'agent_reply'}',
              'body': '${(q['body'] as Map)['body'] ?? ''}',
              'recorded_at': (q['body'] as Map)['recordedAt'] ?? q['createdAt'],
              'author_label': 'You',
              'clientRef': '${(q['body'] as Map)['clientRef']}',
              '_photos': (q['photos'] as List?)?.length ?? 0,
              '_queued': true,
            },
      ];

  /// Customers. v10.10 (A32 test): the full list (no search) is kept so a customer can be picked
  /// for a ticket made offline; offline a search filters that saved copy on the phone.
  static Future<Map<String, dynamic>> customers({String? q}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('$_base/customers${_q({'q': q})}'));
      if ((q ?? '').trim().isEmpty) await prefs.setString('wf_hd_customers', jsonEncode(j));
      return j;
    } on SocketException {
      final raw = prefs.getString('wf_hd_customers');
      if (raw == null) rethrow;
      final j = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final term = (q ?? '').trim().toLowerCase();
      if (term.isNotEmpty) {
        j['items'] = [
          for (final c in items(j))
            if ([c['full_name'], c['code'], c['phone'], c['whatsapp'], c['email'], c['company_name']]
                .any((v) => '${v ?? ''}'.toLowerCase().contains(term))) c
        ];
      }
      return {...j, '_cached': true};
    }
  }

  static Future<Map<String, dynamic>> assignable(String id) async =>
      _json(await WfApi.get('$_base/tickets/$id/assignable'));

  /// Address of a ticket file (photo) — loaded with the sign-in headers (WfApi.authHeaders).
  static String fileUrl(String ticketId, String fileId) => '${WfApi.base}$_base/tickets/$ticketId/files/$fileId';

  // ── status moves and assignment (online only, §26) ────────────────────────

  /// v10.10 (run 1, WF #10): ticket actions carry recordedAt next to their evidence (the server
  /// flagged them no_time without it).
  static Map<String, dynamic> _now(Map<String, dynamic> body) => {...body, 'recordedAt': WfApi.utcIso(DateTime.now())};

  static Future<Map<String, dynamic>> take(String id) async => _json(await WfApi.post('$_base/tickets/$id/take', await WfEvidence.attach(_now({}))));

  /// [action] accept | start | hold | resume | resolve. hold needs [reasonId] (holdReasons);
  /// resolve needs [reasonId] (resolutionReasons) and [text]; [rootCause] optional.
  static Future<Map<String, dynamic>> move(String id, String action,
      {String? reasonId, String? note, String? text, String? rootCause}) async =>
      _json(await WfApi.post('$_base/tickets/$id/$action', await WfEvidence.attach(_now({
        if (reasonId != null) 'reasonId': reasonId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if (text != null && text.trim().isNotEmpty) 'text': text.trim(),
        if (rootCause != null && rootCause.trim().isNotEmpty) 'rootCause': rootCause.trim(),
      }))));

  static Future<Map<String, dynamic>> assign(String id, String employeeId, {String? note}) async =>
      _json(await WfApi.post('$_base/tickets/$id/assign', await WfEvidence.attach(_now({
        'employeeId': employeeId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      }))));

  /// To the team lead; [note] is required by the server.
  static Future<Map<String, dynamic>> escalate(String id, String note, {String? employeeId}) async =>
      _json(await WfApi.post('$_base/tickets/$id/escalate', await WfEvidence.attach(_now({
        if (employeeId != null) 'employeeId': employeeId,
        'note': note.trim(),
      }))));

  /// v10.10 (HD 2, §26.6): save the ticket's custom fields { fieldId: value } (online only). A 400
  /// names the field as `custom` or `custom.<id>`.
  static Future<Map<String, dynamic>> saveFields(String id, Map<String, dynamic> custom) async =>
      _json(await WfApi.post('$_base/tickets/$id/fields', {'custom': custom}));

  // ── changes that work offline (queued with their clientRef) ──────────────

  static Map<String, dynamic> _withRecordedAt(Map<String, dynamic> body) =>
      {'clientRef': body['clientRef'] ?? WfApi.newRef(), ...body, 'recordedAt': WfApi.utcIso(DateTime.now())};

  /// New ticket: { contactId | companyId, categoryId?, priority?, subject, description,
  /// custom? { fieldId: value } (v10.10 HD 2, §26.6), allowDuplicate? }. A 409 POSSIBLE_DUPLICATE comes back as a WfApiError whose `data` holds the
  /// candidates — resend the SAME body (same clientRef) with allowDuplicate: true.
  static Future<FoResult> createTicket(Map<String, dynamic> body) =>
      WfFieldOps.submitQueued('hd_ticket', '$_base/tickets', _withRecordedAt(body), const [],
          label: 'Ticket "${body['subject']}"');

  /// Reply to the customer (agent_reply) or internal note (internal_note), with up to 5 photos.
  /// A reply is shown on the customer's tracking page; a note never is.
  static Future<FoResult> message(String ticketId, {required String kind, required String body,
      List<FoPhoto> photos = const [], List<String>? mentions, String? clientRef}) =>
      // Audit (15 Oct): [clientRef] — the screen passes the same one for the same draft, so a resend is not a 2nd reply
      WfFieldOps.submitQueued('hd_message', '$_base/tickets/$ticketId/messages',
          _withRecordedAt({if (clientRef != null) 'clientRef': clientRef, 'kind': kind, 'body': body.trim(), if (mentions != null && mentions.isNotEmpty) 'mentions': mentions}),
          [for (final p in photos.take(5)) ('helpdesk_photo', 'photoFileIds', p)],
          label: kind == 'internal_note' ? 'Internal note' : 'Reply to the customer');

  /// New customer: { fullName, phone?, whatsapp?, email?, companyId?, city?, address?, lat?, lng?,
  /// notes?, allowDuplicate? } (409 POSSIBLE_DUPLICATE like a ticket).
  static Future<FoResult> createCustomer(Map<String, dynamic> body) =>
      WfFieldOps.submitQueued('hd_customer', '$_base/customers', _withRecordedAt(body), const [],
          label: 'Customer "${body['fullName']}"');

  // ── v10.10 (HD 3, §26.7): customer assets ─────────────────────────────────

  /// A customer's active assets (warranty_state active | soon | expired | none). Kept per customer
  /// for offline use.
  static Future<List<Map<String, dynamic>>> assets({String? contactId, String? companyId, String? q}) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'wf_hd_assets_${contactId ?? companyId ?? ''}';
    try {
      final j = _json(await WfApi.get('$_base/assets${_q({'contactId': contactId, 'companyId': companyId, 'q': q})}'));
      if ((q ?? '').isEmpty) await prefs.setString(key, jsonEncode(j));
      return items(j);
    } catch (e) {
      // Audit (16 Oct): offline also means a timeout or a dropped connection, not only SocketException
      if (e is! SocketException && e is! TimeoutException && e is! http.ClientException) rethrow;
      final raw = prefs.getString(key);
      if (raw == null) rethrow;
      return items(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    }
  }

  /// Audit (16 Oct): plain words for a failed GPS fix — never the raw exception text.
  static String noFixReason(Object? e) {
    final t = '${e ?? ''}'.toLowerCase();
    if (t.contains('permission') || t.contains('denied')) return 'Location permission is off — allow location for this app and try again.';
    return 'Location not available — turn on GPS and try again.';
  }

  /// warranty_state → words and tone (good | warn | bad | none).
  static (String, String) warrantyLabel(String? state) => switch (state) {
        'active' => ('Under warranty', 'good'),
        'soon' => ('Warranty ends soon', 'warn'),
        'expired' => ('Warranty expired', 'bad'),
        _ => ('No warranty', 'none'),
      };

  /// v10.10 (run 1, H2): the warranty of an asset (list item, or a ticket's / job's `asset_*`
  /// fields with [prefix] 'asset_') read the same way everywhere: the server's warranty_state, and
  /// when it is missing (or "none" although an end date is known) the end date decides — expired
  /// before [today], "ends soon" within 30 days, else under warranty.
  static (String, String) warrantyOf(Map a, {String prefix = '', DateTime? today}) =>
      warrantyLabel(warrantyState(a['${prefix}warranty_state']?.toString(), a['${prefix}warranty_until'] ?? a['${prefix}warranty_end'], today ?? DateTime.now()));

  /// Pure: see [warrantyOf].
  static String? warrantyState(String? state, dynamic until, DateTime today) {
    const known = {'active', 'soon', 'expired'};
    if (known.contains(state)) return state;
    final u = DateTime.tryParse('${until ?? ''}');
    if (u == null) return state;
    final t = DateTime(today.year, today.month, today.day), end = DateTime(u.year, u.month, u.day);
    if (end.isBefore(t)) return 'expired';
    return end.difference(t).inDays <= 30 ? 'soon' : 'active';
  }

  /// A one-line name for an asset (list item or the ticket's asset_* fields).
  static String assetName(Map a, {String prefix = ''}) {
    String v(String k) => '${a['$prefix$k'] ?? ''}'.trim();
    final parts = [v('name'), v('model'), if (v('serial_no').isNotEmpty) 'S/N ${v('serial_no')}'].where((e) => e.isNotEmpty);
    return parts.isEmpty ? v('code') : parts.join(' · ');
  }

  // ── v10.10 (HD 3, §26.8): field jobs ───────────────────────────────────────

  static String _jobsKey(String query) => 'wf_hd_jobs_$query';

  /// The technician's jobs; [status] open | done | not_done | cancelled. [from]/[to] yyyy-MM-dd.
  /// A copy is kept per query (offline: '_cached': true).
  static Future<Map<String, dynamic>> jobs({String? from, String? to, String? status}) async {
    final query = _q({'from': from, 'to': to, 'status': status});
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('$_base/jobs$query'));
      await prefs.setString(_jobsKey(query), jsonEncode(j));
      return j;
    } on Exception catch (e) {
      // Audit (15 Oct): a timeout / client error is offline too, like tickets()
      if (e is! SocketException && e is! TimeoutException && e is! http.ClientException) rethrow;
      final raw = prefs.getString(_jobsKey(query));
      if (raw == null) rethrow;
      final j = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      // steps saved offline since then show on the list too
      final list = <Map<String, dynamic>>[];
      for (final e in items(j)) {
        final c = await cachedJob('${e['id']}');
        list.add(c == null ? e : {...e, 'status': c['status'], 'photo_count': c['photo_count'], 'part_count': c['part_count'],
        if (c['flags'] is List) 'flags': c['flags']});
      }
      return {...j, 'items': list, '_cached': true};
    }
  }

  static Future<Map<String, dynamic>?> cachedJob(String id) async {
    final raw = (await SharedPreferences.getInstance()).getString('wf_hd_job_$id');
    if (raw == null) return null;
    try { return Map<String, dynamic>.from(jsonDecode(raw) as Map); } catch (_) { return null; }
  }

  static Future<void> _saveJob(String id, Map<String, dynamic> j) async =>
      (await SharedPreferences.getInstance()).setString('wf_hd_job_$id', jsonEncode(j));

  /// One job (events, photos, parts, signature, can{…}). Offline: the saved copy with the steps
  /// saved on this phone applied ('_cached': true).
  static Future<Map<String, dynamic>> job(String id) async {
    try {
      final j = _json(await WfApi.get('$_base/jobs/$id'));
      // steps still waiting on this phone keep showing until the server has them
      final pending = await _pendingSteps(id);
      final shown = pending.fold<Map<String, dynamic>>(j, (a, s) => applyLocalStep(a, s.$1, s.$2));
      await _saveJob(id, shown);
      return pending.isEmpty ? j : shown;
    } on Exception catch (e) {
      // Audit (15 Oct): a timeout / client error is offline too, like ticket()
      if (e is! SocketException && e is! TimeoutException && e is! http.ClientException) rethrow;
      final c = await cachedJob(id);
      if (c != null) return {...c, '_cached': true};
      rethrow;
    }
  }

  /// Steps of job [id] are sent in the order they were made: while one is waiting on the phone
  /// (offline, or the send just failed), the next one waits behind it.
  static Future<bool> _waiting(String jobId) async {
    if ((await _pendingSteps(jobId, any: true)).isEmpty) return false;
    await WfFieldOps.syncQueue();
    return (await _pendingSteps(jobId, any: true)).isNotEmpty;
  }

  /// v10.10: true while any step of job [id] waits on the phone (the job screen re-reads the job
  /// when they have gone).
  static Future<bool> jobHasWaiting(String id) async => (await _pendingSteps(id, any: true)).isNotEmpty;

  /// v10.10: photos of job [id] still waiting on the phone, for "waiting" thumbnails.
  static Future<List<Uint8List>> waitingJobPhotos(String id) =>
      WfFieldOps.queuedPhotos((path) => path == '$_base/jobs/$id/photos');

  /// Steps of job [id] still in the queue: (step, body).
  static Future<List<(String, Map<String, dynamic>)>> _pendingSteps(String id, {bool any = false}) async {
    final out = <(String, Map<String, dynamic>)>[];
    for (final q in (await WfFieldOps.queuedItems()).reversed) {   // oldest first
      final path = '${q['path'] ?? ''}';
      if (any && jobIdOfPath(path) == id) { out.add(('', const {})); continue; }
      final m = RegExp('^$_base/jobs/${RegExp.escape(id)}/(on-the-way|check-in|photos|parts|check-out|parts/[^/]+/remove)\$').firstMatch(path);
      // Audit (15 Oct): a queued part removal is re-applied too (as 'part-removed' with its partId)
      final rm = m == null ? null : RegExp(r'^parts/([^/]+)/remove$').firstMatch(m.group(1)!);
      if (rm != null) {
        out.add(('part-removed', {...Map<String, dynamic>.from((q['body'] as Map?) ?? const {}), 'partId': rm.group(1)!}));
      } else if (m != null) {
        out.add((m.group(1)!, Map<String, dynamic>.from((q['body'] as Map?) ?? const {})));
      }
    }
    return out;
  }

  /// Pure: [job] as it looks after [step] (on-the-way | check-in | photos | parts | part-removed |
  /// check-out) saved on this phone, before the server has it. The server's next answer replaces it.
  static Map<String, dynamic> applyLocalStep(Map<String, dynamic> job, String step, [Map<String, dynamic> body = const {}]) {
    final j = Map<String, dynamic>.from(job);
    final can = Map<String, dynamic>.from((j['can'] as Map?) ?? const {});
    int n(String k) => int.tryParse('${j[k] ?? 0}') ?? 0;
    // v10.10 (run 1, H7): the step shows in the history as "waiting to send" until the server has it
    final ev = localEvent(step, body);
    if (ev != null) j['events'] = [...((j['events'] as List?) ?? const []), ev];
    switch (step) {
      case 'on-the-way':
        j['status'] = 'on_the_way';
        can..['onTheWay'] = false..['checkIn'] = true;
      case 'check-in':
        j['status'] = 'checked_in';
        can..['onTheWay'] = false..['checkIn'] = false..['work'] = true..['checkOut'] = true;
      case 'photos':
        j['photo_count'] = n('photo_count') + ((body['_count'] as int?) ?? 1);
      case 'parts':
        j['part_count'] = n('part_count') + 1;
        j['parts'] = [
          ...((j['parts'] as List?) ?? const []),
          {'id': WfFieldOps.refPath('${body['clientRef']}'), 'name': body['_productName'] ?? body['name'] ?? '', 'qty': '${body['qty']}',
            'unit': body['unit'], 'product_id': body['productId'], '_queued': true},
        ];
      case 'part-removed':
        final pid = '${body['partId']}';
        final parts = [for (final p in ((j['parts'] as List?) ?? const [])) if ('${(p as Map)['id']}' != pid) p];
        if (parts.length != ((j['parts'] as List?) ?? const []).length) j['part_count'] = (n('part_count') - 1).clamp(0, 1 << 30);
        j['parts'] = parts;
      case 'check-out':
        j['status'] = body['outcome'] == 'not_done' ? 'not_done' : 'done';
        can..['onTheWay'] = false..['checkIn'] = false..['work'] = false..['checkOut'] = false;
    }
    j['can'] = can;
    return j;
  }

  /// Pure (H7): the history line of a step saved on this phone (null for a step that has none).
  static Map<String, dynamic>? localEvent(String step, Map<String, dynamic> body) {
    final at = body['recordedAt'];
    return switch (step) {
      'on-the-way' => {'to_status': 'on_the_way', 'recorded_at': at, '_queued': true},
      'check-in' => {'to_status': 'checked_in', 'recorded_at': at, '_queued': true},
      'check-out' => {'to_status': body['outcome'] == 'not_done' ? 'not_done' : 'done', 'recorded_at': at, '_queued': true},
      'photos' => {'kind': 'photo', 'recorded_at': at, '_queued': true},
      'parts' => {'kind': 'part_added', 'note': body['_productName'] ?? body['name'], 'recorded_at': at, '_queued': true},
      'part-removed' => {'kind': 'part_removed', 'recorded_at': at, '_queued': true},
      _ => null,
    };
  }

  static Future<FoResult> _jobStep(String jobId, String step, Map<String, dynamic> body,
      {List<(String, String, FoPhoto)> files = const [], required String label, Map<String, dynamic>? local}) async {
    final sent = _withRecordedAt(body);
    final r = await WfFieldOps.submitQueued('hd_job', '$_base/jobs/$jobId/$step', sent, files, label: label,
        afterQueued: await _waiting(jobId));
    if (r.queued) await _rememberOffline(jobId, '${sent['recordedAt']}');
    // the saved copy follows (offline the next screen still knows where the job stands)
    final c = await cachedJob(jobId);
    if (c != null && r.queued) await _saveJob(jobId, applyLocalStep(c, step, {...(local ?? body), 'recordedAt': sent['recordedAt']}));
    return r;
  }

  // ── v10.10 (run 1, H3): which steps of a job were saved offline ──────────────
  // The server's history tells an offline step only by recorded_at being well before arrival; a
  // check-out sent 17 s after it was made had no "saved offline". The phone remembers the
  // recordedAt of every step it kept, and the history marks the matching rows.

  static String _offlineKey(String jobId) => 'wf_hd_job_offline_$jobId';

  static Future<void> _rememberOffline(String jobId, String recordedAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final l = prefs.getStringList(_offlineKey(jobId)) ?? <String>[];
      l.add(recordedAt);
      await prefs.setStringList(_offlineKey(jobId), l.length > 100 ? l.sublist(l.length - 100) : l);
    } catch (_) {}
  }

  /// The recordedAt of the steps of job [jobId] that were kept on this phone.
  static Future<List<String>> offlineSteps(String jobId) async {
    try {
      return (await SharedPreferences.getInstance()).getStringList(_offlineKey(jobId)) ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Pure (H3): a history row was saved offline — the server says so (flags / offline), its
  /// recorded_at is well before its arrival, or this phone kept a step with that recorded time.
  static bool eventSavedOffline(Map e, List<String> keptOnPhone) {
    if (e['_queued'] == true) return false;   // still waiting: shown as such
    if (e['offline'] == true || (e['flags'] is List && (e['flags'] as List).contains('offline'))) return true;
    final r = e['recorded_at'], at = e['at'] ?? e['created_at'];
    if (r != null && at != null && writtenOfflineAt({'recorded_at': r, 'created_at': at}) != null) return true;
    final t = DateTime.tryParse('${r ?? ''}');
    if (t == null) return false;
    return keptOnPhone.any((k) {
      final d = DateTime.tryParse(k);
      return d != null && d.difference(t).inMilliseconds.abs() <= 2000;
    });
  }

  static Future<FoResult> onTheWay(String jobId) =>
      _jobStep(jobId, 'on-the-way', {'clientRef': WfApi.newRef()}, label: 'On my way');

  /// Pure: the check-in body. A missing fix is sent without position (the server flags no_location).
  static Map<String, dynamic> checkInBody(String clientRef, {double? lat, double? lng, double? accuracyM, bool? mock}) {
    final has = lat != null && lng != null && !(lat == 0 && lng == 0);
    return {
      'clientRef': clientRef,
      if (has) ...{'lat': lat, 'lng': lng},
      if (has && accuracyM != null) 'accuracyM': double.parse(accuracyM.toStringAsFixed(1)),
      if (mock == true) 'mock': true,
    };
  }

  /// Never blocked: the answer { status, distanceM, flags[] } is shown to the technician.
  static Future<FoResult> checkIn(String jobId, {double? lat, double? lng, double? accuracyM, bool? mock}) =>
      _jobStep(jobId, 'check-in', checkInBody(WfApi.newRef(), lat: lat, lng: lng, accuracyM: accuracyM, mock: mock), label: 'Check-in');

  /// Camera photos (JPEG ≤ 2 MB each), uploaded as helpdesk_job_photo → fileIds[]. Answer { photoReused }.
  static Future<FoResult> addPhotos(String jobId, List<FoPhoto> photos) =>
      _jobStep(jobId, 'photos', {'clientRef': WfApi.newRef()},
          files: [for (final p in photos) ('helpdesk_job_photo', 'fileIds', p)],
          label: photos.length == 1 ? 'Job photo' : '${photos.length} job photos', local: {'_count': photos.length});

  /// A part used: [name] (free text) or [productId], [qty], [unit]. Answer { id }.
  static Future<FoResult> addPart(String jobId, {String? name, String? productId, required num qty, String? unit}) {
    final body = partBody(WfApi.newRef(), name: name, productId: productId, qty: qty, unit: unit);
    return _jobStep(jobId, 'parts', body, label: 'Part "${name ?? productId}"', local: {...body, '_productName': name});
  }

  /// Pure: a part from the product list (productId; [name] is for the screen only) or typed.
  static Map<String, dynamic> partBody(String clientRef, {String? name, String? productId, required num qty, String? unit}) => {
        'clientRef': clientRef,
        if (productId != null && productId.isNotEmpty) 'productId': productId else 'name': (name ?? '').trim(),
        'qty': qty,
        if (unit != null && unit.trim().isNotEmpty) 'unit': unit.trim(),
      };

  /// /config.features.crmProducts: parts are picked from the company's product list
  /// (GET /crm/products?q=); otherwise typed.
  static Future<bool> productsOn() => WfFeatures.on('crmProducts');

  /// v10.10 (run 1, H6): keeps a copy of the product list while online, so parts can be picked
  /// offline later (the list was only saved when the picker had been opened online).
  static Future<void> warmProducts() async {
    try {
      if (await productsOn()) await products(null);
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>> products(String? q) async {
    final query = _q({'q': q});
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('/crm/products$query'));
      if ((q ?? '').isEmpty) await prefs.setString('wf_hd_products', jsonEncode(j));
      return items(j);
    } on SocketException {
      final raw = prefs.getString('wf_hd_products');
      if (raw == null) rethrow;
      final term = (q ?? '').trim().toLowerCase();
      return [
        for (final p in items(Map<String, dynamic>.from(jsonDecode(raw) as Map)))
          if (term.isEmpty || [p['name'], p['code'], p['sku']].any((v) => '${v ?? ''}'.toLowerCase().contains(term))) p
      ];
    }
  }

  /// Removes a part; [partId] may be `{ref:<clientRef>}` of a part added offline (sent after it).
  static Future<FoResult> removePart(String jobId, String partId) async {
    final body = _withRecordedAt({'clientRef': WfApi.newRef()});
    final at = body['recordedAt'] as String;   // Audit (15 Oct): one time for the body, the offline mark and the local step
    final r = await WfFieldOps.submitQueued('hd_job', '$_base/jobs/$jobId/parts/$partId/remove',
        body, const [], label: 'Remove part', afterQueued: await _waiting(jobId));
    if (r.queued) await _rememberOffline(jobId, at);
    final c = await cachedJob(jobId);
    if (c != null) await _saveJob(jobId, applyLocalStep(c, 'part-removed', {'partId': partId, if (r.queued) 'recordedAt': at}));
    return r;
  }

  /// Pure: why a check-out cannot be sent yet (null = fine).
  static String? checkOutError({required String outcome, String? reason, required bool signatureNeeded,
      bool hasSignature = false, String? signerName}) {
    if (outcome != 'done' && outcome != 'not_done') return 'Choose done or not done';
    if (outcome == 'not_done' && (reason ?? '').trim().isEmpty) return 'Say why the job could not be done';
    if (outcome == 'done' && signatureNeeded) {
      if (!hasSignature) return 'Ask the customer to sign';
      if ((signerName ?? '').trim().isEmpty) return 'Enter the name of the person who signed';
    }
    return null;
  }

  /// Pure: the check-out body (the signature file id is added by the queue).
  static Map<String, dynamic> checkOutBody(String clientRef, {required String outcome, String? note, String? reason,
      String? signerName, double? lat, double? lng}) => {
        'clientRef': clientRef,
        'outcome': outcome,
        if ((note ?? '').trim().isNotEmpty) 'note': note!.trim(),
        if (outcome == 'not_done') 'reason': (reason ?? '').trim(),
        if (outcome == 'done' && (signerName ?? '').trim().isNotEmpty) 'signerName': signerName!.trim(),
        if (lat != null && lng != null && !(lat == 0 && lng == 0)) ...{'lat': lat, 'lng': lng},
      };

  /// [signature] PNG or JPEG ≤ 2 MB, uploaded as helpdesk_signature → signatureFileId.
  static Future<FoResult> checkOut(String jobId, {required String outcome, String? note, String? reason,
      FoPhoto? signature, String? signerName, double? lat, double? lng}) =>
      _jobStep(jobId, 'check-out',
          checkOutBody(WfApi.newRef(), outcome: outcome, note: note, reason: reason, signerName: signerName, lat: lat, lng: lng),
          files: [if (signature != null && outcome == 'done') ('helpdesk_signature', 'signatureFileId', signature)],
          label: outcome == 'done' ? 'Job done' : 'Job not done');

  /// Address of a job file (photo / signature).
  static String jobFileUrl(String jobId, String fileId) => '${WfApi.base}$_base/jobs/$jobId/files/$fileId';

  /// Pure: a server url ("/api/v1/mobile/helpdesk/jobs/…/files/…", already with the API prefix) on
  /// the API's host — the prefix is not added twice. A full http(s) url is kept.
  static String absoluteUrl(String url, String apiBase) {
    if (url.startsWith('http://') || url.startsWith('https://')) return url;
    final b = Uri.parse(apiBase);
    if (!url.startsWith('/')) return '${apiBase.endsWith('/') ? apiBase : '$apiBase/'}$url';
    return '${b.scheme}://${b.authority}$url';
  }

  /// The address of a job photo / signature: the server's url, else built from the file id.
  static String? jobImageUrl(String jobId, {String? url, String? fileId}) {
    if (url != null && url.isNotEmpty) return absoluteUrl(url, WfApi.base);
    return fileId == null ? null : jobFileUrl(jobId, fileId);
  }

  /// Pure: a part quantity sent as text "1.000" → "1", "2.500" → "2.5".
  static String qtyText(dynamic q) {
    final t = '${q ?? ''}'.trim();
    if (!t.contains('.')) return t;
    final x = t.replaceFirst(RegExp(r'0+$'), '');
    return x.endsWith('.') ? x.substring(0, x.length - 1) : x;
  }

  /// Audit 2: 409 POSSIBLE_DUPLICATE — the server puts `candidates` at the top level of the error
  /// body; older builds read data.candidates. Both are accepted.
  static List<Map<String, dynamic>> duplicateCandidates(Map? body) {
    var l = body?['candidates'];
    if (l is! List) {
      final d = body?['data'];
      l = d is Map ? d['candidates'] : null;
    }
    return l is List ? [for (final c in l) if (c is Map) Map<String, dynamic>.from(c)] : const [];
  }

  /// Audit 2: the photos reply flag is `photoReused` (photo_reused accepted too).
  static bool photosReplyReused(Map? a) => a?['photoReused'] == true || a?['photo_reused'] == true;

  /// A job photo was used before (on another job) — reused_from_code / reused_from_job_id.
  static bool photoReused(Map p) => p['reused_from_code'] != null || p['reused_from_job_id'] != null;

  /// What a job event says ("On site", "On the way", …).
  static String eventLabel(Map e) {
    final to = '${e['to_status'] ?? ''}';
    if (to.isNotEmpty) return jobStatusLabel(to);
    return switch ('${e['kind'] ?? ''}') {
      'photo' || 'photos' => 'Photo added',
      'part' || 'part_added' => 'Part added',
      'part_removed' => 'Part removed',
      final k => k.replaceAll('_', ' '),
    };
  }

  /// Refusals of field job steps (a step the server will never take, e.g. 400 recordedAt), shown
  /// on the job. Written by the queue, read (and cleared) by the job screen.
  static const String kJobRefused = 'wf_hd_job_refused';

  /// Pure: the job id in a job step path, or null.
  static String? jobIdOfPath(String path) => RegExp(r'^/helpdesk/jobs/([^/]+)/').firstMatch(path)?.group(1);

  static Future<List<String>> takeJobRefusals(String jobId) async {
    final prefs = await SharedPreferences.getInstance();
    final l = prefs.getStringList(kJobRefused) ?? const <String>[];
    final mine = <String>[], rest = <String>[];
    for (final raw in l) {
      try {
        final m = jsonDecode(raw) as Map;
        (m['jobId'] == jobId ? mine : rest).add(raw);
      } catch (_) {}
    }
    if (mine.isNotEmpty) await prefs.setStringList(kJobRefused, rest);
    return [for (final raw in mine) '${(jsonDecode(raw) as Map)['message']}'];
  }

  /// Pure (v10.10 run 1, H5): when a job was finished (checked out), or null.
  static DateTime? finishedAt(Map j) {
    for (final k in const ['checked_out_at', 'completed_at', 'finished_at', 'done_at', 'closed_at']) {
      final d = DateTime.tryParse('${j[k] ?? ''}');
      if (d != null) return d.toLocal();
    }
    return null;
  }

  /// Pure (H5): Done / Not done list by the day the job was finished, inside [from]..[to] (local
  /// days). A row without a finish time falls back to its planned date.
  static List<Map<String, dynamic>> finishedIn(List<Map<String, dynamic>> rows, DateTime from, DateTime to) {
    final a = DateTime(from.year, from.month, from.day), b = DateTime(to.year, to.month, to.day + 1);
    bool inside(DateTime d) => !d.isBefore(a) && d.isBefore(b);
    return [
      for (final j in rows)
        if (() {
          final f = finishedAt(j);
          if (f != null) return inside(f);
          final p = DateTime.tryParse('${j['planned_date'] ?? ''}');
          return p == null || inside(p);
        }())
          j,
    ];
  }

  /// Pure (H9): a raw key in words — "in_progress" → "In progress", "walk_in" → "Walk in".
  static String words(dynamic key) {
    final s = '${key ?? ''}'.trim();
    if (s.isEmpty) return '';
    const known = {
      'new': 'New', 'assigned': 'Assigned', 'in_progress': 'In progress', 'on_hold': 'On hold', 'resolved': 'Resolved',
      'closed': 'Closed', 'cancelled': 'Cancelled', 'reopened': 'Reopened',
      'app': 'App', 'walk_in': 'Walk-in', 'phone': 'Phone', 'email': 'E-mail', 'whatsapp': 'WhatsApp', 'web': 'Website',
      'portal': 'Portal', 'sms': 'SMS', 'social': 'Social media',
    };
    final k = known[s.toLowerCase()];
    if (k != null) return k;
    final t = s.replaceAll('_', ' ');
    return t[0].toUpperCase() + t.substring(1);
  }

  // ── field job words (pure, unit-tested) ─────────────────────────────────────

  static const jobStatusLabels = {
    'planned': 'Planned', 'on_the_way': 'On the way', 'checked_in': 'On site',
    'done': 'Done', 'not_done': 'Not done', 'cancelled': 'Cancelled',
  };

  static String jobStatusLabel(String? s) => jobStatusLabels[s] ?? (s ?? '');

  /// A check-in / job flag in words.
  static String flagLabel(String flag) => switch (flag) {
        'outside_radius' => 'Outside the customer\'s area',
        'mock' => 'Fake GPS detected',
        'no_location' => 'No location',
        'no_place' => 'Customer has no saved location',
        'offline' => 'Saved offline',
        'late_arrival' => 'Arrived late',
        'photo_reused' => 'Photo used before',
        _ => flag.replaceAll('_', ' '),
      };

  /// Flags that a manager will look at (shown in warning colour).
  static bool flagIsWarning(String flag) => const {'outside_radius', 'mock', 'no_location', 'late_arrival', 'photo_reused'}.contains(flag);

  /// "35 m", "1.2 km", "12 km"; null → ''.
  static String distanceLabel(num? m) {
    if (m == null) return '';
    if (m < 1000) return '${m.round()} m';
    final km = m / 1000;
    return km < 10 ? '${km.toStringAsFixed(1)} km' : '${km.round()} km';
  }

  /// The check-in answer in one line: "48 m from the customer · Outside the customer's area".
  static String checkInSummary(Map answer) {
    final flags = [for (final f in (answer['flags'] as List? ?? const [])) '$f'];
    final d = answer['distanceM'] as num?;
    return [
      if (d != null) '${distanceLabel(d)} from the customer',
      for (final f in flags) flagLabel(f),
    ].join(' · ');
  }

  /// "Today 10:00 AM–12:00 PM", "Fri 9 Oct 02:00 PM" (window times are company time "HH:MM").
  static String jobWindow(Map j, DateTime today) {
    final d = DateTime.tryParse('${j['planned_date'] ?? ''}');
    final ws = AppDateFmt.clock(j['window_start']), we = AppDateFmt.clock(j['window_end']);
    String day;
    if (d == null) {
      day = '';
    } else if (d.year == today.year && d.month == today.month && d.day == today.day) {
      day = 'Today';
    } else {
      const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      day = '${wd[d.weekday - 1]} ${d.day.toString().padLeft(2, '0')} ${mo[d.month - 1]}';
    }
    final win = ws.isEmpty ? '' : (we.isEmpty ? ws : '$ws–$we');
    return [day, win].where((e) => e.isNotEmpty).join(' ');
  }

  // ── words the app shows ──────────────────────────────────────────────────

  static String statusLabel(Map t) => '${t['status_label'] ?? words(t['status'])}';

  static bool can(Map t, String action) {
    final c = t['can'];
    // Server v1.13.2 (§26.3): separate reply / note rights; false hides the choice (missing = as before)
    if (action == 'reply' && t['canReply'] == false) return false;
    if (action == 'note' && t['canNote'] == false) return false;
    return c is Map && c[action] == true;
  }

  // ── v10.10 (HD 2, §26.6): SLA and custom fields (pure, unit-tested) ─────

  /// home.features { sla, customFields } — both false for Help Desk Basic companies.
  static bool feature(Map? home, String key) {
    final f = home?['features'];
    return f is Map && f[key] == true;
  }

  /// home.fields[] (definitions), sorted by sortOrder.
  static List<Map<String, dynamic>> fieldDefs(Map? home) {
    final l = home?['fields'];
    final out = l is List ? [for (final e in l) if (e is Map) Map<String, dynamic>.from(e)] : <Map<String, dynamic>>[];
    out.sort((a, b) => (num.tryParse('${a['sortOrder'] ?? a['sort_order'] ?? 0}') ?? 0)
        .compareTo(num.tryParse('${b['sortOrder'] ?? b['sort_order'] ?? 0}') ?? 0));
    return out;
  }

  /// The fields that apply to a ticket of [categoryId] (whose main category is [parentId]): a field
  /// with categoryId null applies to all; otherwise the category or its parent must match.
  static List<Map<String, dynamic>> applicableFields(List<Map<String, dynamic>> fields, String? categoryId, {String? parentId}) {
    bool ok(Map f) {
      final c = f['categoryId'] ?? f['category_id'];
      if (c == null || '$c'.isEmpty) return true;
      return ('$c' == categoryId && categoryId != null) || ('$c' == parentId && parentId != null);
    }
    return [for (final f in fields) if (ok(f)) f];
  }

  /// Field types the server knows; anything else is shown as text.
  static const fieldTypes = {'text', 'textarea', 'long_text', 'number', 'money', 'date', 'checkbox', 'select', 'multi_select'};

  static String fieldType(Map f) {
    final t = '${f['fieldType'] ?? f['field_type'] ?? 'text'}'.toLowerCase();
    return fieldTypes.contains(t) ? t : 'text';
  }

  /// The ticket's own field definitions (detail `custom_fields`, snake_case), skipping inactive ones,
  /// sorted by sort_order.
  static List<Map<String, dynamic>> ticketFieldDefs(Map t) {
    final l = t['custom_fields'];
    final out = [
      if (l is List)
        for (final e in l)
          if (e is Map && e['id'] != null && e['is_active'] != false) Map<String, dynamic>.from(e),
    ];
    out.sort((a, b) => (num.tryParse('${a['sortOrder'] ?? a['sort_order'] ?? 0}') ?? 0)
        .compareTo(num.tryParse('${b['sortOrder'] ?? b['sort_order'] ?? 0}') ?? 0));
    return out;
  }

  /// money: a plain decimal with at most 3 decimals → null when fine, else the message.
  static String? moneyError(String s) =>
      RegExp(r'^-?\d+(\.\d{1,3})?$').hasMatch(s.trim()) ? null : 'Enter an amount with at most 3 decimals';

  static final _dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// Comparable value for a range check (number / money / date), or null.
  static Comparable? _rangeValue(String type, dynamic v) {
    if (emptyValue(v)) return null;
    switch (type) {
      case 'number' || 'money':
        return num.tryParse('$v'.trim());
      case 'date':
        return _dateRe.hasMatch('$v') ? '$v' : null;
    }
    return null;
  }

  /// Fields named "<X> from" / "<X> to" (same type): from must be ≤ to. Returns {toFieldId: message}.
  static Map<String, String> rangeErrors(List<Map<String, dynamic>> fields, Map<String, dynamic> values) {
    final from = <String, Map>{}, to = <String, Map>{};
    for (final f in fields) {
      final n = '${f['name'] ?? ''}'.trim();
      final m = RegExp(r'^(.*\S)\s+(from|to)$', caseSensitive: false).firstMatch(n);
      if (m == null) continue;
      (m.group(2)!.toLowerCase() == 'from' ? from : to)[m.group(1)!.toLowerCase()] = f;
    }
    final out = <String, String>{};
    from.forEach((k, a) {
      final b = to[k];
      if (b == null) return;
      final type = fieldType(a);
      if (type != fieldType(b)) return;
      final x = _rangeValue(type, values['${a['id']}']), y = _rangeValue(type, values['${b['id']}']);
      if (x != null && y != null && x.compareTo(y) > 0) out['${b['id']}'] = '"${b['name']}" must not be before "${a['name']}"';
    });
    return out;
  }

  /// Per-field value errors (money format, date format) plus the from ≤ to pairs.
  static Map<String, String> fieldErrors(List<Map<String, dynamic>> fields, Map<String, dynamic> values) {
    final out = <String, String>{};
    for (final f in fields) {
      final v = values['${f['id']}'];
      if (emptyValue(v)) continue;
      switch (fieldType(f)) {
        case 'money':
          final e = moneyError('$v');
          if (e != null) out['${f['id']}'] = e;
        case 'number':
          if (v is! num && num.tryParse('$v'.trim()) == null) out['${f['id']}'] = 'Enter a number';
        case 'date':
          if (!_dateRe.hasMatch('$v')) out['${f['id']}'] = 'Enter a date';
      }
    }
    for (final e in rangeErrors(fields, values).entries) {
      out.putIfAbsent(e.key, () => e.value);
    }
    return out;
  }

  /// The value as the server wants it: number → JSON number, money → string, empty → null.
  static dynamic wireValue(Map f, dynamic v) {
    if (emptyValue(v)) return null;
    switch (fieldType(f)) {
      case 'number':
        return v is num ? v : num.tryParse('$v'.trim());
      case 'money':
        return '$v'.trim();
      case 'checkbox':
        return v == true;
      case 'multi_select':
        return v is List ? [for (final x in v) '$x'] : ['$v'];
    }
    return v;
  }

  /// A message was written offline when recorded_at (phone time) is more than 60 s before created_at
  /// (arrival). Returns recorded_at then, else null.
  static DateTime? writtenOfflineAt(Map m) {
    final r = _time(m['recorded_at']), c = _time(m['created_at']);
    if (r == null || c == null) return null;
    return c.difference(r) > const Duration(seconds: 60) ? r : null;
  }

  static String requiredOn(Map f) => '${f['requiredOn'] ?? f['required_on'] ?? 'never'}';

  static bool emptyValue(dynamic v) =>
      v == null || (v is String && v.trim().isEmpty) || (v is List && v.isEmpty) || (v is Map && v.isEmpty);

  /// "1h 20m", "3h", "25m", "2d 3h", "<1m".
  static String shortDuration(Duration d) {
    final m = d.inMinutes.abs();
    if (m < 1) return '<1m';
    final days = m ~/ 1440, h = (m % 1440) ~/ 60, min = m % 60;
    if (days > 0) return h > 0 ? '${days}d ${h}h' : '${days}d';
    if (h > 0) return min > 0 ? '${h}h ${min}m' : '${h}h';
    return '${min}m';
  }

  static DateTime? _time(dynamic v) => v == null ? null : DateTime.tryParse('$v');

  /// §26.6 wording: "25 min", "2 h", "1 h 20 min", "2 d 3 h", "<1 min".
  static String slaDuration(Duration d) {
    final m = d.inMinutes.abs();
    if (m < 1) return '<1 min';
    final days = m ~/ 1440, h = (m % 1440) ~/ 60, min = m % 60;
    if (days > 0) return h > 0 ? '$days d $h h' : '$days d';
    if (h > 0) return min > 0 ? '$h h $min min' : '$h h';
    return '$min min';
  }

  /// The SLA pill of a ticket at [now], or null when the ticket has no SLA (sla_policy_id null and
  /// no targets). state: due | late | paused | met. The target that matters: the first response
  /// until first_response_at is set, then the resolution. The phone never computes a due time —
  /// only [now] against the server's *_due_at / *_breached_at.
  static HdSlaPill? slaPill(Map t, DateTime now) {
    final hasSla = t['sla_policy_id'] != null || t['response_target_min'] != null || t['resolution_target_min'] != null ||
        t['response_due_at'] != null || t['resolution_due_at'] != null;
    if (!hasSla) return null;
    // v10.10 (A32 test): a finished ticket shows the outcome, not a running "late by …"
    if (const {'resolved', 'closed', 'cancelled'}.contains('${t['status']}')) {
      final late = t['resolution_met'] == false || t['resolution_breached_at'] != null || t['is_late'] == true;
      return late ? const HdSlaPill('Resolved late', 'late') : const HdSlaPill('Met', 'met');
    }
    final response = t['first_response_at'] == null && t['response_met'] != true;
    final p = response ? 'response' : 'resolution';
    final word = response ? 'Response' : 'Resolution';
    final met = t['${p}_met'];
    final due = _time(t['${p}_due_at']);
    final breached = _time(t['${p}_breached_at']);
    if (met == true) return const HdSlaPill('Met', 'met');
    if (met == false && due == null && breached == null) return HdSlaPill('$word missed', 'late');
    // paused: sla_paused_since set, or the server cleared the due time while paused
    if (t['sla_paused_since'] != null || (due == null && breached == null)) return const HdSlaPill('Paused', 'paused');
    if (breached == null && due != null && due.isAfter(now)) {
      // prod v1.9.0 (Work-Force 21 Oct): past sla_warn_pct (null → 75) of the target → warn
      final target = num.tryParse('${t['${p}_target_min'] ?? ''}');
      final pct = num.tryParse('${t['sla_warn_pct'] ?? ''}') ?? 75;
      final left = due.difference(now);
      final warn = target != null && target > 0 && left.inMinutes <= target * (100 - pct) / 100;
      return HdSlaPill('$word in ${slaDuration(left)}', warn ? 'warn' : 'due');
    }
    final since = breached ?? due!;
    return HdSlaPill('$word late by ${slaDuration(now.isAfter(since) ? now.difference(since) : Duration.zero)}', 'late');
  }

  /// §26.6 merges: the ticket this one was merged into → (id, code), or null. `duplicate_of` may be
  /// the id or a {id, code} map; duplicate_of_code / merged_into_code name it when sent.
  static (String?, String)? mergedInto(Map t) {
    final d = t['duplicate_of'];
    // prod v1.9.0 (Work-Force 21 Oct): rows say flags[] (merged, possible_duplicate) + duplicate_code
    final fl = t['flags'];
    final merged = t['merged'] == true || (fl is List && fl.contains('merged'));
    // a possible_duplicate also carries duplicate_of — it is not merged
    if (!merged && (d == null || fl is List)) return null;
    String? id;
    String? code;
    if (d is Map) {
      id = d['id']?.toString();
      code = (d['code'] ?? d['subject'])?.toString();
    } else if (d != null) {
      id = '$d';
    }
    code ??= (t['duplicate_code'] ?? t['duplicate_of_code'] ?? t['merged_into_code'])?.toString();
    if (id == null && code == null) return merged ? (null, 'another ticket') : null;
    return (id, code ?? 'another ticket');
  }

  /// Pure: a merged message's source ticket (code) for "From merged ticket X"; '' when it came
  /// from merged_messages without naming its ticket; null for the ticket's own messages.
  static String? mergedSource(Map m) {
    for (final k in const ['merged_from', 'merged_from_code', 'ticket_code', 'source_code']) {
      final v = m[k];
      if (v != null && '$v'.isNotEmpty) return '$v';
    }
    return m['_merged'] == true ? '' : null;
  }
}

/// v10.10 (HD 2, §26.6): what the SLA pill says; [state] due | warn | late | paused | met.
class HdSlaPill {
  final String text, state;
  const HdSlaPill(this.text, this.state);
  @override
  String toString() => '$state:$text';
}
