// ═══════════════════════════════════════════════════════════════════════════
// crm_contacts_screen.dart — Contacts (v10.8, D-104, MOBILE_API.md §25.6)
//   search, a contact's page (call / WhatsApp / e-mail, deals, leads, activities, visit), add a
//   contact (country phone formats, optional map point here, messaging consent asked of the
//   customer — Part G; works offline; possible duplicates shown).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_identity.dart';
import '../../ui/app_ui.dart';
import '../../ui/unsaved_guard.dart';
import '../../ui/wf_identity_fields.dart';
import '../SelfService/self_service_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoQueuedCards;
import 'crm_deal_screen.dart';
import 'crm_lead_form_screen.dart' show crmConfirmDuplicates;
import 'crm_lead_screen.dart';
import 'crm_visit_screen.dart';
import 'crm_widgets.dart';
import '../../Services/wf_errors.dart';

class CrmContactsScreen extends StatefulWidget {
  const CrmContactsScreen({super.key});
  @override
  State<CrmContactsScreen> createState() => _CrmContactsScreenState();
}

class _CrmContactsScreenState extends State<CrmContactsScreen> {
  String _q = '';
  Timer? _debounce;
  Map<String, dynamic>? _data;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  int _req = 0;   // Audit (15 Oct): only the latest search/tab answer is shown (a slow older one is ignored)

  Future<void> _load() async {
    final req = ++_req;
    try {
      final d = await WfCrm.contacts(q: _q);
      if (mounted && req == _req) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _data == null ? const <Map<String, dynamic>>[] : WfCrm.items(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'Contacts', subtitle: 'Your company’s customers'),
      onRefresh: _load,
      bottomBar: AppBottomBar(child: AppButton(label: 'Add contact', icon: Icons.person_add_rounded, onPressed: () async {
        if (await Get.to(() => const CrmContactFormScreen()) == true) _load();
      })),
      children: [
        TextField(
          decoration: fieldDecoration('Search name, phone, company…', suffix: const Icon(Icons.search_rounded)),
          onChanged: (v) { _q = v.trim(); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 400), _load); },
        ),
        const SizedBox(height: 10),
        if (_data?['offline'] == true)
          AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning, message: '${netOfflineLabel()}: the last list you saw.'),
        const FoQueuedCards(kind: 'crm_contact', nameKey: 'fullName', fallback: 'Contact'),
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        if (_error != null && _data == null)
          AppNoDataYet(what: 'your contacts', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.contacts_rounded, title: 'No contacts', message: 'Add a customer, or convert a lead.')
        else
          for (final c in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AppCard(
                onTap: () async { await Get.to(() => CrmContactScreen(id: '${c['id']}'), preventDuplicates: false); _load(); },
                child: Row(children: [
                  AppAvatar(name: '${c['full_name'] ?? ''}'),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${c['full_name'] ?? ''}', style: AppUi.title.copyWith(fontSize: 14.5)),
                    Text([c['code'], c['company_name'], c['phone'] ?? c['email']].where((x) => x != null && '$x'.isNotEmpty).join(' · '), style: AppUi.caption),
                  ])),
                  Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
                ]),
              ),
            ),
      ],
    );
  }
}

class CrmContactScreen extends StatefulWidget {
  final String id;
  const CrmContactScreen({super.key, required this.id});
  @override
  State<CrmContactScreen> createState() => _CrmContactScreenState();
}

class _CrmContactScreenState extends State<CrmContactScreen> {
  Map<String, dynamic>? _c;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await WfCrm.contact(widget.id);
      if (mounted) setState(() { _c = c; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final name = '${c?['full_name'] ?? ''}';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CONTACT ${c?['code'] ?? ''}', title: name.isEmpty ? 'Contact' : name, subtitle: c?['company_name']?.toString()),
      onRefresh: _load,
      children: [
        // Owner (17 Oct): never an error — a failed refresh keeps the data on screen; nothing saved yet: AppNoDataYet
        // (a refusal such as "not found" is explained neutrally)
        if (_error != null && c == null)
          _error is WfApiError && !isPassingProblem(_error!)
              ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(_error!))
              : AppNoDataYet(what: 'this contact', onRefresh: _load)
        else if (c == null)
          const AppLoadingList(count: 3)
        else ...[
          CrmContactButtons(name: name, phone: c['phone']?.toString(), whatsapp: c['whatsapp']?.toString(), email: c['email']?.toString(),
              contactId: widget.id, onLogged: _load),
          const SizedBox(height: 8),
          AppButton(label: 'Visit now', icon: Icons.add_location_alt_rounded, kind: AppButtonKind.secondary, height: 44, onPressed: () async {
            await Get.to(() => CrmVisitScreen(customer: {'kind': 'contact', 'id': widget.id, 'name': name}), preventDuplicates: false);
            _load();
          }),
          SectionCard(title: 'Details', children: [
            for (final (k, label) in const [('phone', 'Phone'), ('whatsapp', 'WhatsApp'), ('email', 'E-mail'), ('job_title', 'Job title'), ('city', 'City'),
                ('address', 'Address'), ('owner_name', 'Owner'), ('notes', 'Notes')])
              if ((c[k] ?? '').toString().isNotEmpty) InfoRow(label, '${c[k]}'),
            InfoRow('Messages allowed', [if (c['consent_whatsapp'] == true) 'WhatsApp', if (c['consent_sms'] == true) 'SMS', if (c['consent_email'] == true) 'E-mail']
                .join(', ').ifEmpty('None')),
            InfoRow('Map point', c['lat'] != null ? 'Saved' : 'Not set', color: c['lat'] != null ? null : AppColors.warning),
          ]),
          for (final (key, title) in const [('deals', 'Deals'), ('leads', 'Leads')])
            if ((c[key] as List? ?? const []).isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(title, style: AppUi.title),
              const SizedBox(height: 6),
              for (final x in (c[key] as List))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: AppCard(
                    onTap: () async {
                      final id = '${(x as Map)['id']}';
                      await Get.to(() => key == 'deals' ? CrmDealScreen(id: id) : CrmLeadScreen(id: id));
                      _load();
                    },
                    child: Row(children: [
                      Expanded(child: Text('${x['code'] ?? ''} · ${x['title'] ?? x['full_name'] ?? ''}', style: AppUi.body)),
                      if (key == 'deals') Text(crmMoney(x['value'], x['currency']), style: AppUi.caption)
                      else crmLeadStatusChip(x['status']?.toString()),
                    ]),
                  ),
                ),
            ],
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Text('Activities', style: AppUi.title)),
            TextButton.icon(icon: const Icon(Icons.add_rounded), label: const Text('Add'),
                onPressed: () async { if (await crmAddActivity(context, name: name, contactId: widget.id, createdAt: crmCreatedAt(c))) _load(); }),
          ]),
          for (final a in (c['activities'] as List? ?? const []))
            Padding(padding: const EdgeInsets.only(bottom: 8), child: CrmActivityTile(a as Map, onTap: () => crmActivityActions(context, a, name: name, onChanged: _load))),
        ],
      ],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

class CrmContactFormScreen extends StatefulWidget {
  const CrmContactFormScreen({super.key});
  @override
  State<CrmContactFormScreen> createState() => _CrmContactFormScreenState();
}

class _CrmContactFormScreenState extends State<CrmContactFormScreen> {
  final _name = TextEditingController(), _phone = TextEditingController(), _wa = TextEditingController(), _email = TextEditingController();
  final _job = TextEditingController(), _city = TextEditingController(), _address = TextEditingController(), _notes = TextEditingController();
  final String _clientRef = WfApi.newRef();
  IdentityRules _id = WfIdentity.rules;
  final Map<String, String> _errors = {};
  bool _consentWa = false, _consentSms = false, _consentEmail = false, _here = false, _saving = false;
  FoFix? _fix;

  @override
  void initState() {
    super.initState();
    WfIdentity.load().then((r) { if (mounted) setState(() => _id = r); });
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _wa, _email, _job, _city, _address, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  /// v10.10 (run 1): a field's message goes as soon as it is changed.
  void _clear(String key) {
    var changed = _errors.remove(key) != null;
    if (key != 'fullName' && _errors['phone'] == 'Enter a phone, WhatsApp or e-mail') changed = _errors.remove('phone') != null || changed;
    if (changed) setState(() {});
  }

  bool get _dirty => !_saving && ([_name, _phone, _wa, _email, _job, _city, _address, _notes].any((c) => c.text.trim().isNotEmpty) || _here);

  Future<void> _save({bool allowDuplicate = false}) async {
    if (_saving) return;
    _errors.clear();
    if (_name.text.trim().length < 2) _errors['fullName'] = 'Enter the name';
    for (final (key, c) in [('phone', _phone), ('whatsapp', _wa)]) {
      if (c.text.trim().isEmpty) continue;
      final (err, v) = phoneCheck(c.text, _id);
      if (err != null) { _errors[key] = err; } else { c.text = v; }
    }
    // v10.10 (run 1, CR3 / CR10): the same rules as a lead — a valid e-mail, and a way to reach the person
    if (_t(_email) != null && !WfCrm.isEmail(_email.text)) _errors['email'] = 'Enter a valid e-mail, e.g. name@company.com';
    if (_t(_phone) == null && _t(_wa) == null && _t(_email) == null) _errors['phone'] = 'Enter a phone, WhatsApp or e-mail';
    if (_here && _fix == null) _errors['map'] = 'Capture the location, or switch "At the customer now" off';
    setState(() {});
    if (_errors.isNotEmpty) return;
    setState(() => _saving = true);
    try {
      final r = await WfCrm.createContact({
        'clientRef': _clientRef, 'fullName': _name.text.trim(), 'phone': _t(_phone), 'whatsapp': _t(_wa), 'email': _t(_email), 'jobTitle': _t(_job),
        'city': _t(_city), 'address': _t(_address), 'notes': _t(_notes), 'consentWhatsapp': _consentWa, 'consentSms': _consentSms, 'consentEmail': _consentEmail,
        if (_here && _fix != null) ...{'lat': _fix!.lat, 'lng': _fix!.lng}, if (allowDuplicate) 'allowDuplicate': true,
      });
      if (!mounted) return;
      showDone(context, r.queued ? 'Saved on this phone — sent when you are online' : 'Contact ${r.answer?['code'] ?? ''} added');
      Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (e.code == 'POSSIBLE_DUPLICATE') {
        setState(() => _saving = false);
        if (mounted && await crmConfirmDuplicates(context, e)) await _save(allowDuplicate: true);
        return;
      }
      if (e.status == 400) setState(() => _errors[e.field ?? 'server'] = WfErrors.fieldText(e));
      if (mounted) showError(context, e);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return UnsavedGuard(
      isDirty: () => _dirty,
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'CRM', title: 'Add contact', subtitle: 'A customer of your company'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Save contact', icon: Icons.check_rounded, loading: _saving, onPressed: () => _save())),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: 1, title: 'Person', children: [
          TextField(controller: _name, maxLength: 160, textCapitalization: TextCapitalization.words, onChanged: (_) => _clear('fullName'),
              decoration: fieldDecoration('Name *').copyWith(errorText: _errors['fullName'])),
          TextField(controller: _phone, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)], onChanged: (_) => _clear('phone'),
              decoration: fieldDecoration('Phone', hint: phoneHint(_id)).copyWith(errorText: _errors['phone'])),
          TextField(controller: _wa, maxLength: 20, keyboardType: TextInputType.phone, inputFormatters: [PhoneFormatter(_id.country)], onChanged: (_) => _clear('whatsapp'),
              decoration: fieldDecoration('WhatsApp', hint: phoneHint(_id)).copyWith(errorText: _errors['whatsapp'])),
          TextField(controller: _email, maxLength: 160, keyboardType: TextInputType.emailAddress, onChanged: (_) => _clear('email'),
              decoration: fieldDecoration('E-mail').copyWith(errorText: _errors['email'])),
          TextField(controller: _job, maxLength: 80, decoration: fieldDecoration('Job title')),
        ]),
        SectionCard(number: 2, title: 'Where', children: [
          TextField(controller: _city, maxLength: 80, textCapitalization: TextCapitalization.words, decoration: fieldDecoration('City')),
          TextField(controller: _address, maxLength: 500, minLines: 1, maxLines: 3, decoration: fieldDecoration('Address')),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _here, title: const Text('At the customer now'),
              subtitle: Text('Saves this place as their map point (used to check visits).', style: AppUi.caption),
              onChanged: (v) async {
                setState(() => _here = v);
                if (v) {
                  try { final f = await FoFix.take(); if (mounted) setState(() => _fix = f); } catch (e) { if (mounted) setState(() => _errors['map'] = WfCrm.locationError); }
                }
              }),
          if (_here) Text(_fix != null ? 'Location captured (accuracy ${_fix!.accuracy.round()} m)' : _errors['map'] ?? 'Getting your location…',
              style: AppUi.caption.copyWith(color: _fix != null ? AppColors.success : AppColors.warning)),
        ]),
        SectionCard(number: 3, title: 'Messages the customer agrees to', children: [
          Text('Ask the customer first.', style: AppUi.caption),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _consentWa, onChanged: (v) => setState(() => _consentWa = v == true), title: const Text('WhatsApp')),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _consentSms, onChanged: (v) => setState(() => _consentSms = v == true), title: const Text('SMS')),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _consentEmail, onChanged: (v) => setState(() => _consentEmail = v == true), title: const Text('E-mail')),
          TextField(controller: _notes, maxLength: 4000, minLines: 1, maxLines: 4, decoration: fieldDecoration('Notes')),
        ]),
      ],
      ),
    );
  }
}
