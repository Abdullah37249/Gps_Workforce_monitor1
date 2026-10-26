// ═══════════════════════════════════════════════════════════════════════════
// hd_ticket_screen.dart — A Help Desk ticket (v10.10, D-109, MOBILE_API.md §26)
//   header (code, subject, status, priority, category, customer with call / WhatsApp / e-mail),
//   the actions the server allows (`can`): Accept · Start · Hold (reason) · Resume · Resolve (reason,
//   text, root cause) · Take · Pass to colleague · Escalate (note required) — status moves need a
//   connection; a 409 STATUS_NOT_ALLOWED shows the server's message and reloads.
//   Conversation: customer replies, agent replies (shown to the customer on their tracking page),
//   internal notes (amber "Internal", never shown to the customer) and system lines. Composer with
//   Reply / Internal note, up to 5 photos and the company's canned replies (works offline).
//   History of assignments and status changes (collapsible).
//   v10.10 (HD 2, §26.6) — Help Desk ADVANCED (home.features { sla, customFields }): SLA pill
//   (refreshed once a minute), "Details" (custom fields, Edit → POST /fields), fields required on
//   resolve asked before resolving; read-only major incident / children / parent / merged / links.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_auth.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData, foName, foWhen;
import '../SelfService/self_service_ui.dart';
import 'hd_customers_screen.dart' show HdContactButtons;
import 'hd_fields.dart';
import 'hd_job_screen.dart' show hdWarrantyChip;
import 'hd_tickets_screen.dart';

class HdTicketScreen extends StatefulWidget {
  final String id;
  const HdTicketScreen({super.key, required this.id});
  @override
  State<HdTicketScreen> createState() => _HdTicketScreenState();
}

class _HdTicketScreenState extends State<HdTicketScreen> {
  Map<String, dynamic>? _t, _home;
  Map<String, String>? _headers;
  Object? _error;
  bool _busy = false, _sending = false;
  // Audit (15 Oct): the clientRef of the draft being sent, kept until it went through (no double reply)
  String? _draftRef, _draftKey;
  bool _note = false;   // composer: false = reply to the customer, true = internal note
  final _body = TextEditingController();
  final List<FoPhoto> _photos = [];
  Timer? _tick;   // v10.10 (HD 2, §26.6): one per screen — the SLA countdown text, once a minute
  List<Map<String, dynamic>> _queued = const [];   // v10.10 (run 1, H1): replies / notes still on the phone
  Timer? _poll;                                    // while any waits: try to send, then re-read

  @override
  void initState() {
    super.initState();
    // 26 Oct (stale-data audit): the kept copy never overwrites a fresh one that came back first
    WfHelpDesk.cachedHome().then((h) { if (mounted && h != null && !_homeFresh) _setHome(h); });
    _loadHome();
    WfAuth.headers().then((h) { if (mounted) setState(() => _headers = h); });
    WfFieldOps.queued.addListener(_queueChanged);
    _load();
  }

  bool _homeFresh = false;   // 26 Oct (stale-data audit): the fresh /helpdesk/home is on screen

  /// 26 Oct (stale-data audit): canned replies, reasons, categories and custom fields from the server.
  Future<void> _loadHome() async {
    try {
      final h = await WfHelpDesk.home();
      _homeFresh = true;
      if (mounted) _setHome(h);
    } catch (_) {}
  }

  Future<void> _refresh() => Future.wait([_load(), _loadHome()]);

  /// H1: the queue changed (a reply was sent by the background sync): re-read the ticket.
  void _queueChanged() {
    if (mounted && _queued.isNotEmpty) _load();
  }

  /// H1: while replies wait on the phone, try every 15 s; the ticket is read again once they went.
  void _watchQueue() {
    if (_queued.isEmpty) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    _poll ??= Timer.periodic(const Duration(seconds: 15), (_) async {
      if (!mounted) return;
      await WfFieldOps.syncQueue();
      if (mounted) await _load();
    });
  }

  void _setHome(Map<String, dynamic> h) {
    setState(() => _home = h);
    if (WfHelpDesk.feature(h, 'sla')) {
      _tick ??= Timer.periodic(const Duration(minutes: 1), (_) { if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) setState(() {}); });
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _poll?.cancel();
    WfFieldOps.queued.removeListener(_queueChanged);
    _body.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final queued = await WfHelpDesk.queuedMessages(widget.id);
    try {
      final t = await WfHelpDesk.ticket(widget.id);
      if (mounted) setState(() { _t = t; _error = null; _queued = queued; });
    } catch (e) {
      // v10.10: a failed reload keeps the ticket on screen (only the first load has nothing to show)
      if (mounted) setState(() { if (_t == null) _error = e; _queued = queued; });
    }
    if (mounted) _watchQueue();
  }

  List<Map> _list(String k) => [for (final e in (((_home?['lists'] as Map?)?[k]) as List? ?? const [])) e as Map];

  /// `can` keys (§26): edit, assign, subAssign, take, escalate, accept, start, hold, resume, resolve,
  /// reopen, close, cancel, reply, note. Agents never get reopen / close / cancel / edit in the app.
  bool _can(List<String> keys) => _t != null && keys.any((k) => WfHelpDesk.can(_t!, k));

  Future<void> _run(Future<dynamic> Function() f, String done) async {
    // v10.12 (P1 feedback): busy guard before any await + online-only gate (ticket actions are not queued).
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      await f();
      if (mounted) showDone(context, done);
    } catch (e) {
      if (mounted) showError(context, e);   // 409 STATUS_NOT_ALLOWED: the server's words, then reload
    } finally {
      // Phase 1 (17 Oct audit): busy stays set until the reload is done — cleared before it, a
      // second tap on the old buttons sent a second status change (409).
      try {
        await _load();
      } catch (_) {
        // the reload reports nothing here; the ticket stays on screen
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  // ── actions ────────────────────────────────────────────────────────────

  Future<void> _hold() async {
    if (_busy || !await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback): before the sheet
    final r = await _reasonSheet(title: 'Put on hold', reasons: _list('holdReasons'), textLabel: 'Note (optional)', button: 'Hold');
    if (r == null || !mounted) return;
    await _run(() => WfHelpDesk.move(widget.id, 'hold', reasonId: r.reasonId, note: r.text), 'Put on hold');
  }

  // ── v10.10 (HD 2, §26.6): custom fields ─────────────────────────────────

  bool get _sla => WfHelpDesk.feature(_home, 'sla');
  bool get _customOn => WfHelpDesk.feature(_home, 'customFields');

  /// The ticket's custom_fields (definitions for its category, inactive skipped); when the detail has
  /// none, home.fields[] that apply to the category.
  List<Map<String, dynamic>> _fields() {
    final t = _t;
    if (t == null || !_customOn) return const [];
    if (t['custom_fields'] is List) return WfHelpDesk.ticketFieldDefs(t);
    final cat = t['category_id']?.toString();
    String? parent = t['category_parent_id']?.toString();
    if (parent == null && cat != null) {
      final c = _list('categories').cast<Map?>().firstWhere((c) => '${c?['id']}' == cat, orElse: () => null);
      parent = c?['parentId']?.toString();
    }
    return [
      for (final f in WfHelpDesk.applicableFields(WfHelpDesk.fieldDefs(_home), cat, parentId: parent))
        if (f['isActive'] != false && f['is_active'] != false) Map<String, dynamic>.from(f),
    ];
  }

  Map<String, dynamic> _values(List<Map<String, dynamic>> fields) {
    final c = _t?['custom'];
    return {
      for (final f in fields)
        if (c is Map && c.containsKey('${f['id']}')) '${f['id']}': c['${f['id']}'],
    };
  }


  Future<bool> _editFields({String? stage, String? message, String? errorFieldId}) async {
    final fields = _fields();
    if (fields.isEmpty) return false;
    final ok = await hdEditFields(context, ticketId: widget.id, fields: fields, values: _values(fields), stage: stage, message: message, errorFieldId: errorFieldId);
    if (!mounted) return false;
    if (ok) {
      showDone(context, 'Details saved');
      await _load();
    }
    return ok;
  }

  Future<void> _resolve() async {
    if (_busy || !await OnlineGate.require(context) || !mounted) return;   // v10.12 (P1 feedback): before the sheets
    // v10.10 (HD 2, §26.6): fields required on resolve are asked first
    final fields = _fields();
    if (hdMissing(fields, _values(fields), 'resolve').isNotEmpty) {
      if (!await _editFields(stage: 'resolve') || !mounted) return;
      if (hdMissing(_fields(), _values(_fields()), 'resolve').isNotEmpty) return;
    }
    // v10.10 (run 1, H17): what was typed as "Work done" in the details is not asked again
    final f2 = _fields();
    final r = await _reasonSheet(title: 'Resolve', reasons: _list('resolutionReasons'), textLabel: 'What was done (the resolution) *',
        textRequired: true, rootCause: true, button: 'Resolve', initialText: hdWorkDoneText(f2, _values(f2)));
    if (r == null || !mounted || _busy) return;
    setState(() => _busy = true);
    String? fieldsMessage, fieldsId;
    try {
      await WfHelpDesk.move(widget.id, 'resolve', reasonId: r.reasonId, text: r.text, rootCause: r.rootCause);
      if (mounted) showDone(context, 'Resolved');
    } on WfApiError catch (e) {
      if (e.status == 400 && hdCustomPath(e.field) != null) {   // custom (+ fieldId) / custom.<id>
        // never the raw refusal: a plain line, then the details editor opens at the field
        if (mounted) showDone(context, kHdResolveNeedsDetails);
        fieldsMessage = kHdResolveNeedsDetails;
        fieldsId = hdCustomFieldOf(e.field, e.data);
      } else if (mounted) {
        showError(context, e);
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
    if (fieldsMessage != null && mounted) await _editFields(stage: 'resolve', message: fieldsMessage, errorFieldId: fieldsId);
  }

  Future<_Reason?> _reasonSheet({required String title, required List<Map> reasons, required String textLabel, required String button,
      bool textRequired = false, bool rootCause = false, String? initialText}) {
    return showModalBottomSheet<_Reason>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (_) => _ReasonSheet(title: title, reasons: reasons, textLabel: textLabel, button: button, textRequired: textRequired, rootCause: rootCause,
          initialText: initialText),
    );
  }

  Future<void> _pass({required bool escalate}) async {
    Map<String, dynamic> a;
    // v10.12 (P1 feedback): duplicate-tap guard (was missing) + online-only gate + "Fetching…" popup.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      if (!mounted) return;
      a = await WfWait.run(context, () => WfHelpDesk.assignable(widget.id), what: WfWait.fetching);
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    final people = WfHelpDesk.items(a, 'people');
    // escalateTo: the team leads' employee ids. With several the user picks one by name; with one
    // or none no employeeId is sent (the server picks the first lead).
    final leadIds = [for (final x in (a['escalateTo'] as List? ?? const [])) '$x'];
    final escPeople = leadIds.length < 2 ? <Map<String, dynamic>>[] : [
      for (final id in leadIds)
        people.cast<Map<String, dynamic>?>().firstWhere((p) => '${p?['id']}' == id, orElse: () => null) ?? {'id': id, 'full_name': 'Team lead'},
    ];
    final r = await showModalBottomSheet<(String?, String)>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (_) => _PassSheet(escalate: escalate, people: escalate ? escPeople : people),
    );
    if (r == null || !mounted) return;
    if (escalate) {
      await _run(() => WfHelpDesk.escalate(widget.id, r.$2, employeeId: r.$1), 'Escalated');
    } else {
      await _run(() => WfHelpDesk.assign(widget.id, r.$1!, note: r.$2), 'Passed on');
    }
  }

  // ── composer ───────────────────────────────────────────────────────────

  Future<void> _addPhoto() async {
    if (_photos.length >= 5) return;
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (c) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const IconTile(icon: Icons.photo_camera_rounded, size: 40), title: const Text('Take a photo'),
            onTap: () => Navigator.pop(c, ImageSource.camera)),
        ListTile(leading: const IconTile(icon: Icons.photo_library_rounded, size: 40), title: const Text('Choose from gallery'),
            onTap: () => Navigator.pop(c, ImageSource.gallery)),
      ])),
    );
    if (src == null) return;
    final x = await ImagePicker().pickImage(source: src, imageQuality: 60, maxWidth: 1280, maxHeight: 1280);
    if (x == null) return;
    var bytes = await x.readAsBytes();
    // 26 Oct schema audit: a gallery picture can be PNG / HEIC; helpdesk_photo is sent as JPEG
    if (src == ImageSource.gallery) {
      try {
        bytes = await FlutterImageCompress.compressWithList(bytes, minWidth: 1280, minHeight: 1280, quality: 70, format: CompressFormat.jpeg);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() { if (_photos.length < 5) _photos.add(FoPhoto(bytes, DateTime.now())); });
  }

  Future<void> _canned() async {
    // lists.canned: id, name, body, category_id, category_name — this ticket's category first
    final cat = '${_t?['category_id'] ?? ''}';
    final all = _list('canned');
    final canned = [...all.where((c) => cat.isNotEmpty && '${c['category_id']}' == cat), ...all.where((c) => cat.isEmpty || '${c['category_id']}' != cat)];
    final m = await showModalBottomSheet<Map>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false, initialChildSize: 0.6, maxChildSize: 0.95,
        builder: (ctx, sc) => ListView(controller: sc, padding: const EdgeInsets.all(16), children: [
          Text('Canned replies', style: AppUi.title),
          const SizedBox(height: 8),
          if (canned.isEmpty) Text('Your company has no canned replies yet.', style: AppUi.caption),
          for (final c in canned)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(hdJoin([c['name'], c['category_name']]), style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(_cannedText(c), maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(ctx, c),
            ),
        ]),
      ),
    );
    if (m == null || !mounted) return;
    final txt = _cannedText(m);
    setState(() => _body.text = _body.text.trim().isEmpty ? txt : '${_body.text.trimRight()}\n$txt');
  }

  String _cannedText(Map c) => '${c['body'] ?? ''}';

  // Audit 23 Oct (F2-01): one decision for the composer look and what _send posts
  bool get _sendsNote => hdComposerSendsNote(canReply: _can(['reply']), canNote: _can(['note']), noteChosen: _note);

  Future<void> _send() async {
    if (_sending) return;
    if (_body.text.trim().isEmpty) {
      showError(context, const WfApiError(400, 'VALIDATION', 'Write the message'));
      return;
    }
    setState(() => _sending = true);
    final key = [_sendsNote, _body.text.trim(), for (final p in _photos) p.at.microsecondsSinceEpoch].join('|');
    if (key != _draftKey) { _draftKey = key; _draftRef = WfApi.newRef(); }
    try {
      final r = await WfHelpDesk.message(widget.id, kind: _sendsNote ? 'internal_note' : 'agent_reply', body: _body.text,
          photos: List.of(_photos), clientRef: _draftRef);
      _draftRef = _draftKey = null;
      if (!mounted) return;
      showDone(context, r.queued ? 'Saved on this phone — it will be sent by itself' : _sendsNote ? 'Note added' : 'Reply sent');
      _body.clear();
      _photos.clear();
      FocusScope.of(context).unfocus();
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // ── build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final t = _t;
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TICKET ${t?['code'] ?? ''}', title: '${t?['subject'] ?? 'Ticket'}',
          subtitle: t == null ? null : hdJoin([t['category_parent_name'], t['category_name']], ' › ')),
      onRefresh: _refresh,   // 26 Oct (stale-data audit): the company lists too
      children: [
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet
        if (_error != null)
          FoNoData(error: _error, what: 'this ticket', onRefresh: _load)
        else if (t == null)
          const AppLoadingList(count: 3)
        else ...[
          // v10.10 (run 1, H16): the header cuts a long subject — the whole of it is here
          if ('${t['subject'] ?? ''}'.length > 28) ...[
            SelectableText('${t['subject']}', style: AppUi.title.copyWith(fontSize: 16)),
            const SizedBox(height: 8),
          ],
          Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            hdStatusChip(t),
            hdPriority(t),
            if (t['channel'] != null) StatusChip(label: WfHelpDesk.words(t['channel']), tone: ChipTone.neutral),
            for (final f in (t['flags'] as List? ?? const [])) StatusChip(label: WfHelpDesk.words(f), tone: ChipTone.danger),
            // v10.10 (HD 2, §26.6)
            if (t['is_major'] == true) const StatusChip(label: 'Major incident', tone: ChipTone.danger, icon: Icons.crisis_alert_rounded),
            if (_sla && t['is_late'] == true) const StatusChip(label: 'Late', tone: ChipTone.danger, icon: Icons.alarm_rounded),
            if (_sla) hdSlaChip(t, DateTime.now()),
          ]),
          if (t['parent_code'] != null) ...[
            const SizedBox(height: 10),
            AppCard(
              onTap: t['parent_id'] == null ? null : () => Get.to(() => HdTicketScreen(id: '${t['parent_id']}'), preventDuplicates: false),
              child: Row(children: [
                Icon(Icons.account_tree_rounded, size: 18, color: AppColors.error),
                const SizedBox(width: 8),
                Expanded(child: Text(hdJoin(['Part of major incident ${t['parent_code']}', t['parent_subject']]), style: AppUi.body.copyWith(fontWeight: FontWeight.w700))),
                if (t['parent_id'] != null) const Icon(Icons.chevron_right_rounded),
              ]),
            ),
          ],
          if (WfHelpDesk.mergedInto(t) case final into?) ...[
            const SizedBox(height: 10),
            AppCard(
              onTap: into.$1 == null ? null : () => Get.to(() => HdTicketScreen(id: into.$1!), preventDuplicates: false),
              child: Row(children: [
                Icon(Icons.call_merge_rounded, size: 18, color: AppColors.warning),
                const SizedBox(width: 8),
                Expanded(child: Text('Merged into ${into.$2}', style: AppUi.body.copyWith(fontWeight: FontWeight.w700))),
                if (into.$1 != null) const Icon(Icons.chevron_right_rounded),
              ]),
            ),
          ],
          if (t['_cached'] == true) ...[
            const SizedBox(height: 10),
            const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
                message: 'Saved copy — you are offline. Replies and notes you send now go when you are online; status changes need a connection.'),
          ],
          if (_queued.isNotEmpty) ...[
            const SizedBox(height: 10),
            AppInfoBanner(icon: Icons.schedule_send_rounded, tone: InfoTone.info,
                message: '${_queued.length == 1 ? '1 message is' : '${_queued.length} messages are'} waiting on this phone — sent by itself when you are online.',
                actionLabel: 'Send now', onAction: () async { await WfFieldOps.syncQueue(); await _load(); }),
          ],
          if (t['pending_accept'] != null && t['pending_accept'] != false) ...[
            const SizedBox(height: 10),
            AppInfoBanner(icon: Icons.assignment_ind_rounded, tone: InfoTone.warning,
                message: t['pending_accept'] is String ? '${t['pending_accept']}' : 'This ticket was given to you — accept it to start.'),
          ],
          const SizedBox(height: 10),
          _customerCard(t),
          if (t['asset_id'] != null || t['asset_name'] != null) _assetCard(t),   // v10.10 (HD 3, §26.7)
          const SizedBox(height: 10),
          _actions(),
          ..._extras(t),
          if ((t['other_open'] as List? ?? const []).isNotEmpty) ...[
            const SizedBox(height: 10),
            SectionCard(title: 'Other open tickets of this customer', children: [
              for (final o in (t['other_open'] as List))
                ListTile(
                  dense: true, contentPadding: EdgeInsets.zero,
                  title: Text(hdJoin([(o as Map)['code'], o['subject']])),
                  subtitle: o['status'] == null && o['status_label'] == null ? null
            : Text(hdJoin([WfHelpDesk.statusLabel(o), o['assignee_name']])),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Get.to(() => HdTicketScreen(id: '${o['id']}'), preventDuplicates: false),
                ),
            ]),
          ],
          const SizedBox(height: 14),
          Text('Conversation', style: AppUi.title),
          const SizedBox(height: 8),
          if (t['description'] != null && '${t['description']}'.trim().isNotEmpty)
            _bubble({'kind': 'customer_reply', 'author_label': t['contact_name'] ?? 'Customer', 'body': t['description'], 'created_at': t['created_at']}),
          for (final m in _timeline(t)) _bubble(m),
          for (final m in _queued) _bubble(m),
          if (_can(['reply', 'note'])) _composer(),
          const SizedBox(height: 14),
          _history('Assignments', t['assignments'], _assignLine),
          _history('Status changes', t['statuses'], _statusLine),
        ],
      ],
    );
  }

  // ── v10.10 (HD 2, §26.6): read-only extras ──────────────────────────────

  /// messages + merged_messages (by time when merged ones exist).
  List<Map<String, dynamic>> _timeline(Map t) {
    final own = [for (final m in (t['messages'] as List? ?? const [])) if (m is Map) Map<String, dynamic>.from(m)];
    final merged = [for (final m in (t['merged_messages'] as List? ?? const [])) if (m is Map) {...Map<String, dynamic>.from(m), '_merged': true}];
    if (merged.isEmpty) return own;
    final all = [...own, ...merged];
    String at(Map m) => '${WfHelpDesk.writtenOfflineAt(m)?.toUtc().toIso8601String() ?? m['created_at'] ?? ''}';
    all.sort((a, b) => at(a).compareTo(at(b)));
    return all;
  }

  Widget _ticketRow(Map o) => ListTile(
        dense: true, contentPadding: EdgeInsets.zero,
        title: Text(hdJoin([o['code'], o['subject']])),
        subtitle: o['status'] == null && o['status_label'] == null ? null
            : Text(hdJoin([WfHelpDesk.statusLabel(o), o['assignee_name']])),
        trailing: o['id'] == null ? null : const Icon(Icons.chevron_right_rounded),
        onTap: o['id'] == null ? null : () => Get.to(() => HdTicketScreen(id: '${o['id']}'), preventDuplicates: false),
      );

  List<Widget> _extras(Map t) {
    final fields = _fields();
    final values = _values(fields);
    final children = [for (final c in (t['children'] as List? ?? const [])) if (c is Map) c];
    final merged = [for (final c in (t['merged_tickets'] as List? ?? const [])) if (c is Map) c];
    final links = [for (final l in (t['links'] as List? ?? const [])) if (l is Map) l];
    return [
      if (_sla && WfHelpDesk.slaPill(t, DateTime.now()) != null) ...[
        const SizedBox(height: 10),
        SectionCard(title: 'Service level', children: [
          if (t['response_target_min'] is num)
            InfoRow('Response target', WfHelpDesk.slaDuration(Duration(minutes: (t['response_target_min'] as num).round()))),
          if (t['resolution_target_min'] is num)
            InfoRow('Resolution target', WfHelpDesk.slaDuration(Duration(minutes: (t['resolution_target_min'] as num).round()))),
          if (t['sla_calendar'] != null) InfoRow('Clock', t['sla_calendar'] == '24x7' ? 'Around the clock' : 'Business hours'),
          if (t['first_response_at'] != null) InfoRow('First response', foWhen(t['first_response_at'])),
          if (t['sla_paused_minutes'] is num && (t['sla_paused_minutes'] as num) > 0)
            InfoRow('Paused for', WfHelpDesk.slaDuration(Duration(minutes: (t['sla_paused_minutes'] as num).round()))),
        ]),
      ],
      if (fields.isNotEmpty) ...[
        const SizedBox(height: 10),
        SectionCard(title: 'Details', children: [
          for (final f in fields) InfoRow(hdFieldName(f), hdFieldText(f, values['${f['id']}'])),
          if (_can(['edit']) && t['_cached'] != true)
            Align(alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(onPressed: _busy ? null : () => _editFields(), icon: const Icon(Icons.edit_rounded, size: 18), label: const Text('Edit'))),
        ]),
      ],
      if (children.isNotEmpty) ...[
        const SizedBox(height: 10),
        SectionCard(title: 'Tickets in this incident (${hdJoin(['${t['children_count'] ?? children.length}', if (t['children_open'] != null) '${t['children_open']} open'])})',
            children: [for (final c in children) _ticketRow(c)]),
      ],
      if (merged.isNotEmpty) ...[
        const SizedBox(height: 10),
        SectionCard(title: 'Merged tickets (${merged.length})', children: [for (final c in merged) _ticketRow(c)]),
      ],
      if (links.isNotEmpty) ...[
        const SizedBox(height: 10),
        SectionCard(title: 'Related tickets (${links.length})', children: [
          for (final l in links)
            ListTile(
              dense: true, contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.link_rounded),
              title: Text(hdJoin([l['code'], l['subject']])),
              subtitle: Text(hdJoin([l['note'], l['created_by_label'], foWhen(l['created_at'])])),
              trailing: l['ticket_id'] == null ? null : const Icon(Icons.chevron_right_rounded),
              onTap: l['ticket_id'] == null ? null : () => Get.to(() => HdTicketScreen(id: '${l['ticket_id']}'), preventDuplicates: false),
            ),
        ]),
      ],
    ];
  }

  Widget _assetCard(Map t) {
    final (w, tone) = WfHelpDesk.warrantyOf(t, prefix: 'asset_');   // run 1 H2: same reading as the job and the picker
    return SectionCard(title: 'Equipment', children: [
      InfoRow('Asset', WfHelpDesk.assetName(t, prefix: 'asset_')),
      if (t['asset_code'] != null) InfoRow('Code', '${t['asset_code']}'),
      if (t['asset_warranty_until'] != null) InfoRow('Warranty until', niceDate(t['asset_warranty_until'])),
      const SizedBox(height: 6),
      Align(alignment: Alignment.centerLeft, child: hdWarrantyChip(w, tone)),
    ]);
  }

  Widget _customerCard(Map t) {
    final name = '${t['contact_name'] ?? t['company_name'] ?? ''}';
    return SectionCard(title: 'Customer', children: [
      if (name.isNotEmpty) InfoRow('Name', hdJoin([name, t['contact_code']])),
      if (t['company_name'] != null && t['contact_name'] != null) InfoRow('Company', '${t['company_name']}'),
      if (t['contact_phone'] != null) InfoRow('Phone', '${t['contact_phone']}'),
      if (t['contact_whatsapp'] != null && t['contact_whatsapp'] != t['contact_phone']) InfoRow('WhatsApp', '${t['contact_whatsapp']}'),
      if (t['contact_email'] != null) InfoRow('E-mail', '${t['contact_email']}'),
      if (t['contact_city'] != null) InfoRow('City', '${t['contact_city']}'),
      InfoRow('Assigned to', hdJoin([t['assignee_name'] ?? 'Nobody yet', t['team_name']])),
      InfoRow('Opened', foWhen(t['created_at'])),
      const SizedBox(height: 8),
      HdContactButtons(phone: t['contact_phone']?.toString(), whatsapp: (t['contact_whatsapp'] ?? t['contact_phone'])?.toString(),
          email: t['contact_email']?.toString()),
    ]);
  }

  Widget _actions() {
    final buttons = <Widget>[
      if (_can(['take'])) _btn('Take', Icons.pan_tool_alt_rounded, () => _run(() => WfHelpDesk.take(widget.id), 'The ticket is now yours'), primary: true),
      if (_can(['accept'])) _btn('Accept', Icons.check_circle_rounded, () => _run(() => WfHelpDesk.move(widget.id, 'accept'), 'Accepted'), primary: true),
      if (_can(['start'])) _btn('Start', Icons.play_arrow_rounded, () => _run(() => WfHelpDesk.move(widget.id, 'start'), 'Started'), primary: true),
      if (_can(['resume'])) _btn('Resume', Icons.play_circle_rounded, () => _run(() => WfHelpDesk.move(widget.id, 'resume'), 'Resumed'), primary: true),
      if (_can(['resolve'])) _btn('Resolve', Icons.task_alt_rounded, _resolve, primary: true),
      if (_can(['hold'])) _btn('Hold', Icons.pause_circle_rounded, _hold),
      if (_can(['subAssign', 'assign'])) _btn('Pass on', Icons.swap_horiz_rounded, () => _pass(escalate: false)),   // run 1 H16: was cut ("Pass to coll…")
      if (_can(['escalate'])) _btn('Escalate', Icons.trending_up_rounded, () => _pass(escalate: true)),
    ];
    if (buttons.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (ctx, c) {
      final w = ((c.maxWidth - 8) / 2).clamp(0.0, double.infinity);   // never negative (crash reports)
      return Wrap(spacing: 8, runSpacing: 8, children: [for (final b in buttons) SizedBox(width: w, child: b)]);
    });
  }

  Widget _btn(String label, IconData icon, VoidCallback onTap, {bool primary = false}) => AppButton(
      label: label, icon: icon, height: 44, kind: primary ? AppButtonKind.primary : AppButtonKind.secondary,
      onPressed: _busy ? null : onTap);

  Widget _bubble(Map<String, dynamic> m) {
    final kind = '${m['kind'] ?? ''}';
    final body = '${m['body'] ?? ''}';
    final files = [for (final f in (m['files'] as List? ?? const [])) f as Map];
    final offline = WfHelpDesk.writtenOfflineAt(m);
    final queued = m['_queued'] == true;
    if (kind == 'system') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(child: Divider(color: AppColors.divider)),
          Flexible(flex: 4, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text('${hdSystemText(body)} · ${foWhen(m['created_at'])}', textAlign: TextAlign.center, style: AppUi.caption.copyWith(fontSize: 11.5)))),
          Expanded(child: Divider(color: AppColors.divider)),
        ]),
      );
    }
    final customer = kind == 'customer_reply';
    final note = kind == 'internal_note';
    final bg = note ? AppColors.warningBg : customer ? AppColors.cardBg : AppColors.tealSurface;
    return Align(
      alignment: customer ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.82),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14),
              border: Border.all(color: queued ? AppColors.info : note ? AppColors.warning.withValues(alpha: 0.5) : AppColors.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text('${m['author_label'] ?? (customer ? 'Customer' : '')}', style: AppUi.caption.copyWith(fontWeight: FontWeight.w800))),
              const SizedBox(width: 6),
              if (note)
                const StatusChip(label: 'Internal', tone: ChipTone.warning, icon: Icons.lock_rounded)
              else if (!customer)
                const StatusChip(label: 'To customer', tone: ChipTone.info, icon: Icons.visibility_rounded),
            ]),
            if (_mergedFrom(m) != null)   // v10.10 (HD 2, §26.6): from a ticket merged into this one
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.call_merge_rounded, size: 13, color: AppColors.textMuted),
                const SizedBox(width: 4),
                Flexible(child: Text(_mergedFrom(m)!.isEmpty ? 'From a merged ticket' : 'From merged ticket ${_mergedFrom(m)}',
                    style: AppUi.caption.copyWith(fontSize: 11, fontStyle: FontStyle.italic))),
              ]),
            if (body.isNotEmpty) ...[const SizedBox(height: 4), SelectableText(body, style: AppUi.body)],
            if (files.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final f in files) _photo('${f['id']}', ticketId: (m['merged_from_id'] ?? (m['_merged'] == true ? m['ticket_id'] : null))?.toString())]),
            ],
            if (queued && (m['_photos'] as int? ?? 0) > 0)
              Text('${m['_photos']} photo${m['_photos'] == 1 ? '' : 's'}', style: AppUi.caption.copyWith(fontSize: 11)),
            const SizedBox(height: 4),
            if (queued)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.schedule_send_rounded, size: 13, color: AppColors.info),
                const SizedBox(width: 4),
                Flexible(child: Text('Waiting to send · ${foWhen(m['recorded_at'])}', style: AppUi.caption.copyWith(fontSize: 11, color: AppColors.info))),
              ])
            else
            Text(foWhen(offline == null ? m['created_at'] : m['recorded_at']), style: AppUi.caption.copyWith(fontSize: 11)),
            if (offline != null)   // v10.10: recorded_at > 60 s before created_at
              Text('written offline at ${foWhen(m['recorded_at'])}', style: AppUi.caption.copyWith(fontSize: 11, fontStyle: FontStyle.italic)),
            if (hdMessageVia(m) != null)   // HD 4: support e-mail and automation rules
              Text(hdMessageVia(m)!, style: AppUi.caption.copyWith(fontSize: 11, fontStyle: FontStyle.italic)),
          ]),
        ),
      ),
    );
  }

  String? _mergedFrom(Map m) =>
      m['_merged'] == true || m['merged_from'] != null ? WfHelpDesk.mergedSource(m) : null;

  Widget _photo(String fileId, {String? ticketId}) {
    if (_headers == null) return const SizedBox(width: 76, height: 76);
    final url = WfHelpDesk.fileUrl(ticketId ?? widget.id, fileId);   // merged messages: the source ticket
    final img = Image.network(url, headers: _headers, fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(color: AppColors.neutralBg, child: Icon(Icons.broken_image_rounded, color: AppColors.textMuted)));
    return GestureDetector(
      onTap: () => showDialog<void>(context: context, builder: (c) => Dialog(
        insetPadding: const EdgeInsets.all(12), clipBehavior: Clip.antiAlias,
        child: InteractiveViewer(child: Image.network(url, headers: _headers, fit: BoxFit.contain)),
      )),
      child: ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(width: 76, height: 76, child: img)),
    );
  }

  Widget _composer() {
    final canReply = _can(['reply']), canNote = _can(['note']);
    final note = _sendsNote;
    return AppCard(
      color: note ? AppColors.warningBg : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (canReply && canNote)
          AppTabs(labels: const ['Reply', 'Internal note'], icons: const [Icons.reply_rounded, Icons.lock_rounded], index: note ? 1 : 0, lifted: false,
              onChanged: (i) => setState(() => _note = i == 1)),
        const SizedBox(height: 6),
        Text(note ? 'Internal note — only your team sees it. It is never shown to the customer.'
                  : 'Reply — the customer sees it on their tracking page.',
            style: AppUi.caption.copyWith(color: note ? AppColors.warning : AppColors.info, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        TextField(controller: _body, minLines: 2, maxLines: 6, maxLength: 8000, textCapitalization: TextCapitalization.sentences,
            decoration: fieldDecoration(note ? 'Internal note' : 'Reply to the customer')),
        if (_photos.isNotEmpty)
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < _photos.length; i++)
              Stack(children: [
                ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(_photos[i].bytes, width: 64, height: 64, fit: BoxFit.cover)),
                Positioned(right: 2, top: 2, child: GestureDetector(
                  onTap: () => setState(() => _photos.removeAt(i)),
                  child: const CircleAvatar(radius: 10, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 12, color: Colors.white)),
                )),
              ]),
          ]),
        Row(children: [
          IconButton(tooltip: 'Photo (${_photos.length}/5)', icon: const Icon(Icons.add_a_photo_rounded), onPressed: _photos.length >= 5 ? null : _addPhoto),
          IconButton(tooltip: 'Canned replies', icon: const Icon(Icons.quickreply_rounded), onPressed: _canned),
          const Spacer(),
          SizedBox(width: 130, child: AppButton(label: note ? 'Add note' : 'Send', icon: Icons.send_rounded, height: 42, loading: _sending, onPressed: _send)),
        ]),
      ]),
    );
  }

  static const _assignKind = {'assign': 'Assigned', 'sub_assign': 'Passed on', 'take': 'Taken', 'escalate': 'Escalated', 'auto': 'Auto-assigned'};

  /// assignments[]: kind, from_name, to_name / to_team_name, assigned_by_label, assigned_at, note, accepted_at
  String _assignLine(Map r) {
    final to = r['to_name'] ?? r['to_team_name'];
    final move = r['from_name'] != null ? '${r['from_name']} → ${to ?? ''}' : '${to ?? ''}';
    return hdJoin([
      '${_assignKind[r['kind']] ?? r['kind'] ?? ''}: $move',
      r['assigned_by_label'], foWhen(r['assigned_at']), r['note'],
      if (r['accepted_at'] != null) 'accepted ${foWhen(r['accepted_at'])}',
    ]);
  }

  /// statuses[]: from_status, to_status, changed_by_label, changed_at, reason, note
  String _statusLine(Map r) => hdJoin([
        r['from_status'] != null ? '${WfHelpDesk.words(r['from_status'])} → ${WfHelpDesk.words(r['to_status'])}' : WfHelpDesk.words(r['to_status']),
        r['changed_by_label'], foWhen(r['changed_at']), r['reason'], r['note'],
      ]);

  Widget _history(String title, dynamic rows, String Function(Map) line) {
    final l = [for (final r in (rows as List? ?? const [])) r as Map];
    if (l.isEmpty) return const SizedBox.shrink();
    return Card(
      elevation: 0,
      color: AppColors.cardBg,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: AppColors.border)),
      child: ExpansionTile(
        title: Text('$title (${l.length})', style: AppUi.title.copyWith(fontSize: 14)),
        shape: const Border(), collapsedShape: const Border(),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final r in l)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(line(r), style: AppUi.body.copyWith(fontSize: 13.5))),
        ],
      ),
    );
  }
}

// ── sheets ─────────────────────────────────────────────────────────────────

class _Reason {
  final String? reasonId, text, rootCause;
  const _Reason(this.reasonId, this.text, this.rootCause);
}

class _ReasonSheet extends StatefulWidget {
  final String title, textLabel, button;
  final List<Map> reasons;
  final bool textRequired, rootCause;
  final String? initialText;
  const _ReasonSheet({required this.title, required this.reasons, required this.textLabel, required this.button,
      required this.textRequired, required this.rootCause, this.initialText});
  @override
  State<_ReasonSheet> createState() => _ReasonSheetState();
}

class _ReasonSheetState extends State<_ReasonSheet> {
  late final _text = TextEditingController(text: widget.initialText ?? '');
  final _root = TextEditingController();
  String? _reasonId, _err;

  @override
  void dispose() {
    _text.dispose();
    _root.dispose();
    super.dispose();
  }

  void _ok() {
    // Server 23 Oct: an admin may turn off every resolution reason — then none is asked for.
    if (_reasonId == null && widget.reasons.isNotEmpty) { setState(() => _err = 'Choose a reason'); return; }
    if (widget.textRequired && _text.text.trim().length < 3) { setState(() => _err = 'Write what was done'); return; }
    Navigator.pop(context, _Reason(_reasonId, _text.text.trim(), widget.rootCause ? _root.text.trim() : null));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.title, style: AppUi.title),
        const SizedBox(height: 8),
        if (widget.reasons.isNotEmpty) ...[Text('Reason *', style: AppUi.caption), const SizedBox(height: 4)],
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final r in widget.reasons)
            ChoiceChip(label: Text(foName(r)), selected: _reasonId == '${r['id']}',
                onSelected: (on) => setState(() { _reasonId = on ? '${r['id']}' : null; _err = null; })),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _text, maxLength: 4000, minLines: widget.textRequired ? 3 : 1, maxLines: 6, decoration: fieldDecoration(widget.textLabel),
            onChanged: (_) { if (_err != null) setState(() => _err = null); }),
        if (widget.rootCause)
          TextField(controller: _root, maxLength: 2000, minLines: 1, maxLines: 4, decoration: fieldDecoration('Root cause (optional)')),
        if (_err != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_err!, style: AppUi.caption.copyWith(color: AppColors.error))),
        AppButton(label: widget.button, icon: Icons.check_rounded, onPressed: _ok),
      ])),
    );
  }
}

/// Pass to a colleague (choose one, optional note) or escalate (note required, person optional).
class _PassSheet extends StatefulWidget {
  final bool escalate;
  final List<Map<String, dynamic>> people;
  const _PassSheet({required this.escalate, required this.people});
  @override
  State<_PassSheet> createState() => _PassSheetState();
}

class _PassSheetState extends State<_PassSheet> {
  final _note = TextEditingController();
  String? _who, _err;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _ok() {
    if (!widget.escalate && _who == null) { setState(() => _err = 'Choose a colleague'); return; }
    if (widget.escalate && _note.text.trim().length < 3) { setState(() => _err = 'Write why you escalate'); return; }
    Navigator.pop(context, (_who, _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.escalate ? 'Escalate' : 'Pass to colleague', style: AppUi.title),
        Text(widget.escalate ? 'Goes to your team lead, with your note.' : 'The ticket goes to the colleague you choose.', style: AppUi.caption),
        const SizedBox(height: 8),
        if (widget.people.isEmpty && !widget.escalate) Text('Nobody you can pass it to.', style: AppUi.caption),
        // v10.10 (run 1, H11): one person is chosen — say so, and show the choice on every row
        if (widget.people.isNotEmpty)
          Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(
              widget.escalate ? 'Choose ONE lead (optional). If you choose none, your team lead gets it.' : 'Choose one colleague.',
              style: AppUi.caption.copyWith(fontWeight: FontWeight.w700))),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.4),
          child: ListView(shrinkWrap: true, children: [
            for (final p in widget.people)
              ListTile(
                dense: true, contentPadding: EdgeInsets.zero,
                leading: AppAvatar(name: '${p['full_name'] ?? p['name'] ?? ''}', size: 34),
                title: Text('${p['full_name'] ?? p['name'] ?? ''}'),
                subtitle: Text(hdJoin([p['code'], if (p['open_tickets'] != null) '${p['open_tickets']} open'])),
                trailing: Icon(_who == '${p['id']}' ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                    color: _who == '${p['id']}' ? AppColors.tealLight : AppColors.textMuted),
                selected: _who == '${p['id']}',
                onTap: () => setState(() { _who = _who == '${p['id']}' ? null : '${p['id']}'; _err = null; }),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        TextField(controller: _note, maxLength: 2000, minLines: 2, maxLines: 4,
            decoration: fieldDecoration(widget.escalate ? 'Why? (required)' : 'Note (optional)')),
        if (_err != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_err!, style: AppUi.caption.copyWith(color: AppColors.error))),
        AppButton(label: widget.escalate ? 'Escalate' : 'Pass on', icon: widget.escalate ? Icons.trending_up_rounded : Icons.swap_horiz_rounded, onPressed: _ok),
      ])),
    );
  }
}

/// §26.6: shown when the server refuses a resolve for a custom field (400 `custom`).
const String kHdResolveNeedsDetails = 'A few details are still needed before this ticket can be resolved.';

/// v10.10 (run 1, H12): a system line in plain words — "Taken from the queue to Ali by Ali" (the
/// person took it themself) reads "Ali took it from the queue".
String hdSystemText(String body) {
  final m = RegExp(r'^Taken from the queue to (.+) by (.+)$').firstMatch(body.trim());
  if (m != null && m.group(1)!.trim() == m.group(2)!.trim()) return '${m.group(1)!.trim()} took it from the queue';
  return body;
}

/// v10.10 (run 1, H17): the "work done" a custom field already holds (a field named like "Work done"
/// / "What was done" / "Resolution"), so the resolve sheet does not ask for it twice.
String? hdWorkDoneText(List<Map<String, dynamic>> fields, Map<String, dynamic> values) {
  final re = RegExp(r'work\s*done|what\s+was\s+done|resolution', caseSensitive: false);
  for (final f in fields) {
    if (!re.hasMatch('${f['name'] ?? f['label'] ?? ''}')) continue;
    final v = values['${f['id']}'];
    if (v is String && v.trim().isNotEmpty) return v.trim();
  }
  return null;
}

/// HD 4: where a message came from / how it reached the customer (null = nothing to add).
String? hdMessageVia(Map m) {
  final via = '${m['via'] ?? ''}';
  final mail = '${m['email_status'] ?? ''}';
  if (via == 'email') return 'by e-mail';
  if (via == 'automation') return 'by an automation rule';
  if (mail == 'sent') return 'e-mailed to the customer';
  if (mail == 'queued') return 'being e-mailed to the customer';
  if (mail == 'failed') return 'e-mail to the customer failed';
  return null;
}

/// Audit 23 Oct (F2-01), pure: the composer posts an internal note when the agent may note and
/// either chose a note or may not reply.
bool hdComposerSendsNote({required bool canReply, required bool canNote, required bool noteChosen}) =>
    canNote && (noteChosen || !canReply);
