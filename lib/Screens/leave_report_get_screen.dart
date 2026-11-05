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
import '../Services/wf_refresh.dart';
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import '../ui/nav_guard.dart';
import '../ui/online_gate.dart';
import 'SelfService/self_service_ui.dart';
import 'leave_screen.dart';
import 'requests_common.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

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

/// 6 Nov (§17.1): the type is null until the approver chooses it for a half day.
String leaveTypeName(Map<String, dynamic> r) {
  final t = '${r['leaveType'] ?? ''}'.trim();
  if (t.isNotEmpty) return t;
  return '${r['dayPart'] ?? 'full'}' == 'full' ? 'Leave' : 'Half day';
}

/// "Chosen at approval" / the server's settlementText ("0.5 day from Annual" …), or null for full days.
String? leaveSettlement(Map<String, dynamic> r) {
  final text = '${r['settlementText'] ?? ''}'.trim();
  if (text.isNotEmpty) return text;
  if ('${r['leaveType'] ?? ''}'.trim().isEmpty && '${r['dayPart'] ?? 'full'}' != 'full') return 'Chosen at approval';
  return null;
}

class LeaveHistoryScreen extends StatefulWidget {
  /// Opens this request's details at once (from a notification).
  final String? openId;
  /// v10.10 (run 1, R4): opened from the Half Day card — only half-day requests, and
  /// "New Request" opens the half-day form.
  final bool halfDayOnly;
  const LeaveHistoryScreen({super.key, this.openId, this.halfDayOnly = false});

  @override
  State<LeaveHistoryScreen> createState() => _LeaveHistoryScreenState();
}

class _LeaveHistoryScreenState extends State<LeaveHistoryScreen> with WfRefreshOnChange<LeaveHistoryScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'leave', 'config'};   // 20 Oct: a leave-POLICY change arrives as {shift, config}
  @override
  void onServerChange() => _load();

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
    // Phase 1 (17 Oct audit): NavGuard — a double tap opened two forms
    final sent = await NavGuard.push<bool>(context, (_) => LeaveScreen(isHalfDayMode: widget.halfDayOnly));
    if (sent == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = kFilterStates[_filter];
    final all = widget.halfDayOnly ? _items.where(isHalfDayLeave).toList() : _items;
    // v10.10 (run 1, R3/R5): the tiles count the rows themselves, so they add up and fit
    // ("0 · 0 days" was squeezed into one tile); the approved days go in the line below.
    final counts = RequestCounts.of(all);
    final days = widget.halfDayOnly ? 0.0 : (double.tryParse('${_summary['approvedDays'] ?? ''}') ?? approvedLeaveDays(all));
    final note = _loading ? null : requestTotalsNote(counts, extra: days > 0 ? '${leaveDays(days)} of leave approved' : null);
    final shown = state == null ? all : all.where((r) => r['state'] == state || (state == 'withdrawn' && r['state'] == 'cancelled')).toList();
    return BannerScaffold(
      banner: selfBanner(context,
          eyebrow: 'Requests',
          title: widget.halfDayOnly ? 'My half days' : 'My leave',
          subtitle: widget.halfDayOnly ? 'Half-day requests and decisions' : 'Requests and decisions'),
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
          total: _loading ? '–' : '${counts.total}',
          approved: _loading ? '–' : '${counts.approved}',
          rejected: _loading ? '–' : '${counts.rejected}',
          pending: _loading ? '–' : '${counts.pending}',
        ),
        if (note != null) RequestTotalsNote(note),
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
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
        else if (_error != null && _items.isEmpty)
          _loadProblem(_error!, widget.halfDayOnly ? 'your half-day requests' : 'your leave requests', _load)
        else if (shown.isEmpty)
          AppEmptyState(
            icon: Icons.beach_access_rounded,
            title: widget.halfDayOnly ? 'No half-day requests' : 'No leave requests',
            message: state == null
                ? (widget.halfDayOnly ? 'Your half-day requests will show here.' : 'Your leave requests will show here.')
                : 'Nothing ${kStateLabel[state]?.toLowerCase()}.',
            // v10.10 (run 1, R1): no second add button — the floating "New Request" is the one
          )
        else
          for (final r in shown) _card(r),
        const SizedBox(height: 72),   // keeps the last card clear of the floating button
      ],
    );
  }

  Widget _card(Map<String, dynamic> r) => AppCard(
        onTap: () => _open('${r['id']}'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(leaveTypeName(r), style: AppUi.title, overflow: TextOverflow.ellipsis)),
            stateChip('${r['state']}'),
          ]),
          const SizedBox(height: 4),
          Text(leaveSpan(r), style: AppUi.body.copyWith(fontSize: 13)),
          const SizedBox(height: 2),
          Text('${leaveDays(r['days'])} · ${r['code'] ?? ''} · sent ${niceDate(r['submittedAt'])}', style: AppUi.caption),
          if (leaveSettlement(r) case final st?) ...[
            const SizedBox(height: 2),
            Text(st, style: AppUi.caption),
          ],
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

class _LeaveDetailScreenState extends State<LeaveDetailScreen> with WfRefreshOnChange<LeaveDetailScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'leave', 'config'};   // 20 Oct: a leave-POLICY change arrives as {shift, config}
  @override
  void onServerChange() => _load();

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
    // v10.12 (P1 feedback): busy set before the dialog (a 2nd tap does nothing) + online-only gate.
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await OnlineGate.require(context)) return;
      if (!mounted) return;
      final reason = await confirmWithdraw(context, 'this leave request');
      if (reason == null || !mounted) return;
      await WfWait.run(context, () => WfSelf.leaveWithdraw(widget.id, reason: reason.isEmpty ? null : reason), what: WfWait.saving);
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
          title: r == null ? 'Leave' : leaveTypeName(r),
          subtitle: r == null ? null : '${r['code']} · ${leaveSpan(r)}',
          leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed)),
        ),
        bottomBar: r != null && r['canWithdraw'] == true
            ? AppBottomBar(child: AppButton(label: 'Withdraw request', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy, onPressed: _busy ? null : _withdraw))
            : null,
        onRefresh: _load,
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; a shown request stays on a failed refresh
        children: _error != null && r == null
            ? [_loadProblem(_error!, 'this leave request', _load)]
            : r == null
                ? const [AppLoadingList(count: 2)]
                : [
                    AppCard(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [Expanded(child: Text('Status', style: AppUi.title)), stateChip('${r['state']}')]),
                        const SizedBox(height: 8),
                        InfoRow('Dates', leaveSpan(r)),
                        InfoRow('Days counted', leaveDays(r['days'])),
                        if (r['isPaid'] != null) InfoRow('Leave', r['isPaid'] == true ? 'Paid' : 'Unpaid'),
                        if (leaveSettlement(r) case final st?) InfoRow('Settlement', st),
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
