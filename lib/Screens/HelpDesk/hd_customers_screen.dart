// ═══════════════════════════════════════════════════════════════════════════
// hd_customers_screen.dart — Help Desk customers (v10.10, D-109, MOBILE_API.md §26)
//   search list (call / WhatsApp / e-mail), add a customer (works offline; the server formats the
//   phone numbers; 409 POSSIBLE_DUPLICATE shows the look-alikes and "Create anyway").
//   Pick mode ([pick] true) returns the chosen customer map to the caller (new ticket).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_crm.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_helpdesk.dart';
import '../../Services/wf_identity.dart';
import '../../ui/app_ui.dart';
import '../../ui/unsaved_guard.dart';
import '../SelfService/self_service_ui.dart';
import '../FieldOps/fo_widgets.dart' show FoNoData;
import 'hd_tickets_screen.dart' show hdCustomerName, hdJoin;
import '../../Services/wf_errors.dart';

/// 409 POSSIBLE_DUPLICATE: shows the candidates (top level of the error body). Returns 'anyway' (send again with
/// allowDuplicate), a candidate Map (the user chose to open / use it) or null (cancel).
Future<Object?> hdConfirmDuplicates(BuildContext context, WfApiError e, {required String what, String openLabel = 'Open'}) async {
  final cands = WfHelpDesk.duplicateCandidates(e.data);
  return showDialog<Object>(context: context, builder: (ctx) => AlertDialog(
    title: const Text('This may already exist'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(WfErrors.safeText(e.message) ? e.message : 'A similar record was found.', style: AppUi.caption),   // owner (19 Oct, errors): plain words only
      const SizedBox(height: 6),
      for (final c in cands.take(5))
        ListTile(
          dense: true, contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.content_copy_rounded, color: AppColors.warning),
          title: Text(hdJoin([c['code'], c['subject'] ?? hdCustomerName(c)])),
          subtitle: Text(hdJoin([c['status_label'] ?? c['status'], c['phone'], c['email'], (c['reasons'] as List? ?? const []).join(', ')])),
          trailing: TextButton(onPressed: () => Navigator.pop(ctx, c), child: Text(openLabel)),
        ),
      const SizedBox(height: 6),
      Text('Create anyway only if this is really a different $what.', style: AppUi.caption),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(ctx, 'anyway'), child: const Text('Create anyway')),
    ],
  ));
}

class HdCustomersScreen extends StatefulWidget {
  /// true: tapping a customer returns its map (Navigator.pop(context, customer)).
  final bool pick;
  const HdCustomersScreen({super.key, this.pick = false});
  @override
  State<HdCustomersScreen> createState() => _HdCustomersScreenState();
}

class _HdCustomersScreenState extends State<HdCustomersScreen> {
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

  Future<void> _load() async {
    try {
      final d = await WfHelpDesk.customers(q: _q);
      if (mounted) setState(() { _data = d; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _add() async {
    final r = await Get.to<Object?>(() => const HdCustomerFormScreen());
    if (!mounted) return;
    if (widget.pick && r is Map) { Navigator.pop(context, r); return; }
    // not picking: true (queued) or a map (sent) — reload the list
    if (r != null) _load();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _data == null ? const <Map<String, dynamic>>[] : WfHelpDesk.items(_data!);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'HELP DESK', title: widget.pick ? 'Choose customer' : 'Customers', subtitle: 'Your company’s customers'),
      onRefresh: _load,
      bottomBar: AppBottomBar(child: AppButton(label: 'Add customer', icon: Icons.person_add_rounded, onPressed: _add)),
      children: [
        TextField(
          decoration: fieldDecoration('Search name, phone, e-mail, company…', suffix: const Icon(Icons.search_rounded)),
          onChanged: (v) { _q = v.trim(); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 400), _load); },
          onTapOutside: (_) => FocusScope.of(context).unfocus(),
        ),
        const SizedBox(height: 10),
        if (_data?['_cached'] == true) ...[
          const AppInfoBanner(icon: Icons.cloud_off_rounded, tone: InfoTone.warning,
              message: 'Saved copy — you are offline. Customers added since the last sync are not listed.'),
          const SizedBox(height: 10),
        ],
        // Owner (17 Oct): never an error — customers on screen stay; saved copy or AppNoDataYet
        if (_error != null && _data == null)
          FoNoData(error: _error, what: 'your company’s customers', onRefresh: _load)
        else if (_data == null)
          const AppLoadingList(count: 4)
        else if (rows.isEmpty)
          const AppEmptyState(icon: Icons.contacts_rounded, title: 'No customers', message: 'Search by another word, or add the customer.')
        else
          for (final c in rows)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: _tile(c)),
      ],
    );
  }

  Widget _tile(Map<String, dynamic> c) {
    final name = hdCustomerName(c);
    final company = c['company_name'];
    return AppCard(
      onTap: widget.pick ? () => Navigator.pop(context, c) : () => _details(c),
      child: Row(children: [
        AppAvatar(name: name),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: AppUi.title.copyWith(fontSize: 14.5)),
          Text(hdJoin([c['code'], company, c['phone'] ?? c['email']]), style: AppUi.caption),
        ])),
        // v10.10 (run 1, H11): no check mark on every row (it looked as if all were chosen)
        Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
      ]),
    );
  }

  Future<void> _details(Map<String, dynamic> c) async {
    FocusScope.of(context).unfocus();   // v10.10 (run 1, H14): no keyboard after the sheet closes
    final name = hdCustomerName(c);
    // 26 Oct (stale-data audit): the assets flag from a fresh /helpdesk/home (home() serves the
    // kept copy offline); the kept copy when it cannot be read
    Map<String, dynamic>? home;
    try { home = await WfHelpDesk.home(); } catch (_) { home = await WfHelpDesk.cachedHome(); }
    if (!mounted) return;
    final assetsOn = WfHelpDesk.feature(home, 'assets') && c['_queued'] != true;
    // Audit 23 Oct (SC-03): the reads start once per opening — a rebuild of the sheet (keyboard,
    // rotation, text size) no longer fires them again; opening the customer again refreshes them
    final showTickets = c['_queued'] != true && '${c['code'] ?? c['phone'] ?? ''}'.isNotEmpty;
    final assetsF = assetsOn ? WfHelpDesk.assets(contactId: '${c['id']}') : null;
    final ticketsF = showTickets ? WfHelpDesk.tickets(tab: 'all', q: '${c['code'] ?? c['phone']}') : null;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
        child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: AppUi.title),
          const SizedBox(height: 8),
          for (final (k, label) in const [('code', 'Code'), ('phone', 'Phone'), ('whatsapp', 'WhatsApp'), ('email', 'E-mail'),
              ('company_name', 'Company'), ('city', 'City'), ('address', 'Address')])
            if ('${c[k] ?? ''}'.isNotEmpty) InfoRow(label, '${c[k]}'),
          const SizedBox(height: 10),
          HdContactButtons(phone: c['phone']?.toString(), whatsapp: c['whatsapp']?.toString(), email: c['email']?.toString()),
          // v10.10 (run 1, H15): the customer's equipment and tickets
          if (assetsOn) ...[
            const SizedBox(height: 14),
            Text('Equipment', style: AppUi.title.copyWith(fontSize: 14)),
            FutureBuilder<List<Map<String, dynamic>>>(
              future: assetsF,
              builder: (_, snap) => snap.connectionState != ConnectionState.done
                  ? const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator())
                  : snap.hasError
                      // Owner (17 Oct): never an error
                      ? Text('The equipment shows here once the phone is connected.', style: AppUi.caption)
                      : (snap.data ?? const []).isEmpty
                          ? Text('No equipment on record.', style: AppUi.caption)
                          : Column(children: [
                              for (final a in snap.data!)
                                ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.router_rounded),
                                    title: Text(WfHelpDesk.assetName(a)), subtitle: Text(hdJoin([a['code'], WfHelpDesk.warrantyOf(a).$1]))),
                            ]),
            ),
          ],
          if (showTickets) ...[
            const SizedBox(height: 14),
            Text('Tickets', style: AppUi.title.copyWith(fontSize: 14)),
            FutureBuilder<Map<String, dynamic>>(
              future: ticketsF,
              builder: (_, snap) {
                if (snap.connectionState != ConnectionState.done) return const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator());
                // Owner (17 Oct): never an error
                if (snap.hasError) return Text('The tickets show here once the phone is connected.', style: AppUi.caption);
                final l = WfHelpDesk.items(snap.data ?? const {});
                if (l.isEmpty) return Text('No tickets you can see.', style: AppUi.caption);
                return Column(children: [
                  for (final t in l.take(10))
                    ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.support_agent_rounded),
                        title: Text(hdJoin([t['code'], t['subject']]), maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(WfHelpDesk.statusLabel(t))),
                ]);
              },
            ),
          ],
        ])),
      )),
    );
    if (mounted) FocusScope.of(context).unfocus();
  }
}

/// Call / WhatsApp / e-mail (like the CRM buttons, without the "How did it go?" log).
class HdContactButtons extends StatelessWidget {
  final String? phone, whatsapp, email;
  const HdContactButtons({super.key, this.phone, this.whatsapp, this.email});

  static String? _n(String? s) => s == null || s.trim().isEmpty ? null : s.trim();

  Future<void> _go(BuildContext context, Uri uri) async {
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) throw Exception();
    } catch (_) {
      if (context.mounted) showError(context, const WfApiError(0, 'NO_APP', 'No app on this phone can open this.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _n(phone), w = _n(whatsapp) ?? _n(phone), m = _n(email);
    Widget b(IconData i, String l, Uri? uri) => Expanded(child: AppButton(label: l, icon: i, kind: AppButtonKind.secondary, height: 44,
        onPressed: uri == null ? null : () => _go(context, uri)));
    return Row(children: [
      b(Icons.call_rounded, 'Call', p == null ? null : Uri(scheme: 'tel', path: p)),
      const SizedBox(width: 8),
      b(Icons.chat_rounded, 'WhatsApp', w == null ? null
          : Uri.parse('https://wa.me/${WfCrm.waDigits(w, WfCrm.callingCodeOf(WfIdentity.rules.country))}')),
      const SizedBox(width: 8),
      b(Icons.mail_rounded, 'E-mail', m == null ? null : Uri(scheme: 'mailto', path: m)),
    ]);
  }
}

class HdCustomerFormScreen extends StatefulWidget {
  const HdCustomerFormScreen({super.key});
  @override
  State<HdCustomerFormScreen> createState() => _HdCustomerFormScreenState();
}

class _HdCustomerFormScreenState extends State<HdCustomerFormScreen> {
  final _name = TextEditingController(), _phone = TextEditingController(), _wa = TextEditingController(), _email = TextEditingController();
  final _city = TextEditingController(), _address = TextEditingController(), _notes = TextEditingController();
  final String _clientRef = WfApi.newRef();   // one per draft: a re-send never makes a second customer
  final Map<String, String> _errors = {};
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_name, _phone, _wa, _email, _city, _address, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  /// v10.10 (run 1, G3): Back with something typed asks before the form is closed.
  bool get _dirty => !_saving && [_name, _phone, _wa, _email, _city, _address, _notes].any((c) => c.text.trim().isNotEmpty);

  static final _phoneRe = RegExp(r'^\+?[0-9 ()\-]{6,20}$');
  static final _mailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  Future<void> _save() async {
    if (_saving) return;
    _errors.clear();
    if (_name.text.trim().length < 2) _errors['fullName'] = 'Enter the name';
    for (final (k, c) in [('phone', _phone), ('whatsapp', _wa)]) {
      if (c.text.trim().isNotEmpty && !_phoneRe.hasMatch(c.text.trim())) _errors[k] = 'Enter a phone number (digits)';
    }
    if (_email.text.trim().isNotEmpty && !_mailRe.hasMatch(_email.text.trim())) _errors['email'] = 'Enter a valid e-mail';
    if (_t(_phone) == null && _t(_wa) == null && _t(_email) == null) _errors['phone'] ??= 'Enter a phone or e-mail';
    setState(() {});
    if (_errors.isNotEmpty) return;
    final body = <String, dynamic>{
      'clientRef': _clientRef, 'fullName': _name.text.trim(), 'phone': _t(_phone), 'whatsapp': _t(_wa), 'email': _t(_email),
      'city': _t(_city), 'address': _t(_address), 'notes': _t(_notes),
    }..removeWhere((_, v) => v == null);
    await _send(body);
  }

  Future<void> _send(Map<String, dynamic> body) async {
    setState(() => _saving = true);
    try {
      final r = await WfHelpDesk.createCustomer(body);
      if (!mounted) return;
      if (r.queued) {
        showDone(context, 'Saved on this phone — it will be sent by itself');
        // a new ticket may still name this customer: {ref:<clientRef>} is swapped for its id when sent
        Navigator.pop(context, <String, dynamic>{...body, 'id': WfFieldOps.refPath('${body['clientRef']}'), 'full_name': body['fullName'], '_queued': true});
        return;
      }
      showDone(context, 'Customer ${r.answer?['code'] ?? ''} added');
      final a = r.answer ?? const {};
      Navigator.pop(context, <String, dynamic>{
        ...body, ...a, 'full_name': a['full_name'] ?? a['fullName'] ?? body['fullName'],
      });
    } on WfApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'POSSIBLE_DUPLICATE') {
        setState(() => _saving = false);
        final r = await hdConfirmDuplicates(context, e, what: 'customer', openLabel: 'Use');
        if (!mounted) return;
        if (r == 'anyway') {
          await _send({...body, 'allowDuplicate': true});
        } else if (r is Map) {
          Navigator.pop(context, r);
        }
        return;
      }
      if (e.status == 400) setState(() => _errors[e.field ?? 'server'] = WfErrors.fieldText(e));
      showError(context, e);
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
      banner: selfBanner(context, eyebrow: 'HELP DESK', title: 'Add customer', subtitle: 'Works offline too'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Save customer', icon: Icons.check_rounded, loading: _saving, onPressed: _save)),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: 1, title: 'Person', children: [
          TextField(controller: _name, maxLength: 160, textCapitalization: TextCapitalization.words,
              decoration: fieldDecoration('Name *').copyWith(errorText: _errors['fullName'])),
          TextField(controller: _phone, maxLength: 20, keyboardType: TextInputType.phone,
              decoration: fieldDecoration('Phone').copyWith(errorText: _errors['phone'])),
          TextField(controller: _wa, maxLength: 20, keyboardType: TextInputType.phone,
              decoration: fieldDecoration('WhatsApp').copyWith(errorText: _errors['whatsapp'])),
          TextField(controller: _email, maxLength: 160, keyboardType: TextInputType.emailAddress,
              decoration: fieldDecoration('E-mail').copyWith(errorText: _errors['email'])),
        ]),
        SectionCard(number: 2, title: 'Where', children: [
          TextField(controller: _city, maxLength: 80, textCapitalization: TextCapitalization.words, decoration: fieldDecoration('City')),
          TextField(controller: _address, maxLength: 500, minLines: 1, maxLines: 3, decoration: fieldDecoration('Address')),
          TextField(controller: _notes, maxLength: 4000, minLines: 1, maxLines: 4, decoration: fieldDecoration('Notes')),
        ]),
      ],
      ),
    );
  }
}
