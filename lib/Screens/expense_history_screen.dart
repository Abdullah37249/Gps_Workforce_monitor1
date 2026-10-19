// ═══════════════════════════════════════════════════════════════════════════
// expense_history_screen.dart — my expense claims + details
//
// Mobile API stage 2 (D-87). Replaces the old ORDS gpsexpense/get list
// (ExpenseRecord, ExpenseHistoryService):
//   • GET /expenses → summary (total, approved amount, rejected amount,
//     pending) + list; "Paid" once the salary that pays it is locked
//   • GET /expenses/:id → items, receipts, approval history
//   • POST /expenses/:id/withdraw only while pending (canWithdraw)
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
import 'expense_claim_screen.dart';
import 'requests_common.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

const List<String?> _expenseFilters = [null, 'pending', 'approved', 'paid', 'rejected', 'withdrawn'];

class ExpenseHistoryScreen extends StatefulWidget {
  final String? openId;
  const ExpenseHistoryScreen({super.key, this.openId});

  @override
  State<ExpenseHistoryScreen> createState() => _ExpenseHistoryScreenState();
}

class _ExpenseHistoryScreenState extends State<ExpenseHistoryScreen> with WfRefreshOnChange<ExpenseHistoryScreen>, SecureScreenMixin<ExpenseHistoryScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'expenses'};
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
      final j = await WfSelf.expenseList();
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
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => ExpenseDetailScreen(id: id)));
    if (changed == true) _load();
  }

  Future<void> _new() async {
    // Phase 1 (17 Oct audit): NavGuard — a double tap opened two forms
    final sent = await NavGuard.push<bool>(context, (_) => const ExpenseClaimScreen());
    if (sent == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = _expenseFilters[_filter];
    final shown = state == null ? _items : _items.where((r) => r['state'] == state || (state == 'withdrawn' && r['state'] == 'cancelled')).toList();
    final cur = _summary['currency'];
    final counts = RequestCounts.of(_items);
    final note = _loading ? null : requestTotalsNote(counts);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Expenses', title: 'My expense claims', subtitle: 'Claims, payments and decisions'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.tealLight,
        foregroundColor: Colors.white,
        onPressed: _new,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Request'),
      ),
      onRefresh: _load,
      children: [
        // v10.10 (run 1, R6): counts in the tiles (amounts were scaled down to fit); the amounts
        // get their own rows below at a readable size.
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
        // Right-edge fade hints that the chips scroll
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            colors: [Colors.black, Colors.black, Colors.transparent],
            stops: [0.0, 0.88, 1.0],
          ).createShader(r),
          child: AppFilterChips(labels: filterLabels(_expenseFilters), index: _filter, onChanged: (i) => setState(() => _filter = i)),
        ),
        if (_loading)
          const AppLoadingList()
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
        else if (_error != null && _items.isEmpty)
          _loadProblem(_error!, 'your expense claims', _load)
        else if (shown.isEmpty)
          AppEmptyState(
            icon: Icons.receipt_long_rounded,
            title: 'No expense claims',
            message: state == null ? 'Your expense claims will show here.' : 'Nothing ${kStateLabel[state]?.toLowerCase()}.',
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
            Expanded(child: Text('${r['title'] ?? ''}', style: AppUi.title)),
            stateChip('${r['state']}'),
          ]),
          const SizedBox(height: 4),
          Text(money(r['total'], r['currency']), style: AppUi.mono.copyWith(fontSize: 15)),
          const SizedBox(height: 2),
          Text('${r['code']} · ${r['items']} item${r['items'] == 1 ? '' : 's'} · sent ${niceDate(r['submittedAt'])}'
              '${r['payInMonth'] != null && r['state'] == 'approved' ? ' · paid with ${niceMonth(r['payInMonth'])} salary' : ''}', style: AppUi.caption),
          if (r['state'] == 'rejected' && '${r['note'] ?? ''}'.isNotEmpty)
            Text('Reason: ${r['note']}', style: AppUi.caption.copyWith(color: AppColors.error)),
        ]),
      );
}

class ExpenseDetailScreen extends StatefulWidget {
  final String id;
  const ExpenseDetailScreen({super.key, required this.id});

  @override
  State<ExpenseDetailScreen> createState() => _ExpenseDetailScreenState();
}

class _ExpenseDetailScreenState extends State<ExpenseDetailScreen> with WfRefreshOnChange<ExpenseDetailScreen>, SecureScreenMixin<ExpenseDetailScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'expenses'};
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
      final r = await WfSelf.expenseGet(widget.id);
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
      final reason = await confirmWithdraw(context, 'this claim');
      if (reason == null || !mounted) return;
      await WfWait.run(context, () => WfSelf.expenseWithdraw(widget.id, reason: reason.isEmpty ? null : reason), what: WfWait.saving);
      _changed = true;
      if (mounted) showDone(context, 'Expense claim withdrawn');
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
          eyebrow: 'Expense claim',
          title: r == null ? 'Claim' : '${r['title']}',
          subtitle: r == null ? null : '${r['code']} · ${money(r['total'], cur)}',
          leading: BannerBackButton(onTap: () => Navigator.pop(context, _changed)),
        ),
        bottomBar: r != null && r['canWithdraw'] == true
            ? AppBottomBar(child: AppButton(label: 'Withdraw claim', icon: Icons.undo_rounded, kind: AppButtonKind.danger, loading: _busy, onPressed: _busy ? null : _withdraw))
            : null,
        onRefresh: _load,
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; a shown claim stays on a failed refresh
        children: _error != null && r == null
            ? [_loadProblem(_error!, 'this claim', _load)]
            : r == null
                ? const [AppLoadingList(count: 2)]
                : [
                    AppCard(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [Expanded(child: Text('Status', style: AppUi.title)), stateChip('${r['state']}')]),
                        const SizedBox(height: 8),
                        InfoRow('Total', money(r['total'], cur)),
                        // Audit (15 Oct): compared as numbers ("100" vs "100.00" is the same amount)
                        if (r['payable'] != null && double.tryParse('${r['payable']}') != double.tryParse('${r['total']}'))
                          InfoRow('Payable', money(r['payable'], cur)),
                        if (r['payInMonth'] != null) InfoRow('Paid with salary of', niceMonth(r['payInMonth'])),
                        if (r['paidOn'] != null) InfoRow('Paid on', niceDate(r['paidOn'])),
                        InfoRow('Sent', niceDate(r['submittedAt'], withTime: true)),
                        if (r['decidedAt'] != null) InfoRow('Decided', '${niceDate(r['decidedAt'], withTime: true)}${r['decidedBy'] != null ? ' by ${r['decidedBy']}' : ''}'),
                        if ('${r['note'] ?? ''}'.isNotEmpty)
                          InfoRow(r['state'] == 'rejected' ? 'Rejection reason' : 'Note', '${r['note']}', color: r['state'] == 'rejected' ? AppColors.error : null),
                      ]),
                    ),
                    SectionCard(title: 'Items', children: [
                      for (final l in (r['lines'] as List? ?? const []))
                        _line(Map<String, dynamic>.from(l as Map), cur),
                    ]),
                    SectionCard(title: 'Approval history', children: [ApprovalHistory(history: (r['history'] as Map?)?.cast<String, dynamic>())]),
                  ],
      ),
    );
  }

  Widget _line(Map<String, dynamic> l, dynamic cur) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${l['category']} · ${niceDate(l['date'])}', style: AppUi.body.copyWith(fontSize: 13, fontWeight: FontWeight.w600)),
            Text('${l['description'] ?? ''}', style: AppUi.caption),
            if (l['overLimit'] == true) Text('Above the category limit', style: AppUi.caption.copyWith(color: AppColors.warning)),
          ]),
        ),
        Text(money(l['amount'], l['currency'] ?? cur), style: AppUi.mono.copyWith(fontSize: 13)),
        // Audit (15 Oct): no receipt button when the line has no number (it crashed on a missing lineNo)
        if (l['hasReceipt'] == true && l['lineNo'] is num)
          IconButton(
            tooltip: 'View receipt',
            icon: Icon(Icons.receipt_rounded, color: AppColors.tealLight),
            onPressed: () => openDocument(context, () => WfSelf.expenseReceipt(widget.id, (l['lineNo'] as num).toInt())),
          ),
      ]);
}
