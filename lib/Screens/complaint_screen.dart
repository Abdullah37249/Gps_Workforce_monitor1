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
//   • POST /mobile/complaints/:id/withdraw {reason ≥ 3}  → {id, code, status:'cancelled'}
//       v10.11 (run 1 R8): own complaint, only while open / in_progress; else 409 NOT_OPEN.
// HR answers in the portal; the employee gets an inbox message at each status change.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../Services/wf_my_views.dart';
import '../Services/wf_refresh.dart';
import '../ui/app_ui.dart';
import '../ui/nav_guard.dart';
import '../ui/online_gate.dart';
import '../ui/unsaved_guard.dart';
import 'SelfService/self_service_ui.dart';
import 'requests_common.dart';
import '../Services/wf_errors.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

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

class _ComplaintScreenState extends State<ComplaintScreen> with WfRefreshOnChange {
  bool _loading = true;
  Object? _error;
  Map<String, dynamic> _summary = const {};
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): HR answers / resolves a complaint → the open list follows
  @override
  Set<String> get refreshTopics => const {'complaints'};

  @override
  void onServerChange() => _load();

  Future<void> _load() async {
    // 26 Oct (stale-data audit): a reload keeps the rows on screen (the first load shows the skeleton)
    setState(() { _loading = _items.isEmpty; _error = null; });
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
    // Phase 1 (17 Oct audit): NavGuard — a double tap opened two forms
    final sent = await NavGuard.push<bool>(context, (_) => const NewComplaintScreen());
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
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
        else if (_error != null && _items.isEmpty)
          _loadProblem(_error!, 'your complaints', _load)
        else if (_items.isEmpty)
          // v10.10 (run 1, R1): one "New complaint" button (the floating one), not two
          const AppEmptyState(icon: Icons.support_agent_rounded, title: 'No complaints', message: 'Anything you raise with HR shows here.')
        else
          for (final c in _items)
            AppCard(
              // v10.11 (run 1 R8): a withdrawn complaint refreshes the list on the way back
              onTap: () async {
                final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ComplaintDetailScreen(id: '${c['id']}')));
                if (changed == true && mounted) _load();
              },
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
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
    try {
      final ids = <String>[];
      for (final f in _files) {
        ids.add(_uploaded[f] ??= await WfSelf.uploadDocument(f.bytes, kind: 'complaint_file', fileName: f.name));
      }
      if (!mounted) return;
      final r = await WfWait.run(context, () => WfSelf.complaintCreate(
          clientRef: _draft.refFor([_type, _subject.text.trim(), _text.text.trim(), _incident, ids]),
          type: _type, subject: _subject.text.trim(), description: _text.text.trim(),
          incidentDate: _incident, fileIds: ids), what: WfWait.sending);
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

class _ComplaintDetailScreenState extends State<ComplaintDetailScreen> with WfRefreshOnChange {
  Map<String, dynamic>? _c;
  Object? _error;
  // v10.11 (run 1 R8): withdraw — _busy blocks a double tap; _changed tells the list to reload
  bool _busy = false;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): HR's answer / new status shows on the open complaint
  @override
  Set<String> get refreshTopics => const {'complaints'};

  @override
  void onServerChange() => _load();

  Future<void> _load() async {
    try {
      final c = await WfSelf.complaint(widget.id);
      if (mounted) setState(() { _c = c; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  bool get _canWithdraw => _c != null && const {'open', 'in_progress'}.contains('${_c!['status']}');

  Future<void> _withdraw() async {
    if (_busy) return;
    setState(() => _busy = true);   // v10.11 (run 1 R8): set before the dialog — a 2nd tap does nothing
    try {
      final reason = await _askWithdrawReason(context);
      if (reason == null || !mounted) return;
      // v10.11 (run 1 R8): online only — nothing is queued for later
      if (!await OnlineGate.require(context)) return;   // v10.12 (P1 feedback): shared gate
      final r = await _complaintWithdraw(widget.id, reason);
      _changed = true;
      if (mounted) showDone(context, 'Complaint ${r['code'] ?? ''} withdrawn'.replaceAll('  ', ' '));
      await _load();
    } catch (e) {
      if (!mounted) return;
      // v10.11 (run 1 R8): 409 NOT_OPEN in plain words, then show the current status
      if (e is WfApiError && e.status == 409 && e.code == 'NOT_OPEN') {
        showError(context, const WfApiError(409, 'NOT_OPEN', 'This complaint can no longer be withdrawn — HR has already resolved or closed it.'));
        _changed = true;
        await _load();
      } else {
        showError(context, e);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final history = [for (final h in (c?['history'] as List? ?? const [])) Map<String, dynamic>.from(h as Map)];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: BannerScaffold(
      banner: AppBanner(eyebrow: 'Complaint', title: c == null ? 'Complaint' : '${c['subject']}', subtitle: c == null ? null : '${c['code']}',
          leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed))),
      // v10.11 (run 1 R8): Withdraw while HR has not finished it
      bottomBar: _canWithdraw
          ? AppBottomBar(child: AppButton(label: 'Withdraw complaint', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy, onPressed: _busy ? null : _withdraw))
          : null,
      onRefresh: _load,
      // Owner (17 Oct): never an error — saved copy or AppNoDataYet; a shown complaint stays on a failed refresh
      children: _error != null && c == null
          ? [_loadProblem(_error!, 'this complaint', _load)]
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
      ),
    );
  }
}

// v10.11 (run 1 R8): POST /complaints/:id/withdraw — same answer handling as WfSelf's helpers
// (kept here: wf_api.dart is not changed for this screen).
Future<Map<String, dynamic>> _complaintWithdraw(String id, String reason) async {
  final r = await WfApi.post('/complaints/$id/withdraw', {'reason': reason});
  dynamic j;
  try {
    j = r.body.isEmpty ? {} : jsonDecode(r.body);
  } catch (_) {
    j = {};
  }
  if (r.statusCode >= 200 && r.statusCode < 300) return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  final code = j is Map && j['code'] is String ? j['code'] as String : 'HTTP_${r.statusCode}';
  var msg = j is Map && j['message'] != null ? j['message'].toString() : '';
  if (j is Map && j['message'] is List) msg = (j['message'] as List).join('\n');
  if (msg.isEmpty) msg = WfMyViews.plainHttpReason(r.statusCode);   // Audit (selfservice): same plain words as WfSelf
  throw WfApiError(r.statusCode, code, msg, fromServer: true, referenceId: WfErrors.referenceIn(j));
}

/// v10.11 (run 1 R8): asks for the reason (at least 3 characters); null when kept.
Future<String?> _askWithdrawReason(BuildContext context) async {
  final ctrl = TextEditingController();
  final reason = await showDialog<String>(
    context: context,
    barrierDismissible: false,   // the 2nd tap of a double tap must not close it
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final ok = ctrl.text.trim().length >= 3;
        return AlertDialog(
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            IconTile(icon: Icons.undo_rounded, color: AppColors.error, background: AppColors.errorBg, size: 56),
            const SizedBox(height: 12),
            const Text('Withdraw this complaint?'),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('HR will stop working on it. You can send a new complaint later.', style: AppUi.caption),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLength: 300,
              onChanged: (_) => set(() {}),
              decoration: const InputDecoration(labelText: 'Reason', helperText: 'At least 3 characters', border: OutlineInputBorder()),
            ),
          ]),
          actions: [
            Row(children: [
              Expanded(child: AppButton(label: 'Keep it', kind: AppButtonKind.secondary, height: 48, onPressed: () => Navigator.pop(c))),
              const SizedBox(width: 10),
              Expanded(child: AppButton(label: 'Withdraw', kind: AppButtonKind.danger, height: 48, onPressed: ok ? () => Navigator.pop(c, ctrl.text.trim()) : null)),
            ]),
          ],
        );
      },
    ),
  );
  ctrl.dispose();
  return reason;
}
