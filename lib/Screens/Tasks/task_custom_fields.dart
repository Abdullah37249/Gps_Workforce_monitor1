// Task custom fields (v9, D-91, MOBILE_API.md §19.5): shown on the task detail
// and edited on the New task form. Definitions from GET /tasks/fields/list;
// values in task.custom {"<field id>": value}. A person value is an employee id
// (its name comes from /tasks/options people).
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../AppColors.dart';
import '../../ui/app_ui.dart';

String _personName(dynamic id, List<Map<String, dynamic>> people) {
  final p = people.where((x) => '${x['id']}' == '$id').firstOrNull;
  return p == null ? '$id' : '${p['full_name']}';
}

/// Text shown for one value, or null when empty.
String? fieldText(Map<String, dynamic> f, dynamic v, List<Map<String, dynamic>> people) {
  if (v == null || (v is String && v.isEmpty) || (v is List && v.isEmpty)) return null;
  return switch ('${f['field_type']}') {
    'checkbox' => v == true ? 'Yes' : 'No',
    'multi_select' => (v as List).join(', '),
    'person' => _personName(v, people),
    'date' => () {
        final d = DateTime.tryParse('$v');
        return d == null ? '$v' : DateFormat('dd MMM yyyy').format(d);
      }(),
    _ => '$v',
  };
}

/// Read-only list for the task detail (fields without a value are left out).
class CustomFieldValues extends StatelessWidget {
  final List<Map<String, dynamic>> fields;
  final Map<String, dynamic> values;
  final List<Map<String, dynamic>> people;
  const CustomFieldValues({super.key, required this.fields, required this.values, required this.people});

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final f in fields)
        if (fieldText(f, values['${f['id']}'], people) != null) (f, fieldText(f, values['${f['id']}'], people)!),
    ];
    if (shown.isEmpty) return Text('No values.', style: AppUi.caption);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final (f, text) in shown)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${f['name']}', style: AppUi.caption),
            Text(text, style: AppUi.body),
          ]),
        ),
    ]);
  }
}

/// Editors for the New task form; [values] is changed in place.
class CustomFieldEditors extends StatefulWidget {
  final List<Map<String, dynamic>> fields;
  final Map<String, dynamic> values;
  final List<Map<String, dynamic>> people;
  const CustomFieldEditors({super.key, required this.fields, required this.values, required this.people});

  /// Names of required fields without a value (the server also refuses them with 400).
  static List<String> missing(List<Map<String, dynamic>> fields, Map<String, dynamic> values) => [
        for (final f in fields)
          if (f['required'] == true && f['field_type'] != 'checkbox' && fieldText(f, values['${f['id']}'], const []) == null) '${f['name']}',
      ];

  /// A readable problem with a value (number / url format), or null.
  static String? invalid(List<Map<String, dynamic>> fields, Map<String, dynamic> values) {
    for (final f in fields) {
      final v = values['${f['id']}'];
      if (v == null || (v is String && v.isEmpty)) continue;
      if (f['field_type'] == 'url' && !RegExp(r'^https?://', caseSensitive: false).hasMatch('$v')) return '${f['name']}: enter a link starting with http:// or https://';
      if (f['field_type'] == 'number' && v is! num) return '${f['name']}: enter a number';
    }
    return null;
  }

  @override
  State<CustomFieldEditors> createState() => _CustomFieldEditorsState();
}

class _CustomFieldEditorsState extends State<CustomFieldEditors> {
  final Map<String, TextEditingController> _ctl = {};

  @override
  void dispose() {
    for (final c in _ctl.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _c(String id) => _ctl.putIfAbsent(id, () => TextEditingController(text: '${widget.values[id] ?? ''}'));

  String _label(Map<String, dynamic> f) => '${f['name']}${f['required'] == true ? ' *' : ''}';

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final f in widget.fields) _editor(f)]);
  }

  Widget _editor(Map<String, dynamic> f) {
    final id = '${f['id']}';
    final v = widget.values[id];
    final options = (f['options'] as List? ?? const []).map((e) => '$e').toList();
    void set(dynamic x) => setState(() => x == null || (x is String && x.isEmpty) ? widget.values.remove(id) : widget.values[id] = x);
    switch ('${f['field_type']}') {
      case 'long_text':
        return TextField(controller: _c(id), minLines: 2, maxLines: 5, decoration: InputDecoration(labelText: _label(f)), onChanged: set);
      case 'number':
        return TextField(controller: _c(id), keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: InputDecoration(labelText: _label(f)), onChanged: (t) => set(t.trim().isEmpty ? null : (num.tryParse(t.trim()) ?? t)));
      case 'url':
        return TextField(controller: _c(id), keyboardType: TextInputType.url, decoration: InputDecoration(labelText: _label(f), hintText: 'https://…'), onChanged: set);
      case 'date':
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(_label(f)),
          subtitle: Text(v == null ? 'Choose a date' : fieldText(f, v, widget.people)!),
          trailing: v == null ? const Icon(Icons.event_rounded) : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => set(null)),
          onTap: () async {
            final d = await showDatePicker(context: context, initialDate: DateTime.tryParse('$v') ?? DateTime.now(),
                firstDate: DateTime(2000), lastDate: DateTime(2100));
            if (d != null) set(DateFormat('yyyy-MM-dd').format(d));
          },
        );
      case 'select':
        return DropdownButtonFormField<String?>(
          initialValue: options.contains(v) ? v as String : null,
          isExpanded: true,
          decoration: InputDecoration(labelText: _label(f)),
          items: [const DropdownMenuItem<String?>(value: null, child: Text('—')), for (final o in options) DropdownMenuItem<String?>(value: o, child: Text(o))],
          onChanged: set,
        );
      case 'multi_select':
        final chosen = (v is List ? v.map((e) => '$e') : const <String>[]).toSet();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_label(f), style: AppUi.caption),
            Wrap(spacing: 6, children: [
              for (final o in options)
                FilterChip(
                  label: Text(o),
                  selected: chosen.contains(o),
                  selectedColor: AppColors.tealSurface,
                  onSelected: (on) {
                    on ? chosen.add(o) : chosen.remove(o);
                    set(chosen.isEmpty ? null : options.where(chosen.contains).toList());
                  },
                ),
            ]),
          ]),
        );
      case 'person':
        return DropdownButtonFormField<String?>(
          initialValue: widget.people.any((p) => '${p['id']}' == '$v') ? '$v' : null,
          isExpanded: true,
          decoration: InputDecoration(labelText: _label(f)),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('—')),
            for (final p in widget.people) DropdownMenuItem<String?>(value: '${p['id']}', child: Text('${p['code']} · ${p['full_name']}', overflow: TextOverflow.ellipsis)),
          ],
          onChanged: set,
        );
      case 'checkbox':
        return CheckboxListTile(contentPadding: EdgeInsets.zero, activeColor: AppColors.tealLight, value: v == true, title: Text(_label(f)),
            onChanged: (x) => setState(() => widget.values[id] = x == true));
      default:   // text
        return TextField(controller: _c(id), decoration: InputDecoration(labelText: _label(f)), onChanged: set);
    }
  }
}
