// ═══════════════════════════════════════════════════════════════════════════
// leave_report_get_screen.dart — my leave requests + details
//
// Mobile API stage 2 (D-87). Replaces the old ORDS leaves/get list
// (LeaveRecord, LeaveHistoryViewModel):
//   • GET /leave  → summary (total, approved, rejected, pending) + list
//   • GET /leave/:id → dates, approval history (who, when, rejection reason)
//   • POST /leave/:id/withdraw only while pending (canWithdraw)
// An approved leave can only be cancelled by HR in the company portal.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import 'SelfService/self_service_ui.dart';
import 'leave_screen.dart';

String leaveSpan(Map<String, dynamic> r) {
  final from = '${r['from'] ?? ''}', to = '${r['to'] ?? ''}';
  final part = switch ('${r['dayPart'] ?? 'full'}') { 'first_half' => ' · first half', 'second_half' => ' · second half', _ => '' };
  return from == to ? '${niceDate(from)}$part' : '${niceDate(from)} – ${niceDate(to)}';
}

String leaveDays(dynamic v) {
  final n = double.tryParse('${v ?? ''}') ?? 0;
  if (n == 0.5) return 'Half day';
  final t = n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  return '$t day${n == 1 ? '' : 's'}';
}

class LeaveHistoryScreen extends StatefulWidget {
  /// Opens this request's details at once (from a notification).
  final String? openId;
  const LeaveHistoryScreen({super.key, this.openId});

  @override
  State<LeaveHistoryScreen> createState() => _LeaveHistoryScreenState();
}

class _LeaveHistoryScreenState extends State<LeaveHistoryScreen> {
  bool _loading = true;
  Object? _error;
  Map<String, dynamic> _summary = const {};
  List<Map<String, dynamic>> _items = [];
  int _filter = 0;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.openId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _open(widget.openId!));
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final j = await WfSelf.leaveList();
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _summary = Map<String, dynamic>.from(j['summary'] as Map? ?? const {});
        _items = (j['items'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _open(String id) async {
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => LeaveDetailScreen(id: id)));
    if (changed == true) _load();
  }

  Future<void> _new() async {
    final sent = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const LeaveScreen()));
    if (sent == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = kFilterStates[_filter];
    final shown = state == null ? _items : _items.where((r) => r['state'] == state || (state == 'withdrawn' && r['state'] == 'cancelled')).toList();
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Requests', title: 'My leave', subtitle: 'Requests and decisions'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.tealLight,
        foregroundColor: Colors.white,
        onPressed: _new,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Request'),
      ),
      onRefresh: _load,
      children: [
        RequestSummaryTiles(
          total: '${_summary['total'] ?? (_loading ? '–' : 0)}',
          approved: _loading ? '–' : '${_summary['approved'] ?? 0} · ${leaveDays(_summary['approvedDays'])}',
          rejected: '${_summary['rejected'] ?? (_loading ? '–' : 0)}',
          pending: '${_summary['pending'] ?? (_loading ? '–' : 0)}',
        ),
        // Right-edge fade hints that the chips scroll
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            colors: [Colors.black, Colors.black, Colors.transparent],
            stops: [0.0, 0.88, 1.0],
          ).createShader(r),
          child: AppFilterChips(labels: filterLabels(kFilterStates), index: _filter, onChanged: (i) => setState(() => _filter = i)),
        ),
        if (_loading)
          const AppLoadingList()
        else if (_error != null)
          AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)
        else if (shown.isEmpty)
          AppEmptyState(
            icon: Icons.beach_access_rounded,
            title: 'No leave requests',
            message: state == null ? 'Your leave requests will show here.' : 'Nothing ${kStateLabel[state]?.toLowerCase()}.',
            actionLabel: state == null ? 'Apply for leave' : null,
            onAction: state == null ? _new : null,
          )
        else
          for (final r in shown) _card(r),
      ],
    );
  }

  Widget _card(Map<String, dynamic> r) => AppCard(
        onTap: () => _open('${r['id']}'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('${r['leaveType'] ?? ''}', style: AppUi.title)),
            stateChip('${r['state']}'),
          ]),
          const SizedBox(height: 4),
          Text(leaveSpan(r), style: AppUi.body.copyWith(fontSize: 13)),
          const SizedBox(height: 2),
          Text('${leaveDays(r['days'])} · ${r['code'] ?? ''} · sent ${niceDate(r['submittedAt'])}', style: AppUi.caption),
          if (r['state'] == 'rejected' && '${r['note'] ?? ''}'.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Reason: ${r['note']}', style: AppUi.caption.copyWith(color: AppColors.error)),
          ],
        ]),
      );
}

class LeaveDetailScreen extends StatefulWidget {
  final String id;
  const LeaveDetailScreen({super.key, required this.id});

  @override
  State<LeaveDetailScreen> createState() => _LeaveDetailScreenState();
}

class _LeaveDetailScreenState extends State<LeaveDetailScreen> {
  Map<String, dynamic>? _r;
  Object? _error;
  bool _busy = false;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await WfSelf.leaveGet(widget.id);
      if (mounted) {
        setState(() {
          _r = r;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _withdraw() async {
    final reason = await confirmWithdraw(context, 'this leave request');
    if (reason == null) return;
    if (!mounted) return;   // v10.5: the screen may be closed by now
    setState(() => _busy = true);
    try {
      await WfSelf.leaveWithdraw(widget.id, reason: reason.isEmpty ? null : reason);
      _changed = true;
      if (mounted) showDone(context, 'Leave request withdrawn');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: BannerScaffold(
        banner: AppBanner(
          eyebrow: 'Leave request',
          title: r == null ? 'Leave' : '${r['leaveType']}',
          subtitle: r == null ? null : '${r['code']} · ${leaveSpan(r)}',
          leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed)),
        ),
        bottomBar: r != null && r['canWithdraw'] == true
            ? AppBottomBar(child: AppButton(label: 'Withdraw request', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy, onPressed: _busy ? null : _withdraw))
            : null,
        onRefresh: _load,
        children: _error != null
            ? [AppEmptyState(icon: Icons.cloud_off_rounded, title: 'Could not load', message: errorText(_error!), actionLabel: 'Try again', onAction: _load)]
            : r == null
                ? const [AppLoadingList(count: 2)]
                : [
                    AppCard(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [Expanded(child: Text('Status', style: AppUi.title)), stateChip('${r['state']}')]),
                        const SizedBox(height: 8),
                        InfoRow('Dates', leaveSpan(r)),
                        InfoRow('Days counted', leaveDays(r['days'])),
                        InfoRow('Leave', r['isPaid'] == true ? 'Paid' : 'Unpaid'),
                        InfoRow('Reason', '${r['reason'] ?? '–'}'),
                        InfoRow('Sent', niceDate(r['submittedAt'], withTime: true)),
                        if (r['decidedAt'] != null) InfoRow('Decided', '${niceDate(r['decidedAt'], withTime: true)}${r['decidedBy'] != null ? ' by ${r['decidedBy']}' : ''}'),
                        if ('${r['note'] ?? ''}'.isNotEmpty)
                          InfoRow(r['state'] == 'rejected' ? 'Rejection reason' : 'Note', '${r['note']}', color: r['state'] == 'rejected' ? AppColors.error : null),
                        if (r['hasDocument'] == true)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              onPressed: () => openDocument(context, () => WfSelf.leaveDocument(widget.id)),
                              icon: const Icon(Icons.attach_file_rounded),
                              label: const Text('View document'),
                            ),
                          ),
                      ]),
                    ),
                    if ((r['dates'] as List? ?? const []).isNotEmpty)
                      SectionCard(title: 'Days', children: [
                        for (final d in (r['dates'] as List))
                          Row(children: [
                            Expanded(child: Text(niceDate((d as Map)['date']), style: AppUi.body.copyWith(fontSize: 13))),
                            Text(d['kind'] == 'sandwich' ? 'Weekly off / holiday (counted)' : (d['fraction'] == 0.5 ? 'Half day' : 'Full day'),
                                style: AppUi.caption),
                          ]),
                      ]),
                    SectionCard(title: 'Approval history', children: [ApprovalHistory(history: (r['history'] as Map?)?.cast<String, dynamic>())]),
                  ],
      ),
    );
  }
}
