// ═══════════════════════════════════════════════════════════════════════════
// hd_new_ticket_screen.dart — New Help Desk ticket (v10.10, D-109, MOBILE_API.md §26)
//   customer (picked from the customers screen), category (main / sub), priority (company list
//   with colours; the category's default is taken first), subject, description. Works offline
//   (one clientRef per draft). 409 POSSIBLE_DUPLICATE shows the open look-alikes: open one, or
//   "Create anyway" sends the SAME body again with allowDuplicate: true.
//   v10.10 (HD 2, §26.6): Help Desk ADVANCED — the company's custom fields for the chosen category
//   after the description (requiredOn create checked here), sent as `custom` { fieldId: value }.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_toast.dart';
import '../../ui/app_ui.dart';
import '../Crm/crm_widgets.dart' show CrmPickField;
import '../FieldOps/fo_widgets.dart' show foName;
import '../SelfService/self_service_ui.dart';
import 'hd_customers_screen.dart';
import 'hd_fields.dart';
import 'hd_ticket_screen.dart';
import 'hd_tickets_screen.dart' show hdCustomerName, hdDot, hdJoin;
import '../../Services/wf_errors.dart';

class HdNewTicketScreen extends StatefulWidget {
  /// A customer already chosen (optional).
  final Map<String, dynamic>? customer;
  const HdNewTicketScreen({super.key, this.customer});
  @override
  State<HdNewTicketScreen> createState() => _HdNewTicketScreenState();
}

class _HdNewTicketScreenState extends State<HdNewTicketScreen> {
  final _subject = TextEditingController(), _description = TextEditingController();
  final String _clientRef = WfApi.newRef();   // one per draft: a re-send never makes a second ticket
  Map<String, dynamic>? _home, _customer;
  String? _categoryId, _priority;
  Map<String, dynamic>? _asset;                     // v10.10 (HD 3, §26.7): the customer's equipment
  final Map<String, String> _errors = {};
  final Map<String, dynamic> _custom = {};          // v10.10 (HD 2, §26.6): fieldId → value
  final Map<String, String> _fieldErrors = {};
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _customer = widget.customer;
    // 26 Oct (stale-data audit): the kept copy never overwrites a fresh one that came back first
    WfHelpDesk.cachedHome().then((h) { if (mounted && h != null && !_homeFresh) setState(() => _home = h); });
    WfHelpDesk.home().then((h) { _homeFresh = true; if (mounted) setState(() => _home = h); }).catchError((_) {});
  }

  bool _homeFresh = false;

  @override
  void dispose() {
    _subject.dispose();
    _description.dispose();
    super.dispose();
  }

  List<Map> _list(String k) => [for (final e in (((_home?['lists'] as Map?)?[k]) as List? ?? const [])) e as Map];

  Map? _category(String? id) => _list('categories').cast<Map?>().firstWhere((c) => '${c?['id']}' == id, orElse: () => null);

  String _categoryLabel() {
    final c = _category(_categoryId);
    if (c == null) return '';
    final p = _category(c['parentId']?.toString());
    return p == null ? foName(c) : '${foName(p)} › ${foName(c)}';
  }

  /// v10.10 (HD 2, §26.6): the custom fields for the chosen category (none for Basic companies).
  List<Map<String, dynamic>> _fields() {
    if (!WfHelpDesk.feature(_home, 'customFields')) return const [];
    return WfHelpDesk.applicableFields(WfHelpDesk.fieldDefs(_home), _categoryId,
        parentId: _category(_categoryId)?['parentId']?.toString());
  }

  void _clearWhenValid(String key, String v) {
    if (_errors.containsKey(key) && v.trim().length >= 3) setState(() => _errors.remove(key));
  }

  Future<void> _pickCustomer() async {
    FocusScope.of(context).unfocus();
    final r = await Get.to<Object?>(() => const HdCustomersScreen(pick: true));
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    if (r is Map) setState(() { _customer = Map<String, dynamic>.from(r); _errors.remove('customer'); _asset = null; });
  }

  /// v10.10 (HD 3, §26.7): the customer's assets (Help Desk Advanced, home.features.assets). A
  /// customer added offline has none yet.
  bool get _assetsOn => WfHelpDesk.feature(_home, 'assets') && _customer != null && _customer!['_queued'] != true;

  Future<void> _pickAsset() async {
    final c = _customer;
    if (c == null) return;
    List<Map<String, dynamic>> list;
    try {
      list = await WfHelpDesk.assets(contactId: '${c['id']}');
    } catch (e) {
      // Owner (17 Oct): never an error — a plain note (a refusal in the server's words)
      if (mounted) {
        AppToast.show(isPassingProblem(e) ? 'The equipment list shows here once the phone is connected.' : errorText(e), tone: ToastTone.info);
      }
      return;
    }
    if (!mounted) return;
    final r = await showModalBottomSheet<Map<String, dynamic>>(
      context: context, backgroundColor: AppColors.cardBg, isScrollControlled: true,
      builder: (ctx) => SafeArea(child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
          Text('Equipment', style: AppUi.title),
          const SizedBox(height: 6),
          if (list.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text('This customer has no equipment on record.', style: AppUi.caption)),
          ListTile(leading: const Icon(Icons.block_rounded), title: const Text('No equipment'), onTap: () => Navigator.pop(ctx, <String, dynamic>{})),
          for (final a in list)
            ListTile(
              leading: const Icon(Icons.router_rounded),
              title: Text(WfHelpDesk.assetName(a)),
              subtitle: Text(hdJoin([a['code'], WfHelpDesk.warrantyOf(a).$1])),
              onTap: () => Navigator.pop(ctx, a),
            ),
        ]),
      )),
    );
    if (r != null && mounted) setState(() => _asset = r.isEmpty ? null : r);
  }

  Future<void> _pickCategory() async {
    final all = _list('categories');
    final parents = [for (final c in all) if (c['parentId'] == null) c];
    List<Map> kids(Map p) => [for (final c in all) if ('${c['parentId']}' == '${p['id']}') c];
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false, initialChildSize: 0.7, maxChildSize: 0.95,
        builder: (ctx, sc) => ListView(controller: sc, padding: const EdgeInsets.all(16), children: [
          Text('Category', style: AppUi.title),
          const SizedBox(height: 8),
          if (all.isEmpty) Text('No categories yet.', style: AppUi.caption),
          for (final p in parents) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(foName(p), style: const TextStyle(fontWeight: FontWeight.w700)),
              trailing: '${p['id']}' == _categoryId ? Icon(Icons.check_rounded, color: AppColors.tealLight) : null,
              onTap: () => Navigator.pop(ctx, '${p['id']}'),
            ),
            for (final k in kids(p))
              ListTile(
                contentPadding: const EdgeInsetsDirectional.only(start: 24),
                dense: true,
                leading: const Icon(Icons.subdirectory_arrow_right_rounded, size: 18),
                title: Text(foName(k)),
                trailing: '${k['id']}' == _categoryId ? Icon(Icons.check_rounded, color: AppColors.tealLight) : null,
                onTap: () => Navigator.pop(ctx, '${k['id']}'),
              ),
          ],
          // categories whose main category is not in the list
          for (final c in all)
            if (c['parentId'] != null && !parents.any((p) => '${p['id']}' == '${c['parentId']}'))
              ListTile(contentPadding: EdgeInsets.zero, title: Text(foName(c)), onTap: () => Navigator.pop(ctx, '${c['id']}')),
        ]),
      ),
    );
    if (id == null || !mounted) return;
    setState(() {
      _categoryId = id;
      final def = _category(id)?['defaultPriority']?.toString();
      if (def != null && def.isNotEmpty) _priority = def;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    _errors.clear();
    if (_customer == null) _errors['customer'] = 'Choose the customer';
    if (_subject.text.trim().length < 3) _errors['subject'] = 'Enter the subject';
    if (_description.text.trim().length < 3) _errors['description'] = 'Describe the problem';
    final fields = _fields();
    _fieldErrors..clear()..addAll(hdMissing(fields, _custom, 'create'));
    for (final e in WfHelpDesk.fieldErrors(fields, _custom).entries) { _fieldErrors.putIfAbsent(e.key, () => e.value); }
    setState(() {});
    if (_errors.isNotEmpty || _fieldErrors.isNotEmpty) return;
    // only the fields that apply to this category (a category change may leave others behind)
    final custom = {for (final e in hdWireValues(fields, _custom).entries) if (e.value != null) e.key: e.value};
    // always a contact; a customer added offline is named by {ref:<its clientRef>} and the queue
    // sends this ticket once that customer has its id
    final body = <String, dynamic>{
      'clientRef': _clientRef,
      'contactId': '${_customer!['id']}',
      if (_categoryId != null) 'categoryId': _categoryId,
      if (_priority != null) 'priority': _priority,
      if (_asset != null && _assetsOn) 'assetId': '${_asset!['id']}',
      'subject': _subject.text.trim(),
      'description': _description.text.trim(),
      if (custom.isNotEmpty) 'custom': custom,
    };
    await _send(body);
  }

  Future<void> _send(Map<String, dynamic> body) async {
    setState(() => _saving = true);
    try {
      final r = await WfHelpDesk.createTicket(body);
      if (!mounted) return;
      if (r.queued) {
        showDone(context, 'Saved on this phone — it will be sent by itself');
        Navigator.pop(context, true);
        return;
      }
      showDone(context, 'Ticket ${r.answer?['code'] ?? ''} created');
      final id = r.answer?['id'];
      if (id != null) {
        await Get.off(() => HdTicketScreen(id: '$id'));
      } else {
        Navigator.pop(context, true);
      }
    } on WfApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'POSSIBLE_DUPLICATE') {
        setState(() => _saving = false);
        final r = await hdConfirmDuplicates(context, e, what: 'problem');
        if (!mounted) return;
        if (r == 'anyway') {
          await _send({...body, 'allowDuplicate': true});   // same body, same clientRef
        } else if (r is Map && r['id'] != null) {
          await Get.to(() => HdTicketScreen(id: '${r['id']}'), preventDuplicates: false);
        }
        return;
      }
      // prod v1.9.0 (Work-Force 21 Oct): custom fields sent after the company lost the feature → 403
      // FEATURE_NOT_ENTITLED; the ticket is sent again without them (same clientRef)
      if (WfHelpDesk.customRefused(e, body)) {
        WfHelpDesk.home().then((h) { if (mounted) setState(() => _home = h); }).catchError((_) {});
        await _send({...body}..remove('custom'));
        return;
      }
      final fid = hdCustomFieldOf(e.field, e.data);   // v10.10 (HD 2, §26.6): 400 at custom / custom.<id>
      if (e.status == 400 && fid != null) {
        setState(() { if (fid.isEmpty) { _errors['server'] = WfErrors.fieldText(e); } else { _fieldErrors[fid] = WfErrors.fieldText(e); } });
      } else if (e.status == 400) {
        setState(() => _errors[e.field ?? 'server'] = WfErrors.fieldText(e));
      }
      showError(context, e);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _customer;
    final priorities = _list('priorities');
    final fields = _fields();
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'HELP DESK', title: 'New ticket', subtitle: 'Works offline too'),
      bottomBar: AppBottomBar(child: AppButton(label: 'Create ticket', icon: Icons.check_rounded, loading: _saving, onPressed: _save)),
      children: [
        if (_errors['server'] != null) AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _errors['server']!),
        SectionCard(number: 1, title: 'Customer', children: [
          CrmPickField(label: 'Customer *', value: c == null ? '' : hdJoin([hdCustomerName(c), c['code'], c['phone']]), onTap: _pickCustomer),
          if (c?['_queued'] == true)
            Padding(padding: const EdgeInsets.only(top: 4), child: Text('New customer saved on this phone — the ticket is sent right after it.',
                style: AppUi.caption.copyWith(color: AppColors.warning))),
          if (_errors['customer'] != null || _errors['contactId'] != null)
            Padding(padding: const EdgeInsets.only(top: 4),
                child: Text(_errors['customer'] ?? _errors['contactId']!, style: AppUi.caption.copyWith(color: AppColors.error))),
          if (_assetsOn) ...[
            const SizedBox(height: 10),
            CrmPickField(label: 'Equipment', value: _asset == null ? '' : hdJoin([WfHelpDesk.assetName(_asset!),
                WfHelpDesk.warrantyOf(_asset!).$1]), onTap: _pickAsset),
          ],
        ]),
        SectionCard(number: 2, title: 'Problem', children: [
          CrmPickField(label: 'Category', value: _categoryLabel(), onTap: _pickCategory),
          const SizedBox(height: 10),
          if (priorities.isNotEmpty) ...[
            Text('Priority', style: AppUi.caption),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final p in priorities)
                ChoiceChip(
                  avatar: hdDot(p['color']),
                  label: Text(foName(p)),
                  selected: _priority == '${p['key']}',
                  onSelected: (on) => setState(() => _priority = on ? '${p['key']}' : null),
                ),
            ]),
            const SizedBox(height: 10),
          ],
          // v10.10 (run 1, H10): an error goes as soon as the field is filled in
          TextField(controller: _subject, maxLength: 200, textCapitalization: TextCapitalization.sentences,
              onChanged: (v) => _clearWhenValid('subject', v),
              decoration: fieldDecoration('Subject *').copyWith(errorText: _errors['subject'])),
          TextField(controller: _description, maxLength: 8000, minLines: 3, maxLines: 8, textCapitalization: TextCapitalization.sentences,
              onChanged: (v) => _clearWhenValid('description', v),
              // H18: the helper wraps instead of being cut next to the 0/8000 counter
              decoration: fieldDecoration('Description *', helper: 'What happened, since when, what the customer asks for.')
                  .copyWith(errorText: _errors['description'], helperMaxLines: 3, errorMaxLines: 2)),
        ]),
        if (fields.isNotEmpty)
          SectionCard(number: 3, title: 'Details', children: [
            HdFieldInputs(key: ValueKey('hd-fields-$_categoryId'), fields: fields, values: _custom, errors: _fieldErrors, requiredOn: const {'create'}),
          ]),
      ],
    );
  }
}
