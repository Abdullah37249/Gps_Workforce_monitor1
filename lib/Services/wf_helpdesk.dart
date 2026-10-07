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
//   • v10.10 (HD 2, §26.6) — Help Desk ADVANCED companies (home.features { sla, customFields }):
//       SLA on every ticket (the phone never computes due times: only now vs *_due_at / *_breached_at
//       → slaPill), custom fields (home.fields[] → applicableFields; createTicket body `custom`;
//       saveFields  POST /helpdesk/tickets/:id/fields { custom }  online only).
//
// Offline items use the Field Operations queue (one clientRef per item, replay-safe; captured into
// the send-only store at a sign-out like CRM). Status moves and assignment need a connection.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_field_ops.dart';
import 'wf_identity.dart';

class WfHelpDesk {
  WfHelpDesk._();

  static const String _base = '/helpdesk';

  /// /config.features.helpdesk (the hub and its menu entries are hidden when false).
  static Future<bool> enabled() async => WfFeatures.on('helpdesk');

  /// A 403 (MODULE_DISABLED or not entitled) means "hide Help Desk".
  static bool disabled(Object e) => e is WfApiError && e.status == 403;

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
      return j;
    } on SocketException {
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
  static Future<Map<String, dynamic>> tickets({String tab = 'mine', String? q}) async =>
      _json(await WfApi.get('$_base/tickets${_q({'tab': tab, 'q': q})}'));

  /// One ticket. v10.10 (phone test): a copy is kept so the ticket still shows offline (and after
  /// a reply was saved offline) — with '_cached': true; actions that need a connection then fail
  /// with the usual offline message.
  static Future<Map<String, dynamic>> ticket(String id) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('$_base/tickets/$id'));
      await prefs.setString('wf_hd_ticket_$id', jsonEncode(j));
      return j;
    } on SocketException {
      final raw = prefs.getString('wf_hd_ticket_$id');
      if (raw != null) {
        try { return {...Map<String, dynamic>.from(jsonDecode(raw) as Map), '_cached': true}; } catch (_) {}
      }
      rethrow;
    }
  }

  static Future<Map<String, dynamic>> customers({String? q}) async =>
      _json(await WfApi.get('$_base/customers${_q({'q': q})}'));

  static Future<Map<String, dynamic>> assignable(String id) async =>
      _json(await WfApi.get('$_base/tickets/$id/assignable'));

  /// Address of a ticket file (photo) — loaded with the sign-in headers (WfApi.authHeaders).
  static String fileUrl(String ticketId, String fileId) => '${WfApi.base}$_base/tickets/$ticketId/files/$fileId';

  // ── status moves and assignment (online only, §26) ────────────────────────

  static Future<Map<String, dynamic>> take(String id) async => _json(await WfApi.post('$_base/tickets/$id/take', const {}));

  /// [action] accept | start | hold | resume | resolve. hold needs [reasonId] (holdReasons);
  /// resolve needs [reasonId] (resolutionReasons) and [text]; [rootCause] optional.
  static Future<Map<String, dynamic>> move(String id, String action,
      {String? reasonId, String? note, String? text, String? rootCause}) async =>
      _json(await WfApi.post('$_base/tickets/$id/$action', {
        if (reasonId != null) 'reasonId': reasonId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if (text != null && text.trim().isNotEmpty) 'text': text.trim(),
        if (rootCause != null && rootCause.trim().isNotEmpty) 'rootCause': rootCause.trim(),
      }));

  static Future<Map<String, dynamic>> assign(String id, String employeeId, {String? note}) async =>
      _json(await WfApi.post('$_base/tickets/$id/assign', {
        'employeeId': employeeId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      }));

  /// To the team lead; [note] is required by the server.
  static Future<Map<String, dynamic>> escalate(String id, String note, {String? employeeId}) async =>
      _json(await WfApi.post('$_base/tickets/$id/escalate', {
        if (employeeId != null) 'employeeId': employeeId,
        'note': note.trim(),
      }));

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
      List<FoPhoto> photos = const [], List<String>? mentions}) =>
      WfFieldOps.submitQueued('hd_message', '$_base/tickets/$ticketId/messages',
          _withRecordedAt({'kind': kind, 'body': body.trim(), if (mentions != null && mentions.isNotEmpty) 'mentions': mentions}),
          [for (final p in photos.take(5)) ('helpdesk_photo', 'photoFileIds', p)],
          label: kind == 'internal_note' ? 'Internal note' : 'Reply to the customer');

  /// New customer: { fullName, phone?, whatsapp?, email?, companyId?, city?, address?, lat?, lng?,
  /// notes?, allowDuplicate? } (409 POSSIBLE_DUPLICATE like a ticket).
  static Future<FoResult> createCustomer(Map<String, dynamic> body) =>
      WfFieldOps.submitQueued('hd_customer', '$_base/customers', _withRecordedAt(body), const [],
          label: 'Customer "${body['fullName']}"');

  // ── words the app shows ──────────────────────────────────────────────────

  static String statusLabel(Map t) => '${t['status_label'] ?? t['status'] ?? ''}';

  static bool can(Map t, String action) {
    final c = t['can'];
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

  /// The SLA pill of a ticket at [now], or null when the ticket has no SLA. state: due | late |
  /// paused | met. Before first_response_at the response target counts, after it the resolution one.
  static HdSlaPill? slaPill(Map t, DateTime now) {
    final hasSla = t['sla_policy_id'] != null || t['response_target_min'] != null || t['resolution_target_min'] != null ||
        t['response_due_at'] != null || t['resolution_due_at'] != null;
    if (!hasSla) return null;
    final response = t['first_response_at'] == null && t['response_met'] != true;
    final p = response ? 'response' : 'resolution';
    final met = t['${p}_met'];
    final due = _time(t['${p}_due_at']);
    final breached = _time(t['${p}_breached_at']);
    if (met == true) return const HdSlaPill('On time', 'met');
    if (met == false && due == null) return const HdSlaPill('Missed', 'late');   // decided: met late
    if (t['sla_paused_since'] != null || due == null) return const HdSlaPill('Paused', 'paused');
    final left = due.difference(now);
    if (left > Duration.zero && breached == null) return HdSlaPill('${response ? 'Respond' : 'Resolve'} in ${shortDuration(left)}', 'due');
    return HdSlaPill('${response ? 'Response late' : 'Late'} by ${shortDuration(left > Duration.zero ? now.difference(breached!) : left)}', 'late');
  }
}

/// v10.10 (HD 2, §26.6): what the SLA pill says; [state] due | late | paused | met.
class HdSlaPill {
  final String text, state;
  const HdSlaPill(this.text, this.state);
  @override
  String toString() => '$state:$text';
}
