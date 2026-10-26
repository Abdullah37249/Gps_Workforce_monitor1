// ═══════════════════════════════════════════════════════════════════════════
// loan_advance_screen.dart — request a loan or a salary advance
//
// Mobile API stage 2 (D-87). Replaces the old ORDS loanpolicy/get +
// loanrequest/post form (LoanPolicyService, LoanSubmitService):
//   • limits come from GET /loans/rules (company settings in the portal):
//     advance ≤ a % of basic in ONE instalment; loan ≤ months of basic in at
//     most N instalments; one open request/loan at a time,
//   • when the company does not take requests (or one is already open) the
//     reason is shown and the form is locked,
//   • deducted from the monthly salary as agreed at approval time,
//   • POST /loans with one clientRef per draft (safe to send again).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../Services/wf_refresh.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import '../ui/unsaved_guard.dart';
import 'SelfService/self_service_ui.dart';
import 'loan_history_screen.dart';
import 'requests_common.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

class LoanAdvanceScreen extends StatefulWidget {
  /// Opened from the loans list: "See my loans" goes back to it instead of opening another.
  final bool fromHistory;
  const LoanAdvanceScreen({super.key, this.fromHistory = false});

  @override
  State<LoanAdvanceScreen> createState() => _LoanAdvanceScreenState();
}

class _LoanAdvanceScreenState extends State<LoanAdvanceScreen> with WfRefreshOnChange {
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  final WfDraft _draft = WfDraft();   // v10.5: a new ref when the request changed after a failure

  Map<String, dynamic>? _rules;
  Object? _error;
  String _kind = 'advance';
  int _installments = 1;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): new limits from HR reach the open form; the typed amount / reason stay
  @override
  Set<String> get refreshTopics => const {'loans', 'config'};

  @override
  void onServerChange() => _load();

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await WfSelf.loanRules();
      if (mounted) {
        setState(() {
          _rules = r;
          _error = null;
          // 26 Oct (stale-data audit): a lower instalment limit from HR keeps the pick inside it
          if (_installments > _maxInst) _installments = _maxInst < 1 ? 1 : _maxInst;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  String get _cur => '${_rules?['currency'] ?? ''}';
  Map<String, dynamic> get _adv => Map<String, dynamic>.from(_rules?['advance'] as Map? ?? const {});
  Map<String, dynamic> get _loan => Map<String, dynamic>.from(_rules?['loan'] as Map? ?? const {});
  int get _maxInst => (_loan['maxInstallments'] as num?)?.toInt() ?? 12;
  double? get _max => double.tryParse('${_kind == 'advance' ? _adv['maxAmount'] : _loan['maxAmount']}');
  double? get _value => double.tryParse(_amount.text.trim());
  bool get _blocked => _rules != null && _rules!['canRequest'] != true;

  String? get _amountError {
    final v = _value;
    if (_amount.text.trim().isEmpty) return null;
    if (v == null || v <= 0) return 'Enter the amount';
    if (_max != null && v > _max!) return 'At most ${money(_max, _cur)}';
    return null;
  }

  Future<void> _submit() async {
    final v = _value;
    if (v == null || v <= 0 || _amountError != null) {
      showError(context, WfApiError(400, 'AMOUNT', _amountError ?? 'Enter the amount.'));
      return;
    }
    if (_reason.text.trim().length < 3) {
      showError(context, const WfApiError(400, 'MISSING', 'Enter the reason.'));
      return;
    }
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _sending, (v) => setState(() => _sending = v))) return;
    try {
      if (!mounted) return;
      final r = await WfWait.run(context, () => WfSelf.loanCreate(
        clientRef: _draft.refFor([_kind, _amount.text.trim(), _kind == 'advance' ? 1 : _installments, _reason.text.trim()]),
        kind: _kind,
        amount: WfApi.amountWire(_amount.text) ?? _amount.text.trim(),
        installments: _kind == 'advance' ? 1 : _installments,
        reason: _reason.text.trim(),
      ), what: WfWait.saving);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AppDialog(
          icon: Icons.check_circle_rounded,
          title: _kind == 'advance' ? 'Advance request sent' : 'Loan request sent',
          message: WfSelf.sentText(r, 'Request ${r['code'] ?? ''} was sent to HR. Recovery starts in ${niceMonth(r['startMonth'])} '
              '(${r['installments']} instalment${r['installments'] == 1 ? '' : 's'}) once it is approved.'),
          actions: [AppButton(label: 'OK', onPressed: () => Navigator.pop(c))],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// v10.10 (run 1, G3): Back asks before throwing away a typed amount or reason.
  bool get _dirty => _amount.text.trim().isNotEmpty || _reason.text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) {
    return UnsavedGuard(
      isDirty: () => !_sending && _dirty,
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Requests', title: 'Loan / advance', subtitle: 'Deducted from your salary as agreed'),
      bottomBar: _rules == null || _blocked
          ? null
          : AppBottomBar(
              summary: _value != null && _amountError == null
                  ? Text(
                      _kind == 'advance'
                          ? '${money(_value, _cur)} deducted from next salary'
                          : '$_installments × ${money(_value! / _installments, _cur)} a month',
                      style: AppUi.title.copyWith(fontSize: 13.5),
                    )
                  : null,
              child: AppButton(label: 'Send for approval', icon: Icons.send_rounded, loading: _sending, onPressed: _sending ? null : _submit),
            ),
      body: RequestFormList(onRefresh: _load, keepKeyboardRoom: _rules != null && !_blocked, children: _body()),
      ),
    );
  }

  List<Widget> _body() {
    final r = _rules;
    // Owner (17 Oct): never an error — saved copy or AppNoDataYet; loaded rules stay on a failed refresh
    if (_error != null && r == null) {
      return [_loadProblem(_error!, 'your loan and advance limits', _load)];
    }
    if (r == null) return const [AppLoadingList(count: 2)];
    final blocked = r['blockedReason'] is Map ? '${(r['blockedReason'] as Map)['message']}' : null;
    return [
      // v10.10 (run 1, R6): one row per figure, with the currency, so long amounts never touch
      // the dividers (three big numbers in tiles did)
      AppCard(
        child: Column(children: [
          InfoRow('Basic salary', money(r['basicSalary'], _cur)),
          InfoRow('Max advance', money(_adv['maxAmount'], _cur), color: AppColors.success),
          InfoRow('Max loan', money(_loan['maxAmount'], _cur), color: AppColors.success),
        ]),
      ),
      if (_blocked) ...[
        AppInfoBanner(icon: Icons.lock_outline_rounded, tone: InfoTone.warning, message: blocked ?? 'You cannot send a request now.'),
        // v10.10 (run 1, R6): a way to the open request the message talks about
        OutlinedButton.icon(
          onPressed: () => widget.fromHistory
              ? Navigator.pop(context)
              : Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const LoanHistoryScreen())),
          icon: const Icon(Icons.history_rounded),
          label: const Text('See my loans and advances'),
        ),
      ],
      if (!_blocked) ...[
        SectionCard(number: 1, title: 'What do you need?', children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'advance', label: Text('Salary advance'), icon: Icon(Icons.bolt_rounded)),
              ButtonSegment(value: 'loan', label: Text('Loan'), icon: Icon(Icons.account_balance_rounded)),
            ],
            selected: {_kind},
            onSelectionChanged: (s) => setState(() {
              _kind = s.first;
              _installments = _kind == 'advance' ? 1 : _installments.clamp(1, _maxInst);
            }),
          ),
          Text(
            _kind == 'advance'
                ? 'Up to ${_fmtPct(_adv['percentOfBasic'])}% of your basic salary, deducted in full from the next salary.'
                : 'Up to ${_fmtPct(_loan['monthsOfBasic'])} month(s) of basic salary, repaid in at most $_maxInst monthly instalments.',
            style: AppUi.caption,
          ),
        ]),
        SectionCard(number: 2, title: 'Amount', children: [
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [amountInput(_cur)],   // v10.5: the currency's decimals
            decoration: fieldDecoration('Amount ($_cur)', helper: _max == null ? null : 'Maximum ${money(_max, _cur)}').copyWith(errorText: _amountError),
            onChanged: (_) => setState(() {}),
          ),
          if (_kind == 'loan') ...[
            Row(children: [
              Expanded(child: Text('Monthly instalments', style: AppUi.body)),
              IconButton(onPressed: _installments > 1 ? () => setState(() => _installments--) : null, icon: const Icon(Icons.remove_circle_outline_rounded)),
              Text('$_installments', style: AppUi.mono.copyWith(fontSize: 16)),
              IconButton(onPressed: _installments < _maxInst ? () => setState(() => _installments++) : null, icon: const Icon(Icons.add_circle_outline_rounded)),
            ]),
          ],
          Text('Recovery starts in ${niceMonth(r['firstMonth'])} (HR may agree another schedule when approving).', style: AppUi.caption),
        ]),
        SectionCard(number: 3, title: 'Reason', children: [
          TextField(controller: _reason, maxLines: 3, maxLength: 500, decoration: fieldDecoration('Reason', hint: 'e.g. School fees')),
        ]),
      ],
    ];
  }

  static String _fmtPct(dynamic v) {
    final n = double.tryParse('${v ?? ''}') ?? 0;
    return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  }
}
