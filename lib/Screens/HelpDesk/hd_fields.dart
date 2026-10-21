// ═══════════════════════════════════════════════════════════════════════════
// hd_fields.dart — Help Desk ADVANCED pieces (v10.10, HD 2, MOBILE_API.md §26.6)
//   • hdSlaChip: the SLA pill of a ticket (text from WfHelpDesk.slaPill — server due times only)
//   • HdFieldInputs: the company's custom fields as inputs (text, textarea, number, money, date,
//     checkbox, select, multi_select; unknown types → text)
//   • hdEditFields: sheet that edits a ticket's custom fields → POST /helpdesk/tickets/:id/fields
// Only used when home.features { sla, customFields } say so; Basic companies never see them.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_helpdesk.dart';
import '../../ui/app_ui.dart';
import '../../ui/online_gate.dart';
import '../SelfService/self_service_ui.dart';
import '../../Services/wf_errors.dart';

/// v10.10 (HD 2, §26.6): SLA pill; null-safe (no SLA → nothing).
Widget hdSlaChip(Map t, DateTime now, {bool compact = false}) {
  final p = WfHelpDesk.slaPill(t, now);
  if (p == null) return const SizedBox.shrink();
  final (tone, icon) = switch (p.state) {
    'late' => (ChipTone.danger, Icons.alarm_rounded),
    'paused' => (ChipTone.neutral, Icons.pause_rounded),
    'warn' => (ChipTone.warning, Icons.timer_outlined),   // prod v1.9.0: past sla_warn_pct
    'met' => (ChipTone.success, Icons.check_rounded),
    _ => (ChipTone.info, Icons.timer_outlined),
  };
  return StatusChip(label: p.text, tone: tone, icon: compact ? null : icon);
}

/// Label of a field in the user's language.
String hdFieldName(Map f) {
  final ar = Get.locale?.languageCode == 'ar';
  final a = (f['nameAr'] ?? f['name_ar'])?.toString();
  return ar && a != null && a.isNotEmpty ? a : '${f['name'] ?? f['label'] ?? ''}';
}

String hdFieldType(Map f) => WfHelpDesk.fieldType(f);

/// options: strings or {value, label} → (value, label).
List<(String, String)> hdFieldOptions(Map f) => [
      for (final o in (f['options'] as List? ?? const []))
        if (o is Map) ('${o['value'] ?? o['id'] ?? o['label']}', '${o['label'] ?? o['name'] ?? o['value']}') else ('$o', '$o'),
    ];

/// A value as text for the Details section.
String hdFieldText(Map f, dynamic v) {
  if (WfHelpDesk.emptyValue(v)) return '—';
  final opts = hdFieldOptions(f);
  String label(dynamic x) => opts.firstWhere((o) => o.$1 == '$x', orElse: () => ('$x', '$x')).$2;
  final type = hdFieldType(f);
  if (v is bool) return v ? 'Yes' : 'No';
  if (v is List) return v.map(label).join(', ');
  if (type == 'select') return label(v);
  return '$v';
}

String _pad2(int n) => n.toString().padLeft(2, '0');

/// The inputs for [fields]; [values] is changed in place. [requiredOn] marks the fields that are
/// required now (create | resolve) with a *.
class HdFieldInputs extends StatefulWidget {
  final List<Map<String, dynamic>> fields;
  final Map<String, dynamic> values;
  final Map<String, String> errors;   // fieldId → message
  final Set<String> requiredOn;
  final VoidCallback? onChanged;
  const HdFieldInputs({super.key, required this.fields, required this.values, required this.errors,
      this.requiredOn = const {}, this.onChanged});
  @override
  State<HdFieldInputs> createState() => _HdFieldInputsState();
}

class _HdFieldInputsState extends State<HdFieldInputs> {
  final Map<String, TextEditingController> _c = {};

  @override
  void dispose() {
    for (final c in _c.values) { c.dispose(); }
    super.dispose();
  }

  TextEditingController _ctl(String id) =>
      _c.putIfAbsent(id, () => TextEditingController(text: WfHelpDesk.emptyValue(widget.values[id]) ? '' : '${widget.values[id]}'));

  void _set(String id, dynamic v) {
    setState(() {
      if (WfHelpDesk.emptyValue(v)) { widget.values.remove(id); } else { widget.values[id] = v; }
      widget.errors.remove(id);
    });
    widget.onChanged?.call();
  }

  Future<void> _pickDate(String id) async {
    final cur = DateTime.tryParse('${widget.values[id] ?? ''}') ?? DateTime.now();
    final d = await showDatePicker(context: context, initialDate: cur, firstDate: DateTime(1990), lastDate: DateTime(2100));
    if (d == null || !mounted) return;
    _set(id, '${d.year}-${_pad2(d.month)}-${_pad2(d.day)}');   // yyyy-MM-dd only
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final f in widget.fields) Padding(padding: const EdgeInsets.only(bottom: 10), child: _input(f)),
    ]);
  }

  Widget _input(Map<String, dynamic> f) {
    final id = '${f['id']}';
    final req = widget.requiredOn.contains(WfHelpDesk.requiredOn(f));
    final label = '${hdFieldName(f)}${req ? ' *' : ''}';
    final err = widget.errors[id];
    final v = widget.values[id];
    Widget errText() => err == null ? const SizedBox.shrink()
        : Padding(padding: const EdgeInsets.only(top: 4), child: Text(err, style: AppUi.caption.copyWith(color: AppColors.error)));
    switch (hdFieldType(f)) {
      case 'textarea' || 'long_text':
        return TextField(controller: _ctl(id), minLines: 2, maxLines: 6, maxLength: 5000,   // prod v1.9.0: long_text ≤ 5000
            textCapitalization: TextCapitalization.sentences,
            decoration: fieldDecoration(label).copyWith(errorText: err), onChanged: (s) => _set(id, s.trim()));
      case 'number':
        return TextField(controller: _ctl(id), keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: fieldDecoration(label).copyWith(errorText: err),
            onChanged: (s) => _set(id, s.trim().isEmpty ? null : (num.tryParse(s.trim()) ?? s.trim())));
      case 'money':   // kept as a string (≤ 3 decimals, checked before sending)
        return TextField(controller: _ctl(id), keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: fieldDecoration(label).copyWith(errorText: err), onChanged: (s) => _set(id, s.trim()));
      case 'date':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            onTap: () => _pickDate(id),
            child: InputDecorator(
              decoration: fieldDecoration(label, suffix: const Icon(Icons.event_rounded)).copyWith(errorText: err),
              child: Text(WfHelpDesk.emptyValue(v) ? '' : hdFieldText(f, v)),
            ),
          ),
          if (!WfHelpDesk.emptyValue(v))
            TextButton(onPressed: () => _set(id, null), child: const Text('Clear')),
        ]);
      case 'select':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: AppUi.caption),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final o in hdFieldOptions(f))
              ChoiceChip(label: Text(o.$2), selected: '$v' == o.$1, onSelected: (on) => _set(id, on ? o.$1 : null)),
          ]),
          errText(),
        ]);
      case 'multi_select':
        final sel = [for (final x in (v is List ? v : const [])) '$x'];
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: AppUi.caption),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final o in hdFieldOptions(f))
              FilterChip(label: Text(o.$2), selected: sel.contains(o.$1),
                  onSelected: (on) => _set(id, on ? [...sel, o.$1] : [for (final x in sel) if (x != o.$1) x])),
          ]),
          errText(),
        ]);
      case 'checkbox':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CheckboxListTile(contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading,
              title: Text(label), value: v == true, onChanged: (on) => _set(id, on == true ? true : (req ? null : false))),
          errText(),
        ]);
      default:   // text and any type this app does not know
        return TextField(controller: _ctl(id), maxLength: 300,   // prod v1.9.0: text ≤ 300
           
            decoration: fieldDecoration(label).copyWith(errorText: err), onChanged: (s) => _set(id, s.trim()));
    }
  }
}

/// Required fields of [fields] for [stage] (create | resolve) that are still empty → errors.
/// prod v1.9.0 (Work-Force 21 Oct): a resolve is blocked by EVERY empty field whose requiredOn is
/// not never — a field required on create is required on resolve too.
Map<String, String> hdMissing(List<Map<String, dynamic>> fields, Map<String, dynamic> values, String stage) => {
      for (final f in fields)
        if (hdRequiredAt(f, stage) && WfHelpDesk.emptyValue(values['${f['id']}'])) '${f['id']}': 'Required',
    };

/// Pure: is [f] required at [stage]? create → requiredOn create; resolve → create or resolve.
bool hdRequiredAt(Map f, String stage) {
  final r = WfHelpDesk.requiredOn(f);
  if (stage == 'resolve') return r == 'create' || r == 'resolve';
  return r == stage;
}

/// { fieldId: value } as the server wants it (number → number, money → string, empty → null).
Map<String, dynamic> hdWireValues(List<Map<String, dynamic>> fields, Map<String, dynamic> values) =>
    {for (final f in fields) '${f['id']}': WfHelpDesk.wireValue(f, values['${f['id']}'])};

/// The field id named by a 400 path `custom` / `custom.<id>` (null when it is not about custom fields;
/// '' for the whole `custom`).
String? hdCustomPath(String? path) {
  if (path == null || !path.startsWith('custom')) return null;
  return path.startsWith('custom.') ? path.substring(7) : '';
}

/// 16 Oct (server): a custom-field 400 keeps path `custom` and adds fields[0].fieldId — the field id
/// to show the message under. `custom.<id>` (older server) still works. Null = not about custom
/// fields; '' = the whole `custom` with no field named.
String? hdCustomFieldOf(String? path, Map<String, dynamic>? data) {
  final base = hdCustomPath(path);
  if (base == null || base.isNotEmpty) return base;
  final fs = data?['fields'];
  final f0 = fs is List && fs.isNotEmpty && fs.first is Map ? fs.first as Map : const {};
  final id = f0['fieldId'] ?? data?['fieldId'];
  return id == null || '$id'.isEmpty ? '' : '$id';
}

/// Edit a ticket's custom fields; saves online. Returns true when saved.
Future<bool> hdEditFields(BuildContext context, {required String ticketId, required List<Map<String, dynamic>> fields,
    required Map<String, dynamic> values, String? stage, String? message, String? errorFieldId}) async {
  final working = Map<String, dynamic>.of(values);
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppUi.rSheet))),
    // v10.10 (A32 test): ONE working copy — the builder runs again when the keyboard opens/closes,
    // and a copy made inside it threw away what had been typed ("Required" on a filled field)
    builder: (_) => _FieldsSheet(ticketId: ticketId, fields: fields, values: working, stage: stage, message: message, errorFieldId: errorFieldId),
  );
  return r == true;
}

class _FieldsSheet extends StatefulWidget {
  final String ticketId;
  final List<Map<String, dynamic>> fields;
  final Map<String, dynamic> values;
  final String? stage, message, errorFieldId;
  const _FieldsSheet({required this.ticketId, required this.fields, required this.values, this.stage, this.message, this.errorFieldId});
  @override
  State<_FieldsSheet> createState() => _FieldsSheetState();
}

class _FieldsSheetState extends State<_FieldsSheet> {
  final Map<String, String> _errors = {};
  String? _err;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _err = widget.message;
    // 16 Oct (server): the server's custom-field message also under the field it names (fieldId)
    final fid = widget.errorFieldId;
    if (fid != null && fid.isNotEmpty && widget.message != null) _errors[fid] = widget.message!;
  }

  /// v10.10 (run 1, H10): the red "Fill in the required fields" goes once they are filled in.
  void _recheck() {
    if (_err == null) return;
    final missing = widget.stage == 'resolve' ? hdMissing(widget.fields, widget.values, 'resolve') : const <String, String>{};
    if (missing.isEmpty) setState(() => _err = null);
  }

  Future<void> _save() async {
    if (_saving) return;
    _errors..clear()..addAll(widget.stage == 'resolve' ? hdMissing(widget.fields, widget.values, 'resolve') : const {});
    if (_errors.isNotEmpty) { setState(() => _err = 'Fill in the required fields'); return; }
    _errors.addAll(WfHelpDesk.fieldErrors(widget.fields, widget.values));
    if (_errors.isNotEmpty) { setState(() => _err = 'Check the highlighted fields'); return; }
    setState(() { _saving = true; _err = null; });
    try {
      if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): ticket fields save online only
      // every shown field is sent, empty ones as null (cleared)
      await WfHelpDesk.saveFields(widget.ticketId, hdWireValues(widget.fields, widget.values));
      if (mounted) Navigator.pop(context, true);
    } on WfApiError catch (e) {
      if (!mounted) return;
      if (e.status == 403) { setState(() => _err = e.message.isNotEmpty ? WfErrors.fieldText(e) : 'You cannot edit this ticket.'); return; }
      final fid = hdCustomFieldOf(e.field, e.data);
      setState(() { if (fid != null && fid.isNotEmpty) _errors[fid] = WfErrors.fieldText(e); _err = WfErrors.fieldText(e); });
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
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Details', style: AppUi.title),
          if (widget.stage == 'resolve') Text('Fill these in before resolving.', style: AppUi.caption),
          const SizedBox(height: 8),
          if (_err != null) ...[
            AppInfoBanner(icon: Icons.error_outline_rounded, tone: InfoTone.danger, message: _err!),
            const SizedBox(height: 8),
          ],
          HdFieldInputs(fields: widget.fields, values: widget.values, errors: _errors,
              requiredOn: {if (widget.stage == 'resolve') ...{'create', 'resolve'}}, onChanged: _recheck),
          AppButton(label: 'Save', icon: Icons.check_rounded, loading: _saving, onPressed: _save),
        ])),
      ),
    );
  }
}
