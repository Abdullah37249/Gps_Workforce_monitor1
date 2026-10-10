// ═══════════════════════════════════════════════════════════════════════════
// complaint_screen.dart — my complaints to HR (v7, owner 2026-09-30)
//
// On OUR server as HR cases (replaces gpscomplaint/post on the Oracle server):
//   • POST /mobile/complaints  {clientRef, type, subject, description, incidentDate?, fileIds?}
//       type: grievance | harassment (always confidential) | payroll_query |
//             attendance_query | service_request
//       attachments: POST /mobile/files kind=complaint_file (PDF / JPG / PNG ≤ 5 MB)
//   • GET /mobile/complaints         {summary, items}
//   • GET /mobile/complaints/:id     status history (HR's internal notes are never sent)
// HR answers in the portal; the employee gets an inbox message at each status change.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import '../ui/unsaved_guard.dart';
import 'SelfService/self_service_ui.dart';
import 'requests_common.dart';

const Map<String, String> kComplaintTypes = {
  'grievance': 'Complaint / grievance',
  'harassment': 'Harassment (confidential)',
  'payroll_query': 'Salary / payroll query',
  'attendance_query': 'Attendance query',
  'service_request': 'Service request',
};
const Map<String, String> _status = {
  'open': 'Open', 'in_progress': 'In progress', 'resolved': 'Resolved', 'closed': 'Closed', 'cancelled': 'Cancelled',
};
ChipTone _tone(String s) => switch (s) {
      'resolved' || 'closed' => ChipTone.success,
      'in_progress' => ChipTone.info,
      'open' => ChipTone.warning,
      _ => ChipTone.neutral,
    };

class ComplaintScreen extends StatefulWidget {
  const ComplaintScreen({super.key});

  @override
  State<ComplaintScreen> createState() => _ComplaintScreenState();
}

class _ComplaintScreenState extends State<ComplaintScreen> {
  bool _loading = true;
  Object? _error;
  Map<String, dynamic> _summary = const {};
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final j = await WfSelf.complaints();
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _summary = Map<String, dynamic>.from(j['summary'] as Map? ?? const {});
        _items = [for (final i in (j['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() { _error = e; _loading = false; });
    }
  }

  Future<void> _new() async {
    final sent = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const NewComplaintScreen()));
    if (sent == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    String n(String k) => _loading ? '–' : '${_summary[k] ?? 0}';
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'HR', title: 'My complaints', subtitle: 'Raise a concern with HR and follow its status'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.tealLight, foregroundColor: Colors.white, onPressed: _new,
        icon: const Icon(Icons.add_rounded), label: const Text('New complaint'),
      ),
      onRefresh: _load,
      children: [
        StatStrip(items: [
          StatItem(n('total'), 'Total'),
          StatItem(n('open'), 'Open', color: AppColors.warning),
          StatItem(n('resolved'), 'Resolved', color: AppColors.success),
          StatItem(n('cancelled'), 'Cancelled'),
        ]),
        if (_loading)
          const AppLoadingList()
        else if (_error != null)
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
        else if (_items.isEmpty)
          // v10.10 (run 1, R1): one "New complaint" button (the floating one), not two
          const AppEmptyState(icon: Icons.support_agent_rounded, title: 'No complaints', message: 'Anything you raise with HR shows here.')
        else
          for (final c in _items)
            AppCard(
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ComplaintDetailScreen(id: '${c['id']}'))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${c['subject']}', style: AppUi.title)),
                  StatusChip(label: _status['${c['status']}'] ?? '${c['status']}', tone: _tone('${c['status']}')),
                ]),
                const SizedBox(height: 2),
                Text('${c['code']} · ${kComplaintTypes['${c['type']}'] ?? c['type']} · ${niceDate(c['submittedAt'])}'
                    '${c['confidential'] == true ? ' · confidential' : ''}', style: AppUi.caption),
              ]),
            ),
        const SizedBox(height: 72),   // keeps the last card clear of the floating button
      ],
    );
  }
}

class NewComplaintScreen extends StatefulWidget {
  const NewComplaintScreen({super.key});
  @override
  State<NewComplaintScreen> createState() => _NewComplaintScreenState();
}

class _NewComplaintScreenState extends State<NewComplaintScreen> {
  final _subject = TextEditingController();
  final _text = TextEditingController();
  String _type = 'grievance';
  DateTime? _incident;
  final List<PickedDoc> _files = [];
  bool _busy = false;
  final WfDraft _draft = WfDraft();   // one per draft; a new one when the complaint changed after a failure (v10.5)
  final Map<PickedDoc, String> _uploaded = {};   // v10.5: each picked file is uploaded once

  @override
  void dispose() {
    _subject.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_subject.text.trim().length < 3) return showError(context, const WfApiError(422, 'VALIDATION', 'Enter the subject (at least 3 characters).'));
    if (_text.text.trim().length < 10) return showError(context, const WfApiError(422, 'VALIDATION', 'Describe the complaint (at least 10 characters).'));
    setState(() => _busy = true);
    try {
      final ids = <String>[];
      for (final f in _files) {
        ids.add(_uploaded[f] ??= await WfSelf.uploadDocument(f.bytes, kind: 'complaint_file', fileName: f.name));
      }
      final r = await WfSelf.complaintCreate(
          clientRef: _draft.refFor([_type, _subject.text.trim(), _text.text.trim(), _incident, ids]),
          type: _type, subject: _subject.text.trim(), description: _text.text.trim(),
          incidentDate: _incident, fileIds: ids);
      if (!mounted) return;
      showDone(context, WfSelf.sentText(r, 'Complaint ${r['code']} sent to HR'));
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // v10.10 (run 1, G3): Back asks before throwing away a typed complaint.
  bool get _dirty => _subject.text.trim().isNotEmpty || _text.text.trim().isNotEmpty || _files.isNotEmpty || _incident != null;

  @override
  Widget build(BuildContext context) => UnsavedGuard(
        isDirty: () => !_busy && _dirty,
        child: BannerScaffold(
        banner: selfBanner(context, eyebrow: 'HR', title: 'New complaint', subtitle: 'Only HR can see it'),
        bottomBar: AppBottomBar(child: AppButton(label: 'Send to HR', icon: Icons.send_rounded, loading: _busy, onPressed: _busy ? null : _send)),
        children: [
          AppCard(
            child: Column(children: [
              FittedDropdown(
                child: DropdownButtonFormField<String>(
                  initialValue: _type,
                  isExpanded: true,
                  decoration: fieldDecoration('Type'),
                  items: [for (final e in kComplaintTypes.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setState(() => _type = v ?? 'grievance'),
                ),
              ),
              if (_type == 'harassment')
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: AppInfoBanner(icon: Icons.lock_rounded, message: 'Harassment reports are confidential: only the HR people allowed to handle them can open it.'),
                ),
              const SizedBox(height: 12),
              TextField(controller: _subject, maxLength: 150, decoration: fieldDecoration('Subject')),
              const SizedBox(height: 4),
              TextField(controller: _text, maxLength: 5000, minLines: 4, maxLines: 10, decoration: fieldDecoration('What happened?')),
              const SizedBox(height: 8),
              AppCard(
                onTap: () async {
                  final now = DateTime.now();
                  final d = await showDatePicker(context: context, initialDate: _incident ?? now, firstDate: now.subtract(const Duration(days: 365)), lastDate: now);
                  if (d != null) setState(() => _incident = d);
                },
                child: Row(children: [
                  Icon(Icons.event_rounded, color: AppColors.tealLight),
                  const SizedBox(width: 10),
                  Expanded(child: Text(_incident == null ? 'When did it happen? (optional)' : niceDate(_incident!.toIso8601String()), style: AppUi.body)),
                ]),
              ),
            ]),
          ),
          SectionCard(title: 'Attachments (optional, up to 5)', children: [
            for (final f in _files)
              Row(children: [
                Icon(f.isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded, color: AppColors.tealLight),
                const SizedBox(width: 8),
                Expanded(child: Text('${f.name} · ${f.sizeText}', style: AppUi.caption)),
                IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(() => _files.remove(f))),
              ]),
            if (_files.length < 5)
              TextButton.icon(
                onPressed: () async {
                  final f = await pickDocument(context);
                  if (f != null) setState(() => _files.add(f));
                },
                icon: const Icon(Icons.attach_file_rounded),
                label: const Text('Add a photo or file'),
              ),
          ]),
        ],
      ),
      );
}

class ComplaintDetailScreen extends StatefulWidget {
  final String id;
  const ComplaintDetailScreen({super.key, required this.id});
  @override
  State<ComplaintDetailScreen> createState() => _ComplaintDetailScreenState();
}

class _ComplaintDetailScreenState extends State<ComplaintDetailScreen> {
  Map<String, dynamic>? _c;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await WfSelf.complaint(widget.id);
      if (mounted) setState(() { _c = c; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final history = [for (final h in (c?['history'] as List? ?? const [])) Map<String, dynamic>.from(h as Map)];
    return BannerScaffold(
      banner: AppBanner(eyebrow: 'Complaint', title: c == null ? 'Complaint' : '${c['subject']}', subtitle: c == null ? null : '${c['code']}',
          leading: const BannerBackButton()),
      onRefresh: _load,
      children: _error != null
          ? [AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)]
          : c == null
              ? const [AppLoadingList(count: 2)]
              : [
                  AppCard(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text('Status', style: AppUi.title)),
                        StatusChip(label: _status['${c['status']}'] ?? '${c['status']}', tone: _tone('${c['status']}')),
                      ]),
                      const SizedBox(height: 8),
                      InfoRow('Type', kComplaintTypes['${c['type']}'] ?? '${c['type']}'),
                      InfoRow('Sent', niceDate(c['submittedAt'], withTime: true)),
                      if (c['incidentDate'] != null) InfoRow('Happened on', niceDate(c['incidentDate'])),
                      if (c['confidential'] == true) const InfoRow('Confidential', 'Yes'),
                      if ('${c['resolution'] ?? ''}'.isNotEmpty) InfoRow('HR\'s answer', '${c['resolution']}', color: AppColors.success),
                    ]),
                  ),
                  SectionCard(title: 'What you wrote', children: [Text('${c['description'] ?? ''}', style: AppUi.body)]),
                  SectionCard(title: 'History', children: [
                    for (final h in history)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Icon(Icons.circle, size: 8, color: AppColors.tealLight),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${h['kind'] == 'created' ? 'Sent to HR' : 'Now ${_status['${h['status']}'] ?? h['status']}'} · ${niceDate(h['at'], withTime: true)}'
                              '${'${h['note'] ?? ''}'.isNotEmpty ? '\n${h['note']}' : ''}',
                              style: AppUi.caption,
                            ),
                          ),
                        ]),
                      ),
                  ]),
                ],
    );
  }
}
