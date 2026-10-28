// ═════════════════════════════════════════════════════════════════════════════
// WfCrm — CRM on our server (v10.8, D-104, MOBILE_API.md §25)
//
//   • home()                 GET  /crm/home            my numbers, rules, company lists, ID / phone formats
//   • leads / lead           GET  /crm/leads(/:id)     tabs open | converted | disqualified | all
//   • createLead / editLead  POST /crm/leads · PUT /crm/leads/:id      (create works offline)
//   • leadStatus / convert   POST /crm/leads/:id/status · /convert
//   • deals / deal           GET  /crm/deals(/:id)     tabs open | won | lost | all
//   • move / won / lost      POST /crm/deals/:id/move · /won · /lost
//   • activities             GET  /crm/activities      tabs today | upcoming | overdue | done
//   • logActivity            POST /crm/activities      (works offline)
//   • complete / cancel      POST /crm/activities/:id/complete · /cancel   (complete works offline)
//   • checkIn / checkOut     POST /crm/visits/check-in · /visits/:id/check-out (offline: photos,
//                            check-in, check-out queued in that order; a check-out of a visit checked
//                            in offline names it by its clientRef until the server id is known)
//   • contacts / contact     GET  /crm/contacts(/:id)
//   • createContact          POST /crm/contacts        (works offline)
//
// v10.9 (CRM 2, MOBILE_API.md §25.7–25.8; each part only when its /config.features flag is on —
// crmProducts, crmQuotations, crmCommissions, crmTargets, crmAffiliates — else hidden; a 403
// FEATURE_NOT_ENTITLED from the server hides it too):
//   • products               GET  /crm/products        active products, today's price (read-only)
//   • dealItems              GET  /crm/deals/:id/items (read-only; items are edited in the portal)
//   • quotations / quotation GET  /crm/quotations?dealId · /crm/quotations/:id · /:id/pdf
//   • createQuotation        POST /crm/quotations      a draft from the deal's items (works offline,
//                            clientRef + recordedAt, captured at a sign-out)
//   • sendQuotation          POST /crm/quotations/:id/send   (freezes the version the customer gets)
//   • commissions            GET  /crm/commissions     my own: totals by status + list
//   • performance            GET  /crm/performance     my target this month vs actual
//   • affiliates             GET  /crm/affiliates      pick list for a lead (kept for offline use)
//
// Offline items use the Field Operations queue (WfFieldOps.submitQueued): one clientRef per item, so a
// re-send never makes a second record. Every lead / contact / activity / completion carries
// `recordedAt` (when it was made on the phone); visits use their `at`. At a sign-out what is still
// queued is captured into the send-only store like Field Operations (§19.8; 409 AFTER_SIGN_OUT =
// refused and dropped). Reminders: a local notification at the planned time minus the
// reminder minutes for my planned activities (the server also sends due / overdue notices to the inbox).
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'wf_api.dart';
import 'wf_field_ops.dart';
import 'wf_identity.dart';

/// Activity types (server values) with the words the app shows.
const Map<String, String> kCrmActivityTypes = {
  'call': 'Call', 'meeting': 'Meeting', 'visit': 'Visit', 'whatsapp': 'WhatsApp', 'email': 'E-mail',
  'note': 'Note', 'follow_up': 'Follow-up', 'task': 'Task',
};

/// How a contact button was used (call / WhatsApp / e-mail) → the activity logged afterwards.
enum CrmChannel { call, whatsapp, email }

class WfCrm {
  WfCrm._();

  static Map<String, dynamic> _json(http.Response r) => WfFieldOps.decode(r, module: 'CRM');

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

  /// {today, currency, counts{open_leads, waiting_leads, today, overdue, open_deals, open_value, won_month},
  ///  rules{visitRadiusM, toleranceM, responseTargetMin, cameraOnly, maxPhotos}, lists{sources, lostReasons,
  ///  disqualifyReasons, pipelines}, identity} — cached for offline use of the forms.
  static Future<Map<String, dynamic>> home() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get('/crm/home'));
      await prefs.setString('wf_crm_home', jsonEncode(j));
      await WfIdentity.apply(j['identity']);
      return j;
    } catch (e) {
      if (!isOffline(e)) rethrow;
      final raw = prefs.getString('wf_crm_home');
      if (raw != null) return Map<String, dynamic>.from(jsonDecode(raw) as Map)..['offline'] = true;
      rethrow;
    }
  }

  static Future<Map<String, dynamic>?> cachedHome() async {
    final raw = (await SharedPreferences.getInstance()).getString('wf_crm_home');
    return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  static Future<Map<String, dynamic>> leads({String tab = 'open', String? q}) =>
      _cached('/crm/leads${_q({'tab': tab, 'q': q})}', tab == 'open' && (q ?? '').isEmpty ? 'wf_crm_leads' : null);
  static Future<Map<String, dynamic>> lead(String id) async => _json(await WfApi.get('/crm/leads/$id'));
  static Future<Map<String, dynamic>> deals({String tab = 'open', String? q}) async => _json(await WfApi.get('/crm/deals${_q({'tab': tab, 'q': q})}'));
  static Future<Map<String, dynamic>> deal(String id) async => _json(await WfApi.get('/crm/deals/$id'));
  static Future<Map<String, dynamic>> activities({String tab = 'today'}) async => _json(await WfApi.get('/crm/activities${_q({'tab': tab})}'));
  static Future<Map<String, dynamic>> contacts({String? q}) => _cached('/crm/contacts${_q({'q': q})}', (q ?? '').isEmpty ? 'wf_crm_contacts' : null);

  /// A list read; with [key] the answer is kept so a visit can be checked in offline (customer picker).
  static Future<Map<String, dynamic>> _cached(String path, String? key) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = _json(await WfApi.get(path));
      if (key != null) await prefs.setString(key, jsonEncode(j));
      return j;
    } catch (e) {
      if (!isOffline(e)) rethrow;
      final raw = key == null ? null : prefs.getString(key);
      if (raw != null) return Map<String, dynamic>.from(jsonDecode(raw) as Map)..['offline'] = true;
      rethrow;
    }
  }
  static Future<Map<String, dynamic>> contact(String id) async => _json(await WfApi.get('/crm/contacts/$id'));

  // ── changes (online only) ────────────────────────────────────────────────

  static Future<Map<String, dynamic>> editLead(String id, Map<String, dynamic> body) async => _json(await WfApi.put('/crm/leads/$id', body));
  static Future<Map<String, dynamic>> leadStatus(String id, String status, {String? reasonId, String? note}) async =>
      _json(await WfApi.post('/crm/leads/$id/status', {'status': status, 'reasonId': reasonId, 'note': note}));
  static Future<Map<String, dynamic>> convert(String id, Map<String, dynamic> body) async => _json(await WfApi.post('/crm/leads/$id/convert', body));
  static Future<Map<String, dynamic>> move(String dealId, String stageId, {String? reasonId, String? note}) async =>
      _json(await WfApi.post('/crm/deals/$dealId/move', {'stageId': stageId, 'reasonId': reasonId, 'note': note}));
  static Future<Map<String, dynamic>> won(String dealId, {String? note}) async => _json(await WfApi.post('/crm/deals/$dealId/won', {'note': note}));
  static Future<Map<String, dynamic>> lost(String dealId, {String? reasonId, String? note}) async =>
      _json(await WfApi.post('/crm/deals/$dealId/lost', {'reasonId': reasonId, 'note': note}));
  static Future<Map<String, dynamic>> cancel(String activityId, String reason) async {
    final r = _json(await WfApi.post('/crm/activities/$activityId/cancel', {'reason': reason}));
    await cancelReminder(activityId);
    return r;
  }

  // ── changes that work offline (queued with their clientRef) ──────────────

  static Future<FoResult> createLead(Map<String, dynamic> body) =>
      WfFieldOps.submitQueued('crm_lead', '/crm/leads', withRecordedAt(body, DateTime.now()), const [], label: 'Lead "${body['fullName']}"');

  static Future<FoResult> createContact(Map<String, dynamic> body) =>
      WfFieldOps.submitQueued('crm_contact', '/crm/contacts', withRecordedAt(body, DateTime.now()), const [], label: 'Contact "${body['fullName']}"');

  /// A call / meeting / … logged (done: true) or planned (plannedAt). Planned ones get a reminder.
  static Future<FoResult> logActivity(Map<String, dynamic> body) async {
    final r = await WfFieldOps.submitQueued('crm_activity', '/crm/activities', withRecordedAt(body, DateTime.now()), const [], label: '${kCrmActivityTypes[body['type']] ?? 'Activity'} "${body['subject']}"');
    // Audit (15 Oct): queued offline → no server id yet; the reminder uses the clientRef as its local id
    final id = r.answer?['id']?.toString() ?? (r.queued ? body['clientRef']?.toString() : null);
    if (id != null && body['done'] != true) await scheduleReminder(id, body);
    return r;
  }

  /// Complete with outcome and the next step. The body carries its own clientRef (kept on the phone
  /// only, so the queue file has a name; the server ignores it).
  static Future<FoResult> complete(String activityId, Map<String, dynamic> body) async {
    await cancelReminder(activityId);
    // the next step carries its own clientRef (server 16 Oct: accepted) — its reminder's local id
    if (body['next'] is Map && (body['next'] as Map)['clientRef'] == null) {
      body = {...body, 'next': {...Map<String, dynamic>.from(body['next'] as Map), 'clientRef': WfApi.newRef()}};
    }
    final r = await WfFieldOps.submitQueued('crm_complete', '/crm/activities/$activityId/complete',
        withRecordedAt({'clientRef': WfApi.newRef(), ...body}, DateTime.now()), const [],
        label: 'Completing an activity');
    final next = r.answer?['next'];
    if (next is Map && next['id'] != null && body['next'] is Map) {
      await scheduleReminder('${next['id']}', Map<String, dynamic>.from(body['next'] as Map));
    } else if (r.queued && body['next'] is Map) {
      // Audit (15 Oct): queued offline → the next step's reminder uses a local id (its clientRef, else a new one)
      final n = Map<String, dynamic>.from(body['next'] as Map);
      await scheduleReminder('${n['clientRef'] ?? WfApi.newRef()}', n);
    }
    return r;
  }

  /// Visit check-in: camera photos first (kind crm_visit_photo), then the check-in.
  /// [body] may carry `customer` (the name shown while the visit is open; not sent).
  static Future<FoResult> checkIn(Map<String, dynamic> body, List<FoPhoto> photos) async {
    final r = await WfFieldOps.submitQueued('crm_visit', '/crm/visits/check-in', {...body}..remove('customer'),
        [for (final ph in photos) ('crm_visit_photo', 'photoFileIds', ph)], label: 'Visit check-in');
    await saveOpenVisit({...openVisitOf(body), 'id': r.answer?['id'], 'code': r.answer?['code'], 'flags': r.answer?['flags'] ?? const []});
    return r;
  }

  /// Visit check-out: [visitId] when known, otherwise the check-in's clientRef (sent after it).
  static Future<FoResult> checkOut({String? visitId, required String checkInRef, required Map<String, dynamic> body}) async {
    final target = visitId ?? await WfFieldOps.idOf(checkInRef);
    final visit = target ?? WfFieldOps.refPath(checkInRef);
    final path = '/crm/visits/$visit/check-out';
    final r = await WfFieldOps.submitQueued('crm_checkout', path, {'clientRef': WfApi.newRef(), ...body}, const [], label: 'Visit check-out');
    await saveOpenVisit(null);
    return r;
  }

  // ── the visit in progress on this phone (resumable after closing the app) ──

  static const String _kOpenVisit = 'wf_crm_open_visit';

  /// Pure: what the phone keeps about a check-in (tests).
  static Map<String, dynamic> openVisitOf(Map<String, dynamic> checkIn) => {
        'ref': checkIn['clientRef'], 'subject': checkIn['subject'], 'customer': checkIn['customer'], 'at': checkIn['at'],
        'contactId': checkIn['contactId'], 'leadId': checkIn['leadId'], 'dealId': checkIn['dealId'], 'activityId': checkIn['activityId'],
      };

  static Future<Map<String, dynamic>?> openVisit() async {
    final raw = (await SharedPreferences.getInstance()).getString(_kOpenVisit);
    if (raw == null) return null;
    try { return Map<String, dynamic>.from(jsonDecode(raw) as Map); } catch (_) { return null; }
  }

  static Future<void> saveOpenVisit(Map<String, dynamic>? v) async {
    final prefs = await SharedPreferences.getInstance();
    v == null ? await prefs.remove(_kOpenVisit) : await prefs.setString(_kOpenVisit, jsonEncode(v));
  }

  // ── CRM 2 (v10.9): products, quotations, my commissions, my target, affiliates ──

  /// Which CRM 2 parts this company has (from /config.features).
  static Future<CrmParts> parts() async => CrmParts.of(await WfFeatures.all());

  static Future<Map<String, dynamic>> products({String? q}) => _cached('/crm/products${_q({'q': q})}', (q ?? '').isEmpty ? 'wf_crm_products' : null);
  static Future<Map<String, dynamic>> dealItems(String dealId) async => _json(await WfApi.get('/crm/deals/$dealId/items'));
  static Future<Map<String, dynamic>> quotations(String dealId) async => _json(await WfApi.get('/crm/quotations${_q({'dealId': dealId})}'));
  static Future<Map<String, dynamic>> quotation(String id) async => _json(await WfApi.get('/crm/quotations/$id'));
  static Future<(Uint8List, String)> quotationPdf(String id) => WfSelf.download('/crm/quotations/$id/pdf');
  static Future<Map<String, dynamic>> sendQuotation(String id) async => _json(await WfApi.post('/crm/quotations/$id/send', const {}));
  static Future<Map<String, dynamic>> commissions() async => _json(await WfApi.get('/crm/commissions'));
  /// Audit 2: the server replies {month,target,actual,achievement,score} or null (no target) — null here then.
  static Future<Map<String, dynamic>?> performance() async => performanceFrom(_json(await WfApi.get('/crm/performance')));
  static Future<Map<String, dynamic>> affiliates() => _cached('/crm/affiliates', 'wf_crm_affiliates');

  /// A draft quotation from the deal's items; queued when offline (clientRef keeps it single).
  static Future<FoResult> createQuotation(Map<String, dynamic> body) =>
      WfFieldOps.submitQueued('crm_quotation', '/crm/quotations', withRecordedAt(body, DateTime.now()), const [], label: 'Quotation "${body['title'] ?? 'for the deal'}"');

  // ── pure rules (unit-tested in test/v108_crm_test.dart) ──────────────────

  /// 403 FEATURE_NOT_ENTITLED / MODULE_DISABLED: that part is not in the company's package — hide it.
  /// 28 Oct (parity audit): only a module / plan 403 hides it, as in Help Desk and Fleet (Contract
  /// 15 Oct) — a coded refusal (NOT_YOURS …) is shown as a refusal, the part stays.
  static bool notEntitled(Object e) =>
      e is WfApiError && e.status == 403 && const {'MODULE_DISABLED', 'FEATURE_NOT_ENTITLED', 'HTTP_403'}.contains(e.code);

  /// Audit (crm): the kept copy is used for any network failure — no connection, a timeout or a dropped socket.
  static bool isOffline(Object e) => e is SocketException || e is TimeoutException || e is http.ClientException;

  /// Audit (crm): what the user sees when the phone cannot give a location — never the raw exception.
  static const String locationError = 'Location not available — turn on GPS and try again';

  /// Audit 2: a null / empty reply (decoded as {items: null} or {}) means no target this month.
  static Map<String, dynamic>? performanceFrom(Map<String, dynamic>? j) {
    if (j == null) return null;
    if (j.containsKey('month') || j.containsKey('target') || j.containsKey('actual') || j.containsKey('score')) return j;
    return null;
  }

  /// Audit 2: 409 POSSIBLE_DUPLICATE `candidates` is at the top level of the error body; older
  /// replies nested it under data.candidates — both are read.
  static List<Map> duplicateCandidates(Map<String, dynamic>? body) {
    final raw = body?['candidates'] ?? (body?['data'] is Map ? (body!['data'] as Map)['candidates'] : null);
    return [for (final c in (raw is List ? raw : const [])) if (c is Map) c];
  }

  /// Audit 2: a commission's decision date — approved_at / cancelled_at (decided_at kept for old replies).
  static (String, dynamic)? commissionDecision(Map c) {
    if (c['cancelled_at'] != null) return ('Cancelled', c['cancelled_at']);
    if (c['approved_at'] != null) return ('Approved', c['approved_at']);
    if (c['decided_at'] != null) return ('Decided', c['decided_at']);
    return null;
  }

  /// Audit 2: the /convert body with the server's names (dealTitle, pipelineId, stageId, value,
  /// expectedClose, createCompany); empty values are left out.
  static Map<String, dynamic> convertBody({String? dealTitle, String? pipelineId, String? stageId, String? value, String? expectedClose, bool? createCompany}) => {
        if ((dealTitle ?? '').trim().isNotEmpty) 'dealTitle': dealTitle!.trim(),
        if ((pipelineId ?? '').isNotEmpty) 'pipelineId': pipelineId,
        if ((stageId ?? '').isNotEmpty) 'stageId': stageId,
        if (WfApi.amountWire(value) != null) 'value': WfApi.amountWire(value),
        if ((expectedClose ?? '').isNotEmpty) 'expectedClose': expectedClose,
        if (createCompany != null) 'createCompany': createCompany,
      };

  static String quoteStatusLabel(String? s) => switch (s) {
        'draft' => 'Draft', 'sent' => 'Sent', 'accepted' => 'Accepted', 'rejected' => 'Rejected', 'expired' => 'Expired', 'cancelled' => 'Cancelled', _ => s ?? '',
      };

  static String commissionStatusLabel(String? s) => switch (s) {
        'on_hold' => 'On hold', 'pending' => 'Waiting for approval', 'approved' => 'Approved', 'in_payout' => 'In payout', 'paid' => 'Paid',
        'pending_recovery' => 'To recover', 'recovered' => 'Recovered', 'cancelled' => 'Cancelled', 'rejected' => 'Rejected', _ => s ?? '',
      };

  /// The target metrics in the order the app shows them; money = in the company currency.
  static const List<(String, String, bool)> targetMetrics = [
    ('new_leads', 'New leads', false), ('activities_done', 'Activities done', false), ('visits_done', 'Visits done', false),
    ('deals_won_count', 'Deals won', false), ('won_value', 'Won value', true), ('conversion_pct', 'Lead conversion %', false),
  ];

  /// Progress bar fill for actual against target (0…1; no target → null).
  static double? progressOf(dynamic target, dynamic actual) {
    final t = double.tryParse('${target ?? ''}');
    if (t == null || t <= 0) return null;
    final a = double.tryParse('${actual ?? ''}') ?? 0;
    return (a / t).clamp(0.0, 1.0);
  }

  /// "2 pcs × PKR 1,500.00 · −5% · tax 17%" for a quotation line (version `items`: qty, unit,
  /// unitPrice, discountPct, taxPct — camelCase as stored on the version).
  static String quoteLineCaption(Map l, String Function(dynamic) fmt) {
    String n(dynamic v) { final d = num0(v); return d == d.roundToDouble() ? d.toStringAsFixed(0) : '$d'; }
    final parts = ['${n(l['qty'])}${l['unit'] == null ? '' : ' ${l['unit']}'} × ${fmt(l['unitPrice'])}'];
    if (num0(l['discountPct']) > 0) parts.add('−${n(l['discountPct'])}%');
    if (num0(l['taxPct']) > 0) parts.add('tax ${n(l['taxPct'])}%');
    return parts.join(' · ');
  }

  /// A number read from the server ("3000.000", 12, null) as a double (0 when missing).
  static double num0(dynamic v) => double.tryParse('${v ?? ''}') ?? 0;

  /// The instant the record was made on the phone (UTC, like at_utc), sent as `recordedAt` online and
  /// offline: the send-only pass after a sign-out accepts only records made before the sign-out
  /// (409 AFTER_SIGN_OUT otherwise). An existing value (a re-send) is kept.
  static Map<String, dynamic> withRecordedAt(Map<String, dynamic> body, DateTime now) =>
      body['recordedAt'] != null ? body : {...body, 'recordedAt': WfApi.utcIso(now)};

  /// What the user sees for an activity's `state` (planned | in_progress | overdue | done | cancelled).
  static String stateLabel(String? state) => switch (state) {
        'in_progress' => 'In progress',
        'overdue' => 'Overdue',
        'done' => 'Done',
        'cancelled' => 'Cancelled',
        _ => 'Planned',
      };

  /// v10.10 (run 1, CR2): the state to show. A planned activity whose time has passed is overdue,
  /// also where the server's answer carries only `status: planned` (a lead's or contact's page).
  static String effectiveState(Map a, DateTime now) {
    final st = '${a['state'] ?? a['status'] ?? ''}';
    if (st == 'planned' || st.isEmpty) {
      final at = DateTime.tryParse('${a['planned_at'] ?? a['plannedAt'] ?? ''}');
      if (at != null && at.isBefore(now)) return 'overdue';
      return 'planned';
    }
    return st;
  }

  /// v10.10 (run 1, CR2): is a "next activity" time (lead list chip) already past?
  static bool isPast(dynamic iso, DateTime now) {
    final at = DateTime.tryParse('${iso ?? ''}');
    return at != null && at.isBefore(now);
  }

  /// v10.10 (run 1, CR3): a usable e-mail address (name@domain.tld, no spaces). "bad@" is not one.
  static bool isEmail(String? v) {
    final s = (v ?? '').trim();
    return RegExp(r'^[^@\s]+@[^@\s.]+(\.[^@\s.]+)+$').hasMatch(s);
  }

  /// v10.10 (run 1, CR7): an outcome is a result chip or a few words of what happened.
  static bool hasOutcome(String? outcome, String? result) => (result ?? '').isNotEmpty || (outcome ?? '').trim().length >= 2;

  /// v10.10 (run 1, CR6): a location fix older than this is taken again when the user taps
  /// Check in, so the visit time is the tap time and not when the form was opened.
  static const Duration fixMaxAge = Duration(seconds: 45);
  static bool fixTooOld(DateTime fixAt, DateTime now) => now.difference(fixAt) > fixMaxAge;

  /// Visit flags (server codes) in words.
  static String flagLabel(String f) => switch (f) {
        'outside_radius' => 'Outside the customer radius', 'no_location' => 'Customer has no map point', 'mock' => 'Mock GPS',
        'photo_reused' => 'Photo used before', 'offline' => 'Sent later (offline)', _ => f,
      };

  /// Lead status words.
  static String leadStatusLabel(String? s) => switch (s) {
        'new' => 'New', 'contacted' => 'Contacted', 'qualified' => 'Qualified', 'disqualified' => 'Disqualified',
        'converted' => 'Converted', 'merged' => 'Merged', _ => s ?? '',
      };

  /// After the user called / messaged / e-mailed: the activity logged as done (§25.4).
  static Map<String, dynamic> outcomeActivity(CrmChannel ch, {required String clientRef, required String outcome, String? result,
      String? leadId, String? dealId, String? contactId, required String name}) {
    final type = switch (ch) { CrmChannel.call => 'call', CrmChannel.whatsapp => 'whatsapp', CrmChannel.email => 'email' };
    final verb = switch (ch) { CrmChannel.call => 'Call with', CrmChannel.whatsapp => 'WhatsApp to', CrmChannel.email => 'E-mail to' };
    return {
      'clientRef': clientRef, 'type': type, 'subject': '$verb $name', 'done': true, 'outcome': outcome.trim().isEmpty ? null : outcome.trim(),
      'result': result, 'leadId': leadId, 'dealId': dealId, 'contactId': contactId,
    };
  }

  /// The pre-filled "next step": a follow-up call tomorrow at 10:00 (phone time).
  static Map<String, dynamic> defaultNext(String name, DateTime now) {
    final t = DateTime(now.year, now.month, now.day + 1, 10);
    return {'type': 'call', 'subject': 'Follow-up call with $name', 'plannedAt': isoWithOffset(t)};
  }

  /// ISO 8601 with the phone's offset (the server needs the offset), e.g. 2026-10-05T10:00:00+05:00.
  static String isoWithOffset(DateTime local) {
    final o = local.timeZoneOffset;
    final sign = o.isNegative ? '-' : '+';
    final h = o.inHours.abs().toString().padLeft(2, '0'), m = (o.inMinutes.abs() % 60).toString().padLeft(2, '0');
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)}T${two(local.hour)}:${two(local.minute)}:${two(local.second)}$sign$h:$m';
  }

  /// Calling code of the company's country (the countries we sell in, D-21).
  static String callingCodeOf(String country) => const {'PK': '92', 'AE': '971', 'SA': '966', 'QA': '974', 'OM': '968', 'BH': '973', 'KW': '965'}[country] ?? '';

  /// Digits for wa.me (international, no +): local numbers get the company's calling code.
  static String waDigits(String phone, String callingCode) {
    final d = phone.replaceAll(RegExp(r'\D'), '');
    final cc = callingCode.replaceAll(RegExp(r'\D'), '');
    if (phone.trim().startsWith('+') || (cc.isNotEmpty && d.startsWith(cc) && d.length > 10)) return d;
    return d.startsWith('0') ? '$cc${d.substring(1)}' : '$cc$d';
  }

  /// When a reminder fires (null = no reminder / already past).
  static DateTime? reminderAt(DateTime planned, int? reminderMin, DateTime now) {
    final at = planned.subtract(Duration(minutes: reminderMin ?? 15));
    return at.isAfter(now) ? at : null;
  }

  /// A stable notification id per activity (its own range, away from the other reminders).
  static int reminderId(String activityId) => 700000000 + (activityId.hashCode & 0x0FFFFFFF) % 100000000;

  // ── reminders (local notifications; the wipe cancels them all) ───────────

  static bool _tzReady = false;
  static const String _channel = 'wf_crm_reminders';

  static Future<void> scheduleReminder(String activityId, Map<String, dynamic> body) async {
    final planned = DateTime.tryParse('${body['plannedAt'] ?? ''}');
    if (planned == null) return;
    final at = reminderAt(planned.toLocal(), (body['reminderMin'] as num?)?.toInt(), DateTime.now());
    if (at == null) return;
    try {
      if (!_tzReady) { tz_data.initializeTimeZones(); _tzReady = true; }
      final plugin = FlutterLocalNotificationsPlugin();   // initialised by the app at start (home screen)
      await plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.createNotificationChannel(
          const AndroidNotificationChannel(_channel, 'CRM reminders', description: 'Calls, meetings and visits you planned', importance: Importance.high));
      await plugin.zonedSchedule(reminderId(activityId), '${kCrmActivityTypes[body['type']] ?? 'Reminder'} soon', '${body['subject'] ?? ''}',
          tz.TZDateTime.from(at, tz.local),
          const NotificationDetails(android: AndroidNotificationDetails(_channel, 'CRM reminders', importance: Importance.high, priority: Priority.high,
              category: AndroidNotificationCategory.reminder,
              visibility: NotificationVisibility.private)),   // owner (19 Oct, MASVS): customer names stay off the lock screen
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
          payload: 'crm_activity:$activityId');
    } catch (e) {
      debugPrint('⚠️ [CRM] reminder not scheduled: $e (the server inbox still reminds)');
    }
  }

  /// Also cancels a reminder made while the activity was queued: it was named by the phone's
  /// clientRef, which the queue maps to this server id once the reply arrives (16 Oct: the reply
  /// echoes clientRef).
  static Future<void> cancelReminder(String activityId) async {
    final ids = {activityId};
    try { ids.addAll(await WfFieldOps.refsOf(activityId)); } catch (_) {}
    for (final id in ids) {
      try { await FlutterLocalNotificationsPlugin().cancel(reminderId(id)); } catch (_) {}
    }
  }
}

/// The CRM 2 parts of the company's package (`/config.features`; CRM Advanced).
class CrmParts {
  final bool products, quotations, commissions, targets, affiliates;
  const CrmParts({this.products = false, this.quotations = false, this.commissions = false, this.targets = false, this.affiliates = false});
  /// Any CRM 2 part on (used by tests and the hub).
  bool get any => products || quotations || commissions || targets || affiliates;
  factory CrmParts.of(Map<String, dynamic> f) => CrmParts(
        products: f['crmProducts'] == true, quotations: f['crmQuotations'] == true, commissions: f['crmCommissions'] == true,
        targets: f['crmTargets'] == true, affiliates: f['crmAffiliates'] == true);
}
