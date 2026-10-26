// ═══════════════════════════════════════════════════════════════════════════
// crm_lead_form_screen.dart — Add / edit a lead (v10.8, D-104, MOBILE_API.md §25.2)
//   name, phone / WhatsApp / e-mail (one is needed; country formats, D-102), company, title, city,
//   address, source, rating, expected value (company currency decimals), timeline, notes.
//   Possible duplicates (409 POSSIBLE_DUPLICATE) are shown; the user may save anyway.
//   New leads work offline (kept on the phone with their clientRef, sent later).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_identity.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../../ui/unsaved_guard.dart';
import '../../ui/wf_identity_fields.dart';
import '../SelfService/self_service_ui.dart';
import 'crm_widgets.dart';
import '../../Services/wf_errors.dart';

/// Shows the server's duplicate candidates; true = save anyway.
Future<bool> crmConfirmDuplicates(BuildContext context, WfApiError e) async {
  final cands = WfCrm.duplicateCandidates(e.data);
  final go = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: const Text('This may already exist'),
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final c in cands.take(5))
        ListTile(
          dense: true, contentPadding: EdgeInsets.zero,
          leading: Icon(c['type'] == 'contact' ? Icons.contacts_rounded : Icons.person_search_rounded, color: AppColors.warning),
          title: Text('${c['code'] ?? ''} · ${c['name'] ?? ''}'),
          subtitle: Text([c['phone'], c['email'], if (c['owner'] != null) 'owner ${c['owner']}', (c['reasons'] as List? ?? const []).join(', ')]
              .where((x) => x != null && '$x'.isNotEmpty).join(' · ')),
        ),
      const SizedBox(height: 6),
      Text('Save anyway only if this is really someone else.', style: AppUi.caption),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save anyway')),
    ],
  ));
  return go == true;
}

class CrmLeadFormScreen extends StatefulWidget {
  /// The lead to edit (null = new lead).
  final Map<String, dynamic>? lead;
  const CrmLeadFormScreen({super.key, this.lead});
  @override
  State<CrmLeadFormScreen> createState() => _CrmLeadFormScreenState();
}

class _CrmLeadFormScreenState extends State<CrmLeadFormScreen> {
  final _name = TextEditingController(), _phone = TextEditingController(), _wa = TextEditingController(), _email = TextEditingController();
  final _company = TextEditingController(), _title = TextEditingController(), _city = TextEditingController(), _address = TextEditingController();
  final _value = TextEditingController(), _timeline = TextEditingController(), _notes = TextEditingController();
  String _clientRef = WfApi.newRef();   // one per draft: a re-send never makes a second lead
  String? _sourceId, _rating, _affiliateId;
  List<Map> _affiliates = const [];
  bool _affiliatesOn = false;   // v10.9: CRM 2 affiliates in the package (pick list kept for offline use)
  Map<String, dynamic>? _home;
  IdentityRules _id = WfIdentity.rules;
  final Map<String, String> _errors = {};
  bool _saving = false;
  // v10.10 (run 1, CR5): Save scrolls to the first field with a message
  final Map<String, GlobalKey> _keys = {for (final k in const ['fullName', 'phone', 'whatsapp', 'email']) k: GlobalKey()};
  // v10.10 (run 1, G3): what the fields held when the form opened (Back asks when it changed)
  late final Map<String, String> _start;

  bool get _edit => widget.lead != null;

  Map<String, String> _snapshot() => {
        for (final (k, c) in [('n', _name), ('p', _phone), ('w', _wa), ('e', _email), ('c', _company), ('t', _title), ('ci', _city),
            ('a', _address), ('v', _value), ('tl', _timeline), ('no', _notes)]) k: c.text,
        's': _sourceId ?? '', 'r': _rating ?? '', 'af': _affiliateId ?? '',
      };

  @override
  void initState() {
    super.initState();
    WfIdentity.load().then((r) { if (mounted) setState(() => _id = r); });
    () async {
      // 26 Oct (stale-data audit): the kept sources at once, then the fresh /crm/home replaces them
      await crmHomeLive((h) { if (mounted && h != null) setState(() => _home = h); });
      if ((await WfCrm.parts()).affiliates) {
        try {
          final a = WfCrm.items(await WfCrm.affiliates());
          if (mounted) setState(() { _affiliates = a; _affiliatesOn = true; });
        } catch (_) {/* not entitled or offline without a kept list: no picker */}
      }
    }();
    final l = widget.lead;
    if (l != null) {
      String v(String k) => '${l[k] ?? ''}';
      _name.text = v('full_name'); _phone.text = v('phone'); _wa.text = v('whatsapp'); _email.text = v('email');
      _company.text = v('company_name'); _title.text = v('title'); _city.text = v('city'); _address.text = v('address');
      _value.text = l['expected_value'] == null ? '' : v('expected_value'); _timeline.text = v('timeline'); _notes.text = v('notes');
      _sourceId = l['source_id']?.toString(); _rating = l['rating']?.toString(); _affiliateId = l['affiliate_id']?.toString();
    }
    _start = _snapshot();   // taken after the edit values are filled in
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _wa, _email, _company, _title, _city, _address, _value, _timeline, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map> get _sources => [for (final e in (((_home?['lists'] as Map?)?['sources']) as List? ?? const [])) e as Map];
  String? _t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  bool _validate() {
    _errors.clear();
    if (_name.text.trim().length < 2) _errors['fullName'] = 'Enter the name';
    for (final (key, c) in [('phone', _phone), ('whatsapp', _wa)]) {
      if (c.text.trim().isEmpty) continue;
      final (err, v) = phoneCheck(c.text, _id);
      if (err != null) { _errors[key] = err; } else { c.text = v; }
    }
    // v10.10 (run 1, CR3): "bad@" is not an e-mail, and does not count as the way to reach the person
    if (_t(_email) != null && !WfCrm.isEmail(_email.text)) _errors['email'] = 'Enter a valid e-mail, e.g. name@company.com';
    if (_t(_phone) == null && _t(_wa) == null && _t(_email) == null) _errors['phone'] = 'Enter a phone, WhatsApp or e-mail';
    setState(() {});
    if (_errors.isNotEmpty) {
      final first = const ['fullName', 'phone', 'whatsapp', 'email'].where(_errors.containsKey).firstOrNull;
      final ctx = first == null ? null : _keys[first]!.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 300), alignment: 0.2);
    }
    return _errors.isEmpty;
  }

  /// v10.10 (run 1): a message under a field goes as soon as the field is changed. A phone,
  /// WhatsApp or e-mail typed also clears "Enter a phone, WhatsApp or e-mail".
  void _clear(String key) {
    var changed = _errors.remove(key) != null;
    if (key != 'fullName' && _errors['phone'] == 'Enter a phone, WhatsApp or e-mail') changed = _errors.remove('phone') != null || changed;
    if (changed) setState(() {});
  }

  // Contract (16 Oct, final): PUT /crm/leads/:id replaces the WHOLE lead (null clears a field).
  // An edit therefore sends every field, and a field the user did not touch keeps the lead's own
  // value (never null because the form could not show it, e.g. affiliates not loaded).
  Object? _keep(String startKey, String leadKey, Object? now) {
    final l = widget.lead;
    if (l == null) return now;
    final cur = _snapshot()[startKey];
    if (cur == _start[startKey] && now == null) return l[leadKey];
    return now;
  }

  Map<String, dynamic> _body({bool allowDuplicate = false}) => {
        if (!_edit) 'clientRef': _clientRef,
        'fullName': _name.text.trim(), 'phone': _keep('p', 'phone', _t(_phone)), 'whatsapp': _keep('w', 'whatsapp', _t(_wa)),
        'email': _keep('e', 'email', _t(_email)), 'companyName': _keep('c', 'company_name', _t(_company)), 'title': _keep('t', 'title', _t(_title)),
        'city': _keep('ci', 'city', _t(_city)), 'address': _keep('a', 'address', _t(_address)), 'sourceId': _keep('s', 'source_id', _sourceId),
        'rating': _keep('r', 'rating', _rating), 'expectedValue': _keep('v', 'expected_value', WfApi.amountWire(_value.text)), 'timeline': _keep('tl', 'timeline', _t(_timeline)),
        'notes': _keep('no', 'notes', _t(_notes)),
        if (_affiliatesOn) 'affiliateId': _affiliateId else if (_edit) 'affiliateId': widget.lead!['affiliate_id'],
        if (allowDuplicate) 'allowDuplicate': true,
      };

  Future<void> _save({bool allowDuplicate = false}) async {
    if (_saving || !_validate()) return;
    setState(() => _saving = true);
    try {
      if (_edit) {
        if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): editing is online-only (adding works offline)
        if (!mounted) return;
        await WfWait.run(context, () => WfCrm.editLead('${widget.lead!['id']}', _body(allowDuplicate: allowDuplicate)), what: WfWait.saving);
        if (mounted) { showDone(context, 'Saved'); Navigator.pop(context, true); }
        return;
      }
      final r = await WfCrm.createLead(_body(allowDuplicate: allowDuplicate));
      if (!mounted) return;
      showDone(context, r.queued ? 'Saved on this phone — sent when you are online' : 'Lead ${r.answer?['code'] ?? ''} added');
      _clientRef = WfApi.newRef();
      Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (e.code == 'POSSIBLE_DUPLICATE') {
        setState(() => _saving = false);
        if (mounted && await crmConfirmDuplicates(context, e)) await _save(allowDuplicate: true);
        return;
      }
      if (e.status == 400) {
        const shown = {'fullName', 'phone', 'whatsapp', 'email'};
        setState(() => _errors[e.field != null && shown.contains(e.field) ? e.field! : 'server'] = WfErrors.fieldText(e));
      }
      if (mounted) showError(context, e);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cur = _home?['currency'];
    return UnsavedGuard(
      isDirty: () => !_saving && UnsavedGuard.changed(_start, _snapshot()),
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: _edit ? 'Edit lead' : 'Add lead', subtitle: _edit ? '${widget.lead!['code'] ?? ''}' : 'A new enquiry'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Save lead', icon: Icons.check_rounded, loading: _saving, onPressed: () => _save())),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: 1, title: 'Person', children: [
          TextField(key: _keys['fullName'], controller: _name, maxLength: 160, textCapitalization: TextCapitalization.words,
              onChanged: (_) => _clear('fullName'),
              decoration: fieldDecoration('Name *').copyWith(errorText: _errors['fullName'])),
          TextField(key: _keys['phone'], controller: _phone, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)],
              onChanged: (_) => _clear('phone'),
              decoration: fieldDecoration('Phone', hint: phoneHint(_id)).copyWith(errorText: _errors['phone'])),
          TextField(key: _keys['whatsapp'], controller: _wa, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)],
              onChanged: (_) => _clear('whatsapp'),
              decoration: fieldDecoration('WhatsApp', hint: phoneHint(_id)).copyWith(errorText: _errors['whatsapp'])),
          TextField(key: _keys['email'], controller: _email, maxLength: 160, keyboardType: TextInputType.emailAddress,
              onChanged: (_) => _clear('email'),
              decoration: fieldDecoration('E-mail').copyWith(errorText: _errors['email'])),
          TextField(controller: _company, maxLength: 160, textCapitalization: TextCapitalization.words, decoration: fieldDecoration('Company')),
          TextField(controller: _title, maxLength: 160, decoration: fieldDecoration('Job title')),
        ]),
        SectionCard(number: 2, title: 'Enquiry', children: [
          CrmPickField(label: 'Source', value: foName(_sources.cast<Map?>().firstWhere((s) => s?['id'] == _sourceId, orElse: () => null)),
              onTap: () async { final v = await crmPick(context, 'Source', _sources, _sourceId); if (v != null) setState(() => _sourceId = v.isEmpty ? null : v); }),
          if (_affiliatesOn)
            CrmPickField(label: 'Affiliate (agent / referrer)', value: foName(_affiliates.cast<Map?>().firstWhere((a) => a?['id'] == _affiliateId, orElse: () => null)),
                onTap: () async { final v = await crmPick(context, 'Affiliate', _affiliates, _affiliateId); if (v != null) setState(() => _affiliateId = v.isEmpty ? null : v); }),
          Text('Rating', style: AppUi.caption),
          Wrap(spacing: 6, children: [
            for (final r in const ['hot', 'warm', 'cold'])
              ChoiceChip(label: Text(r[0].toUpperCase() + r.substring(1)), selected: _rating == r, onSelected: (on) => setState(() => _rating = on ? r : null)),
          ]),
          const SizedBox(height: 8),
          TextField(controller: _value, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [amountInput(cur)],
              decoration: fieldDecoration('Expected value${cur == null ? '' : ' ($cur)'}')),
          TextField(controller: _timeline, maxLength: 80, decoration: fieldDecoration('Timeline', hint: 'e.g. within a month')),
        ]),
        SectionCard(number: 3, title: 'Address & notes', children: [
          TextField(controller: _city, maxLength: 80, textCapitalization: TextCapitalization.words, decoration: fieldDecoration('City')),
          TextField(controller: _address, maxLength: 500, minLines: 1, maxLines: 3, decoration: fieldDecoration('Address')),
          TextField(controller: _notes, maxLength: 4000, minLines: 1, maxLines: 5, decoration: fieldDecoration('Notes')),
        ]),
      ],
      ),
    );
  }
}
