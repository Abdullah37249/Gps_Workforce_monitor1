// ═══════════════════════════════════════════════════════════════════════════
// crm_widgets.dart — shared pieces of the CRM screens (v10.8, D-104, MOBILE_API.md §25)
//   rating / status / activity chips, the activity tile, call / WhatsApp / e-mail buttons that
//   ask "How did it go?" afterwards (logged as a done activity; the call log is never read),
//   the "add activity", "complete" (outcome + next step) and "cancel" sheets, a list picker.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_identity.dart';
import '../../ui/app_ui.dart';
import '../FieldOps/fo_add_shop_screen.dart' show foPickFromList;
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_visit_screen.dart';

export '../FieldOps/fo_widgets.dart' show foName, foWhen, foDay, FoFlagChips, FoPhotoStrip, FoFix;

Widget crmRatingChip(String? rating) => switch (rating) {
      'hot' => const StatusChip(label: 'Hot', tone: ChipTone.danger, icon: Icons.local_fire_department_rounded),
      'warm' => const StatusChip(label: 'Warm', tone: ChipTone.warning, icon: Icons.wb_sunny_rounded),
      'cold' => const StatusChip(label: 'Cold', tone: ChipTone.info, icon: Icons.ac_unit_rounded),
      _ => const SizedBox.shrink(),
    };

Widget crmLeadStatusChip(String? s) => StatusChip(
      label: WfCrm.leadStatusLabel(s),
      tone: switch (s) { 'converted' => ChipTone.success, 'disqualified' || 'merged' => ChipTone.neutral, 'qualified' => ChipTone.info, _ => ChipTone.warning },
    );

Widget crmStateChip(String? state) => StatusChip(
      label: WfCrm.stateLabel(state),
      tone: switch (state) { 'overdue' => ChipTone.danger, 'in_progress' => ChipTone.info, 'done' => ChipTone.success, 'cancelled' => ChipTone.neutral, _ => ChipTone.warning },
      icon: switch (state) { 'overdue' => Icons.error_outline_rounded, 'in_progress' => Icons.timelapse_rounded, 'done' => Icons.check_circle_rounded,
        'cancelled' => Icons.block_rounded, _ => Icons.schedule_rounded },
    );

IconData crmTypeIcon(String? type) => switch (type) {
      'call' => Icons.call_rounded, 'meeting' => Icons.groups_rounded, 'visit' => Icons.place_rounded, 'whatsapp' => Icons.chat_rounded,
      'email' => Icons.mail_rounded, 'note' => Icons.sticky_note_2_rounded, 'task' => Icons.task_alt_rounded, _ => Icons.event_repeat_rounded,
    };

/// One activity in a list: icon, subject, related record, time, state; tap opens [onTap].
class CrmActivityTile extends StatelessWidget {
  final Map a;
  final VoidCallback? onTap;
  const CrmActivityTile(this.a, {super.key, this.onTap});
  @override
  Widget build(BuildContext context) {
    final when = a['done_at'] ?? a['planned_at'] ?? a['created_at'];
    final related = a['related'] ?? a['deal_title'] ?? a['lead_name'] ?? a['contact_name'] ?? a['company_name'];
    return AppCard(
      onTap: onTap,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconTile(icon: crmTypeIcon('${a['type']}'), size: 38),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${a['subject'] ?? kCrmActivityTypes[a['type']] ?? ''}', style: AppUi.title.copyWith(fontSize: 14)),
          if (related != null) Text('$related', style: AppUi.caption),
          if (when != null) Text(foWhen(when), style: AppUi.caption),
          if ((a['outcome'] ?? '').toString().isNotEmpty) Text('“${a['outcome']}”', style: AppUi.caption.copyWith(fontStyle: FontStyle.italic)),
          if ((a['flags'] as List?)?.isNotEmpty == true) Padding(padding: const EdgeInsets.only(top: 6), child: FoFlagChips([for (final f in a['flags'] as List) WfCrm.flagLabel('$f')])),
        ])),
        crmStateChip('${a['state'] ?? a['status']}'),
      ]),
    );
  }
}

/// Call / WhatsApp / E-mail buttons. After the phone app opens, "How did it go?" is asked and the
/// answer is logged as a done activity on the lead / deal / contact.
class CrmContactButtons extends StatelessWidget {
  final String name;
  final String? phone, whatsapp, email;
  final String? leadId, dealId, contactId;
  final VoidCallback? onLogged;
  const CrmContactButtons({super.key, required this.name, this.phone, this.whatsapp, this.email, this.leadId, this.dealId, this.contactId, this.onLogged});

  Future<void> _go(BuildContext context, CrmChannel ch) async {
    final uri = switch (ch) {
      CrmChannel.call => Uri(scheme: 'tel', path: phone ?? whatsapp),
      CrmChannel.whatsapp => Uri.parse('https://wa.me/${WfCrm.waDigits((whatsapp ?? phone)!, WfCrm.callingCodeOf(WfIdentity.rules.country))}'),
      CrmChannel.email => Uri(scheme: 'mailto', path: email),
    };
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) throw Exception();
    } catch (_) {
      if (context.mounted) showError(context, const WfApiError(0, 'NO_APP', 'No app on this phone can open this.'));
      return;
    }
    if (!context.mounted) return;
    final outcome = await crmAskOutcome(context, ch, name);
    if (outcome == null) return;
    try {
      final r = await WfCrm.logActivity(WfCrm.outcomeActivity(ch, clientRef: WfApi.newRef(), outcome: outcome.$1, result: outcome.$2,
          leadId: leadId, dealId: dealId, contactId: contactId, name: name));
      if (context.mounted) showDone(context, r.queued ? 'Saved on this phone — sent when you are online' : 'Logged');
      onLogged?.call();
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasPhone = (phone ?? '').isNotEmpty, hasWa = (whatsapp ?? phone ?? '').isNotEmpty, hasMail = (email ?? '').isNotEmpty;
    Widget b(IconData i, String l, bool on, CrmChannel ch) => Expanded(child: AppButton(label: l, icon: i, kind: AppButtonKind.secondary, height: 44,
        onPressed: on ? () => _go(context, ch) : null));
    return Row(children: [
      b(Icons.call_rounded, 'Call', hasPhone, CrmChannel.call),
      const SizedBox(width: 8),
      b(Icons.chat_rounded, 'WhatsApp', hasWa, CrmChannel.whatsapp),
      const SizedBox(width: 8),
      b(Icons.mail_rounded, 'E-mail', hasMail, CrmChannel.email),
    ]);
  }
}

const List<String> kCrmResults = ['Interested', 'Call back', 'No answer', 'Not interested', 'Meeting fixed'];

/// "How did it go?" → (outcome, result) or null when skipped.
Future<(String, String?)?> crmAskOutcome(BuildContext context, CrmChannel ch, String name) {
  final c = TextEditingController();
  String? result;
  return showModalBottomSheet<(String, String?)>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) => Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('How did it go?', style: AppUi.title),
        Text(switch (ch) { CrmChannel.call => 'Call with $name', CrmChannel.whatsapp => 'WhatsApp to $name', CrmChannel.email => 'E-mail to $name' }, style: AppUi.caption),
        const SizedBox(height: 10),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final r in kCrmResults) ChoiceChip(label: Text(r), selected: result == r, onSelected: (on) => set(() => result = on ? r : null)),
        ]),
        const SizedBox(height: 10),
        TextField(controller: c, maxLength: 2000, minLines: 2, maxLines: 4, decoration: fieldDecoration('Notes (optional)')),
        Row(children: [
          Expanded(child: AppButton(label: 'Skip', kind: AppButtonKind.ghost, onPressed: () => Navigator.pop(ctx))),
          const SizedBox(width: 8),
          Expanded(child: AppButton(label: 'Save', icon: Icons.check_rounded, onPressed: () => Navigator.pop(ctx, (c.text, result)))),
        ]),
      ]),
    )),
  // v10.10 (audit M15): dispose the per-call controller after the sheet closes
  // (delayed past its exit animation, which still builds the TextField).
  ).whenComplete(() => Future.delayed(const Duration(milliseconds: 500), c.dispose));
}

/// Date and time picker; returns a local DateTime.
/// v10.10 (CRM rules): [notBefore] (the linked record's creation) is the earliest day; never before today.
Future<DateTime?> crmPickDateTime(BuildContext context, DateTime initial, {DateTime? notBefore}) async {
  final n = DateTime.now();
  final e = crmEarliest(notBefore);
  final first = DateTime(e.year, e.month, e.day);
  if (initial.isBefore(first)) initial = first;
  final d = await showDatePicker(context: context, initialDate: initial, firstDate: first,
      lastDate: DateTime(n.year, n.month, n.day).add(const Duration(days: 730)));
  if (d == null || !context.mounted) return null;
  final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial));
  if (t == null) return null;
  return DateTime(d.year, d.month, d.day, t.hour, t.minute);
}

/// v10.10 (CRM rules): when a record was made — its created_at, or recordedAt for a record made on this phone.
DateTime? crmCreatedAt(Map? r) {
  final v = r?['created_at'] ?? r?['recordedAt'] ?? r?['recorded_at'];
  return v == null ? null : DateTime.tryParse('$v')?.toLocal();
}

/// v10.10 (CRM rules): earliest plannedAt = max(now, the linked record's creation).
DateTime crmEarliest(DateTime? created) {
  final n = DateTime.now();
  return created != null && created.isAfter(n) ? created : n;
}

/// Plan an activity (type, subject, date-time, reminder) or log one done now. Returns true when saved.
/// v10.10 (CRM rules): [createdAt] is the linked lead / deal / contact's creation (earliest plannedAt).
Future<bool> crmAddActivity(BuildContext context, {required String name, String? leadId, String? dealId, String? contactId, DateTime? createdAt}) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
    builder: (_) => _AddActivitySheet(name: name, leadId: leadId, dealId: dealId, contactId: contactId, createdAt: createdAt),
  );
  return saved == true;
}

class _AddActivitySheet extends StatefulWidget {
  final String name;
  final String? leadId, dealId, contactId;
  final DateTime? createdAt;
  const _AddActivitySheet({required this.name, this.leadId, this.dealId, this.contactId, this.createdAt});
  @override
  State<_AddActivitySheet> createState() => _AddActivitySheetState();
}

class _AddActivitySheetState extends State<_AddActivitySheet> {
  final _subject = TextEditingController(), _notes = TextEditingController();

  // v10.10 (audit M15): release the controllers this State owns.
  @override
  void dispose() {
    _subject.dispose();
    _notes.dispose();
    super.dispose();
  }
  final String _ref = WfApi.newRef();   // one per sheet: a retry never makes a second activity
  String _type = 'follow_up';
  bool _done = false, _saving = false;
  late DateTime _at;
  int _reminder = 15;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _at = DateTime(n.year, n.month, n.day + 1, 10);
    // v10.10 (CRM rules): never default before the linked record existed
    final e = crmEarliest(widget.createdAt);
    if (_at.isBefore(e)) _at = DateTime(e.year, e.month, e.day + 1, 10);
  }

  Future<void> _save() async {
    if (_subject.text.trim().length < 2) {
      showError(context, const WfApiError(400, 'VALIDATION', 'Enter the subject'));
      return;
    }
    // v10.10 (CRM rules): plannedAt after now and not before the linked record was made
    if (!_done && !_at.isAfter(crmEarliest(widget.createdAt))) {
      showError(context, const WfApiError(400, 'VALIDATION', 'Pick a time in the future, after this record was added'));
      return;
    }
    setState(() => _saving = true);
    try {
      final r = await WfCrm.logActivity({
        'clientRef': _ref, 'type': _type, 'subject': _subject.text.trim(), 'notes': _notes.text.trim().isEmpty ? null : _notes.text.trim(),
        'leadId': widget.leadId, 'dealId': widget.dealId, 'contactId': widget.contactId,
        if (_done) 'done': true else ...{'plannedAt': WfCrm.isoWithOffset(_at), 'reminderMin': _reminder},
      });
      if (!mounted) return;
      showDone(context, r.queued ? 'Saved on this phone — sent when you are online' : _done ? 'Logged' : 'Planned');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_done ? 'Log activity' : 'Plan activity', style: AppUi.title),
        Text(widget.name, style: AppUi.caption),
        const SizedBox(height: 10),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in kCrmActivityTypes.entries.where((e) => e.key != 'visit'))
            ChoiceChip(avatar: Icon(crmTypeIcon(e.key), size: 16), label: Text(e.value), selected: _type == e.key, onSelected: (_) => setState(() => _type = e.key)),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _subject, maxLength: 200, decoration: fieldDecoration('Subject *')),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _done, onChanged: (v) => setState(() => _done = v), title: const Text('Already done')),
        if (!_done) ...[
          AppCard(
            onTap: () async { final d = await crmPickDateTime(context, _at, notBefore: widget.createdAt); if (d != null) setState(() => _at = d); },
            child: Row(children: [
              Icon(Icons.event_rounded, color: AppColors.tealLight),
              const SizedBox(width: 10),
              Expanded(child: Text(foWhen(_at.toIso8601String()), style: AppUi.body)),
              Icon(Icons.edit_rounded, size: 16, color: AppColors.textMuted),
            ]),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 6, children: [
            for (final m in const [0, 15, 60, 1440])
              ChoiceChip(label: Text(m == 0 ? 'No reminder' : m == 1440 ? '1 day before' : m == 60 ? '1 hour before' : '15 min before'),
                  selected: _reminder == m, onSelected: (_) => setState(() => _reminder = m)),
          ]),
        ],
        const SizedBox(height: 8),
        TextField(controller: _notes, maxLength: 4000, minLines: 1, maxLines: 4, decoration: fieldDecoration('Notes (optional)')),
        AppButton(label: _done ? 'Log' : 'Plan', icon: Icons.check_rounded, loading: _saving, onPressed: _save),
      ])),
    );
  }
}

/// Complete an activity: outcome, result, next step (pre-filled: follow-up call tomorrow 10:00).
Future<bool> crmComplete(BuildContext context, Map a, {String? name}) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
    builder: (_) => CrmOutcomeSheet(title: 'Complete', subtitle: '${a['subject'] ?? ''}', name: name ?? '${a['related'] ?? a['subject'] ?? ''}',
        onSave: (outcome, result, next) => WfCrm.complete('${a['id']}', {'outcome': outcome, 'result': result, 'next': next})),
  );
  return r == true;
}

/// Outcome + result + optional next step; [onSave] sends it (shared by "complete" and visit check-out).
class CrmOutcomeSheet extends StatefulWidget {
  final String title, subtitle, name;
  final Future<dynamic> Function(String? outcome, String? result, Map<String, dynamic>? next) onSave;
  /// v10.10 (CRM rules): the done time (check-out fix); null = now.
  final DateTime? doneAt;
  const CrmOutcomeSheet({super.key, required this.title, required this.subtitle, required this.name, required this.onSave, this.doneAt});
  @override
  State<CrmOutcomeSheet> createState() => _CrmOutcomeSheetState();
}

class _CrmOutcomeSheetState extends State<CrmOutcomeSheet> {
  final _outcome = TextEditingController(), _nextSubject = TextEditingController();

  // v10.10 (audit M15): release the controllers this State owns.
  @override
  void dispose() {
    _outcome.dispose();
    _nextSubject.dispose();
    super.dispose();
  }
  String? _result;
  bool _withNext = true, _saving = false;
  String _nextType = 'call';
  late DateTime _nextAt;

  @override
  void initState() {
    super.initState();
    final d = WfCrm.defaultNext(widget.name, DateTime.now());
    _nextSubject.text = '${d['subject']}';
    _nextAt = DateTime.parse('${d['plannedAt']}').toLocal();
  }

  Future<void> _save() async {
    // v10.10 (CRM rules): next.plannedAt after now and after the done time (done = now, or the check-out fix)
    final doneAt = widget.doneAt ?? DateTime.now();
    if (_withNext && _nextSubject.text.trim().length >= 2 && (!_nextAt.isAfter(DateTime.now()) || !_nextAt.isAfter(doneAt))) {
      showError(context, const WfApiError(400, 'VALIDATION', 'The next step must be later than now'));
      return;
    }
    setState(() => _saving = true);
    try {
      final next = _withNext && _nextSubject.text.trim().length >= 2
          ? {'type': _nextType, 'subject': _nextSubject.text.trim(), 'plannedAt': WfCrm.isoWithOffset(_nextAt)}
          : null;
      final r = await widget.onSave(_outcome.text.trim().isEmpty ? null : _outcome.text.trim(), _result, next);
      if (!mounted) return;
      showDone(context, r is FoResult && r.queued ? 'Saved on this phone — sent when you are online' : 'Saved');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.title, style: AppUi.title),
        Text(widget.subtitle, style: AppUi.caption),
        const SizedBox(height: 10),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final r in kCrmResults) ChoiceChip(label: Text(r), selected: _result == r, onSelected: (on) => setState(() => _result = on ? r : null)),
        ]),
        const SizedBox(height: 8),
        TextField(controller: _outcome, maxLength: 2000, minLines: 2, maxLines: 4, decoration: fieldDecoration('What happened?')),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _withNext, onChanged: (v) => setState(() => _withNext = v), title: const Text('Next step')),
        if (_withNext) ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in kCrmActivityTypes.entries.where((e) => const {'call', 'meeting', 'visit', 'whatsapp', 'follow_up'}.contains(e.key)))
              ChoiceChip(label: Text(e.value), selected: _nextType == e.key, onSelected: (_) => setState(() => _nextType = e.key)),
          ]),
          const SizedBox(height: 8),
          TextField(controller: _nextSubject, maxLength: 200, decoration: fieldDecoration('Next step')),
          AppCard(
            onTap: () async { final d = await crmPickDateTime(context, _nextAt, notBefore: widget.doneAt); if (d != null) setState(() => _nextAt = d); },
            child: Row(children: [
              Icon(Icons.event_rounded, color: AppColors.tealLight),
              const SizedBox(width: 10),
              Expanded(child: Text(foWhen(_nextAt.toIso8601String()), style: AppUi.body)),
              Icon(Icons.edit_rounded, size: 16, color: AppColors.textMuted),
            ]),
          ),
          const SizedBox(height: 8),
        ],
        AppButton(label: 'Save', icon: Icons.check_rounded, loading: _saving, onPressed: _save),
      ])),
    );
  }
}

/// Complete / cancel a planned activity from any list.
Future<void> crmActivityActions(BuildContext context, Map a, {String? name, VoidCallback? onChanged}) async {
  if (a['status'] != 'planned') return;
  final pick = await showModalBottomSheet<String>(context: context, builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
    if (a['type'] == 'visit')
      ListTile(leading: Icon(Icons.add_location_alt_rounded, color: AppColors.tealLight), title: const Text('Check in now (GPS + photo)'),
          onTap: () => Navigator.pop(ctx, 'visit')),
    ListTile(leading: Icon(Icons.check_circle_rounded, color: AppColors.success), title: const Text('Done — add the outcome'), onTap: () => Navigator.pop(ctx, 'done')),
    ListTile(leading: Icon(Icons.block_rounded, color: AppColors.error), title: const Text('Cancel it'), onTap: () => Navigator.pop(ctx, 'cancel')),
  ])));
  if (pick == null || !context.mounted) return;
  if (pick == 'visit') {
    await Get.to(() => CrmVisitScreen(activity: a), preventDuplicates: false);
    onChanged?.call();
    return;
  }
  final changed = pick == 'done' ? await crmComplete(context, a, name: name) : await crmCancel(context, a);
  if (changed) onChanged?.call();
}

/// Cancel with a reason (≥ 3 letters). Returns true when cancelled.
Future<bool> crmCancel(BuildContext context, Map a) async {
  final c = TextEditingController();
  final reason = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
    title: const Text('Cancel activity'),
    content: TextField(controller: c, autofocus: true, maxLength: 500, decoration: fieldDecoration('Reason *')),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Back')),
      FilledButton(onPressed: () => c.text.trim().length >= 3 ? Navigator.pop(ctx, c.text.trim()) : null, child: const Text('Cancel activity')),
    ],
  ));
  // v10.10 (audit M15): dispose the per-call controller once the dialog has closed.
  Future.delayed(const Duration(milliseconds: 500), c.dispose);
  if (reason == null) return false;
  try {
    await WfCrm.cancel('${a['id']}', reason);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

/// A reason from a company list (lost / disqualify reasons) plus a note. Null = cancelled.
Future<(String?, String?)?> crmPickReason(BuildContext context, String title, List<Map> reasons) async {
  String? reasonId;
  final note = TextEditingController();
  return showModalBottomSheet<(String?, String?)>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) => Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: AppUi.title),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final r in reasons) ChoiceChip(label: Text(foName(r)), selected: reasonId == r['id'], onSelected: (on) => set(() => reasonId = on ? '${r['id']}' : null)),
        ]),
        const SizedBox(height: 8),
        TextField(controller: note, maxLength: 1000, minLines: 1, maxLines: 3, decoration: fieldDecoration('Note')),
        AppButton(label: 'Save', icon: Icons.check_rounded, onPressed: () {
          if (reasonId == null && note.text.trim().isEmpty) return;   // the server needs a reason or a note
          Navigator.pop(ctx, (reasonId, note.text.trim().isEmpty ? null : note.text.trim()));
        }),
      ]),
    )),
  // v10.10 (audit M15): dispose the per-call controller after the sheet closes.
  ).whenComplete(() => Future.delayed(const Duration(milliseconds: 500), note.dispose));
}

/// Pick one item of a company list (sources …); returns its id or '' to clear.
Future<String?> crmPick(BuildContext context, String title, List<Map> items, String? current) => foPickFromList(context, title, items, current);

/// A labelled value that opens a picker (same look as the Field Operations forms).
class CrmPickField extends StatelessWidget {
  final String label, value;
  final VoidCallback onTap;
  const CrmPickField({super.key, required this.label, required this.value, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppUi.rInput),
        child: InputDecorator(
          decoration: fieldDecoration(label, suffix: const Icon(Icons.expand_more_rounded)),
          child: Text(value.isEmpty ? 'Choose' : value, style: value.isEmpty ? AppUi.caption : AppUi.body),
        ),
      );
}

/// Money in the company currency (its decimals).
String crmMoney(dynamic v, dynamic currency) => money(v, currency);

// ── CRM 2 (v10.9) ───────────────────────────────────────────────────────────

Widget crmQuoteChip(String? s) => StatusChip(
      label: WfCrm.quoteStatusLabel(s),
      tone: switch (s) { 'accepted' => ChipTone.success, 'sent' => ChipTone.info, 'rejected' || 'expired' || 'cancelled' => ChipTone.neutral, _ => ChipTone.warning },
    );

Widget crmCommissionChip(String? s) => StatusChip(
      label: WfCrm.commissionStatusLabel(s),
      tone: switch (s) {
        'paid' || 'recovered' => ChipTone.success, 'approved' || 'in_payout' => ChipTone.info, 'pending_recovery' => ChipTone.danger,
        'cancelled' || 'rejected' => ChipTone.neutral, _ => ChipTone.warning,
      },
    );

/// My target this month: one progress bar per metric that has a target (GET /crm/performance).
class CrmTargetCard extends StatelessWidget {
  final Map<String, dynamic> perf;
  final dynamic currency;
  final VoidCallback? onTap;
  const CrmTargetCard(this.perf, {super.key, this.currency, this.onTap});

  @override
  Widget build(BuildContext context) {
    final target = (perf['target'] as Map?) ?? const {};
    final actual = (perf['actual'] as Map?) ?? const {};
    final ach = (perf['achievement'] as Map?) ?? const {};
    final rows = [for (final m in WfCrm.targetMetrics) if (WfCrm.progressOf(target[m.$1], actual[m.$1]) != null) m];
    String v(dynamic x, bool isMoney) => isMoney ? crmMoney(x, currency) : '${WfCrm.num0(x) == WfCrm.num0(x).roundToDouble() ? WfCrm.num0(x).toStringAsFixed(0) : WfCrm.num0(x)}';
    return SectionCard(title: 'My target · ${perf['month'] ?? ''}', children: [
      if (rows.isEmpty)
        Text('No target is set for you this month.', style: AppUi.caption)
      else ...[
        for (final m in rows) ...[
          Row(children: [
            Expanded(child: Text(m.$2, style: AppUi.body)),
            Text('${v(actual[m.$1], m.$3)} / ${v(target[m.$1], m.$3)}', style: AppUi.caption),
            if (ach[m.$1] != null) Text('  ${ach[m.$1]}%', style: AppUi.caption.copyWith(fontWeight: FontWeight.w800,
                color: WfCrm.num0(ach[m.$1]) >= 100 ? AppColors.success : AppColors.tealLight)),
          ]),
          const SizedBox(height: 4),
          ClipRRect(borderRadius: BorderRadius.circular(999), child: LinearProgressIndicator(
            value: WfCrm.progressOf(target[m.$1], actual[m.$1]), minHeight: 7, backgroundColor: AppColors.tealSurface,
            color: WfCrm.num0(ach[m.$1]) >= 100 ? AppColors.success : AppColors.tealLight)),
          const SizedBox(height: 10),
        ],
        if (perf['score'] != null) InfoRow('Score', '${perf['score']}', color: AppColors.tealLight),
      ],
      if (onTap != null) Align(alignment: AlignmentDirectional.centerEnd, child: TextButton(onPressed: onTap, child: const Text('Details'))),
    ]);
  }
}
