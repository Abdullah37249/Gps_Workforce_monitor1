// ═══════════════════════════════════════════════════════════════════════════
// loan_history_screen.dart — my loans and salary advances + details
//
// Mobile API stage 2 (D-87). Replaces the old ORDS loan/get list
// (LoanRecord, LoanHistoryService):
//   • GET /loans → summary (total, approved amount, rejected amount,
//     pending, outstanding) + list with the next salary deduction
//   • GET /loans/:id → instalment schedule, deductions, approval history
//   • POST /loans/:id/withdraw only while pending (canWithdraw)
// ═══════════════════════════════════════════════════════════════════════════
import '../Services/wf_refresh.dart';
import 'package:flutter/material.dart';
import '../ui/secure_screen.dart';   // owner (19 Oct, MASVS): no screenshots here

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../ui/app_ui.dart';
import '../ui/nav_guard.dart';
import '../ui/online_gate.dart';
import 'SelfService/self_service_ui.dart';
import 'loan_advance_screen.dart';
import 'requests_common.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

const List<String?> _loanFilters = [null, 'pending', 'approved', 'repaid', 'rejected', 'withdrawn'];

String loanKind(dynamic k) => k == 'advance' ? 'Salary advance' : 'Loan';

class LoanHistoryScreen extends StatefulWidget {
  final String? openId;
  const LoanHistoryScreen({super.key, this.openId});

  @override
  State<LoanHistoryScreen> createState() => _LoanHistoryScreenState();
}

class _LoanHistoryScreenState extends State<LoanHistoryScreen> with WfRefreshOnChange<LoanHistoryScreen>, SecureScreenMixin<LoanHistoryScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'loans'};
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
      final j = await WfSelf.loanList();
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
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => LoanDetailScreen(id: id)));
    if (changed == true) _load();
  }

  Future<void> _new() async {
    // Phase 1 (17 Oct audit): NavGuard — a double tap opened two forms
    final sent = await NavGuard.push<bool>(context, (_) => const LoanAdvanceScreen(fromHistory: true));
    if (sent == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = _loanFilters[_filter];
    // Audit (15 Oct): "Approved" lists what the Approved tile counts (incl. running / repaid / closed)
    final shown = state == null
        ? _items
        : _items.where((r) => state == 'approved' ? isApprovedState(r['state']) : (r['state'] == state || (state == 'withdrawn' && r['state'] == 'cancelled'))).toList();
    final cur = _summary['currency'];
    final outstanding = double.tryParse('${_summary['outstanding'] ?? ''}') ?? 0;
    final counts = RequestCounts.of(_items);
    final note = _loading ? null : requestTotalsNote(counts);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Requests', title: 'Loans & advances', subtitle: 'Requests, repayments and decisions'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.tealLight,
        foregroundColor: Colors.white,
        onPressed: _new,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Request'),
      ),
      onRefresh: _load,
      children: [
        // v10.10 (run 1, R6): counts in the tiles (the amounts were scaled down to ~8 sp to fit);
        // the amounts get their own rows below at a readable size.
        RequestSummaryTiles(
          total: _loading ? '–' : '${counts.total}',
          approved: _loading ? '–' : '${counts.approved}',
          rejected: _loading ? '–' : '${counts.rejected}',
          pending: _loading ? '–' : '${counts.pending}',
        ),
        if (note != null) RequestTotalsNote(note),
        if (!_loading && _items.isNotEmpty)   // Owner (17 Oct): rows kept on a failed refresh keep their amounts
          AppCard(
            child: Column(children: [
              InfoRow('Approved amount', money(_summary['approvedAmount'], cur), color: AppColors.success),
              InfoRow('Rejected amount', money(_summary['rejectedAmount'], cur)),
            ]),
          ),
        if (!_loading && outstanding > 0)
          AppInfoBanner(icon: Icons.account_balance_wallet_rounded, message: 'Still to repay: ${money(outstanding, cur)}'),
        // Right-edge fade hints that the chips scroll
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            colors: [Colors.black, Colors.black, Colors.transparent],
            stops: [0.0, 0.88, 1.0],
          ).createShader(r),
          child: AppFilterChips(labels: filterLabels(_loanFilters), index: _filter, onChanged: (i) => setState(() => _filter = i)),
        ),
        if (_loading)
          const AppLoadingList()
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
        else if (_error != null && _items.isEmpty)
          _loadProblem(_error!, 'your loans and advances', _load)
        else if (shown.isEmpty)
          AppEmptyState(
            icon: Icons.account_balance_rounded,
            title: 'No loans or advances',
            message: state == null ? 'Your requests will show here.' : 'Nothing ${kStateLabel[state]?.toLowerCase()}.',
            // v10.10 (run 1, R1): no second add button — the floating "New Request" is the one
          )
        else
          for (final r in shown) _card(r),
        const SizedBox(height: 72),   // keeps the last card clear of the floating button
      ],
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final next = r['nextDeduction'] as Map?;
    return AppCard(
      onTap: () => _open('${r['id']}'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${loanKind(r['kind'])} · ${money(r['amount'], r['currency'])}', style: AppUi.title)),
          stateChip('${r['state']}'),
        ]),
        const SizedBox(height: 4),
        Text('${r['code']} · ${r['installments']} instalment${r['installments'] == 1 ? '' : 's'} · sent ${niceDate(r['submittedAt'])}', style: AppUi.caption),
        if (next != null) ...[
          const SizedBox(height: 4),
          Text('Next deduction: ${money(next['amount'], r['currency'])} from the ${niceMonth(next['month'])} salary',
              style: AppUi.body.copyWith(fontSize: 13, color: AppColors.textTeal)),
        ],
        if (r['outstanding'] != null && r['state'] == 'approved')
          Text('Outstanding: ${money(r['outstanding'], r['currency'])}', style: AppUi.caption),
        if (r['state'] == 'rejected' && '${r['note'] ?? ''}'.isNotEmpty)
          Text('Reason: ${r['note']}', style: AppUi.caption.copyWith(color: AppColors.error)),
      ]),
    );
  }
}

class LoanDetailScreen extends StatefulWidget {
  final String id;
  const LoanDetailScreen({super.key, required this.id});

  @override
  State<LoanDetailScreen> createState() => _LoanDetailScreenState();
}

class _LoanDetailScreenState extends State<LoanDetailScreen> with WfRefreshOnChange<LoanDetailScreen>, SecureScreenMixin<LoanDetailScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'loans'};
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
      final r = await WfSelf.loanGet(widget.id);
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
      final reason = await confirmWithdraw(context, 'this request');
      if (reason == null || !mounted) return;
      await WfWait.run(context, () => WfSelf.loanWithdraw(widget.id, reason: reason.isEmpty ? null : reason), what: WfWait.saving);
      _changed = true;
      if (mounted) showDone(context, 'Request withdrawn');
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
    final cur = r?['currency'];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: BannerScaffold(
        banner: AppBanner(
          eyebrow: 'Loan / advance',
          title: r == null ? 'Request' : '${loanKind(r['kind'])} · ${money(r['amount'], cur)}',
          subtitle: r == null ? null : '${r['code']}',
          leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed)),
        ),
        bottomBar: r != null && r['canWithdraw'] == true
            ? AppBottomBar(child: AppButton(label: 'Withdraw request', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy, onPressed: _busy ? null : _withdraw))
            : null,
        onRefresh: _load,
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; a shown request stays on a failed refresh
        children: _error != null && r == null
            ? [_loadProblem(_error!, 'this request', _load)]
            : r == null
                ? const [AppLoadingList(count: 2)]
                : [
                    AppCard(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [Expanded(child: Text('Status', style: AppUi.title)), stateChip('${r['state']}')]),
                        const SizedBox(height: 8),
                        InfoRow('Amount', money(r['amount'], cur)),
                        InfoRow('Instalments', '${r['installments']} × ${money(r['installmentAmount'], cur)}'),
                        if (r['startMonth'] != null) InfoRow('Recovery from', niceMonth(r['startMonth'])),
                        if (r['outstanding'] != null) ...[
                          InfoRow('Recovered', money(r['recovered'], cur)),
                          InfoRow('Outstanding', money(r['outstanding'], cur)),
                        ],
                        InfoRow('Reason', '${r['reason'] ?? '–'}'),
                        InfoRow('Sent', niceDate(r['submittedAt'], withTime: true)),
                        if (r['decidedAt'] != null) InfoRow('Decided', '${niceDate(r['decidedAt'], withTime: true)}${r['decidedBy'] != null ? ' by ${r['decidedBy']}' : ''}'),
                        if ('${r['note'] ?? ''}'.isNotEmpty)
                          InfoRow(r['state'] == 'rejected' ? 'Rejection reason' : 'Note', '${r['note']}', color: r['state'] == 'rejected' ? AppColors.error : null),
                      ]),
                    ),
                    if ((r['schedule'] as List? ?? const []).isNotEmpty)
                      SectionCard(title: 'Salary deductions', children: [
                        for (final s in (r['schedule'] as List))
                          Row(children: [
                            Expanded(child: Text(niceMonth((s as Map)['month']), style: AppUi.body.copyWith(fontSize: 13))),
                            Text(money(s['amount'], cur), style: AppUi.mono.copyWith(fontSize: 13)),
                            const SizedBox(width: 8),
                            Icon(
                              (double.tryParse('${s['deducted']}') ?? 0) > 0 ? Icons.check_circle_rounded : Icons.schedule_rounded,
                              size: 16,
                              color: (double.tryParse('${s['deducted']}') ?? 0) > 0 ? AppColors.success : AppColors.textMuted,
                            ),
                          ]),
                      ]),
                    // v10.5 (audit MEDIUM): every recovery — salary, cash and reversals (cash paid to HR
                    // was not shown, so the schedule looked unpaid)
                    if ((r['recoveries'] as List? ?? const []).isNotEmpty)
                      SectionCard(title: 'Recoveries', children: [
                        for (final rc in (r['recoveries'] as List))
                          Row(children: [
                            Expanded(
                              child: Text(
                                '${niceMonth((rc as Map)['month'])} · ${switch ('${rc['kind']}') { 'payroll' => 'Salary', 'cash' => 'Cash', 'reversal' => 'Reversal', 'settlement' => 'Final settlement', _ => '${rc['kind']}' }}',
                                style: AppUi.body.copyWith(fontSize: 13),
                              ),
                            ),
                            Text(money(rc['amount'], cur), style: AppUi.mono.copyWith(fontSize: 13)),
                          ]),
                      ]),
                    SectionCard(title: 'Approval history', children: [ApprovalHistory(history: (r['history'] as Map?)?.cast<String, dynamic>())]),
                  ],
      ),
    );
  }
}
