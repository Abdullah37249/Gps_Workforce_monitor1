// ═══════════════════════════════════════════════════════════════════════════
// expense_claim_screen.dart — claim work expenses (one claim, many items)
//
// Mobile API stage 2 (D-87). Replaces the old ORDS expensetype/get +
// expense/post form (ExpenseTypeService, ExpenseClaimSubmitService):
//   • categories come from GET /expenses/categories (managed by HR),
//   • a receipt is asked per item by the category's rule: always, or only
//     above an amount; receipts are uploaded first (POST /files,
//     kind expense_receipt, PDF / JPEG / PNG ≤ 5 MB),
//   • POST /expenses with one clientRef per draft (safe to send again);
//     the claim is paid with the salary once HR approves it.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../Services/wf_refresh.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import '../ui/unsaved_guard.dart';
import 'SelfService/self_service_ui.dart';
import 'requests_common.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

class _Line {
  String? categoryId;
  DateTime date = DateTime.now();
  final TextEditingController description = TextEditingController();
  final TextEditingController amount = TextEditingController();
  PickedDoc? receipt;
  String? receiptFileId;

  void dispose() {
    description.dispose();
    amount.dispose();
  }
}

class ExpenseClaimScreen extends StatefulWidget {
  const ExpenseClaimScreen({super.key});

  @override
  State<ExpenseClaimScreen> createState() => _ExpenseClaimScreenState();
}

class _ExpenseClaimScreenState extends State<ExpenseClaimScreen> with WfRefreshOnChange {
  final _title = TextEditingController();
  final WfDraft _draft = WfDraft();   // v10.5: a new ref when the claim changed after a failure
  final List<_Line> _lines = [_Line()];

  List<Map<String, dynamic>> _cats = [];
  String _cur = '';
  Object? _error;
  bool _loading = true;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // 26 Oct (stale-data audit): new categories / receipt rules from HR reach the open form; the
  // typed claim stays
  @override
  Set<String> get refreshTopics => const {'expenses', 'config'};

  @override
  void onServerChange() => _load();

  @override
  void dispose() {
    _title.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _cats.isEmpty;   // 26 Oct (stale-data audit): a reload keeps the form on screen (as leave)
      _error = null;
    });
    try {
      final j = await WfSelf.expenseCategories();
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _cur = '${j['currency'] ?? ''}';
        _cats = (j['categories'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        // 26 Oct (stale-data audit): a category no longer offered is un-picked (never a stale pick)
        for (final l in _lines) {
          if (l.categoryId != null && _cat(l.categoryId) == null) l.categoryId = null;
        }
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

  Map<String, dynamic>? _cat(String? id) {
    for (final c in _cats) {
      if ('${c['id']}' == id) return c;
    }
    return null;
  }

  /// never | always | above_amount (then only when the amount is above it).
  bool _receiptNeeded(_Line l) {
    final rule = (_cat(l.categoryId)?['receipt'] as Map?) ?? const {};
    if (rule['required'] == 'always') return true;
    if (rule['required'] == 'above_amount') {
      final above = double.tryParse('${rule['aboveAmount']}') ?? 0;
      return (double.tryParse(l.amount.text.trim()) ?? 0) > above;
    }
    return false;
  }

  String? _receiptHint(_Line l) {
    final rule = (_cat(l.categoryId)?['receipt'] as Map?) ?? const {};
    if (rule['required'] == 'always') return 'Receipt required';
    if (rule['required'] == 'above_amount') return 'Receipt required above ${money(rule['aboveAmount'], _cur)}';
    return null;
  }

  double get _total => _lines.fold(0, (n, l) => n + (double.tryParse(l.amount.text.trim()) ?? 0));

  String? _validate() {
    if (_title.text.trim().length < 2) return 'Enter a title for the claim, e.g. "Client visit Lahore".';
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      final n = i + 1;
      if (l.categoryId == null) return 'Item $n: choose the category.';
      if (l.description.text.trim().length < 2) return 'Item $n: describe the expense.';
      final a = double.tryParse(l.amount.text.trim());
      if (a == null || a <= 0) return 'Item $n: enter the amount.';
      if (_receiptNeeded(l) && l.receipt == null) return 'Item $n: attach the receipt.';
    }
    return null;
  }

  Future<void> _submit() async {
    final msg = _validate();
    if (msg != null) {
      showError(context, WfApiError(400, 'MISSING', msg));
      return;
    }
    // v10.12 (P1 feedback): busy guard before any await + online-only gate.
    if (!await OnlineGate.begin(context, _sending, (v) => setState(() => _sending = v))) return;
    try {
      for (final l in _lines) {
        if (l.receipt != null && l.receiptFileId == null) {
          l.receiptFileId = await WfSelf.uploadDocument(l.receipt!.bytes, kind: 'expense_receipt', fileName: l.receipt!.name);
        }
      }
      final lines = [
        for (final l in _lines)
          {'categoryId': l.categoryId, 'date': l.date, 'description': l.description.text.trim(), 'amount': WfApi.amountWire(l.amount.text) ?? l.amount.text.trim(), 'receiptFileId': l.receiptFileId},
      ];
      if (!mounted) return;
      final r = await WfWait.run(context, () => WfSelf.expenseCreate(
        clientRef: _draft.refFor([_title.text.trim(), for (final l in lines) [l['categoryId'], '${l['date']}', l['description'], l['amount'], l['receiptFileId']]]),
        title: _title.text.trim(),
        lines: lines,
      ), what: WfWait.saving);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AppDialog(
          icon: Icons.check_circle_rounded,
          title: 'Expense claim sent',
          message: WfSelf.sentText(r, 'Claim ${r['code'] ?? ''} (${money(r['total'], _cur)}) was sent to HR. '
              'Once approved it is paid with your ${niceMonth(r['payInMonth'])} salary.'),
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

  /// v10.10 (run 1, G3): Back asks before throwing away typed items.
  bool get _dirty =>
      _title.text.trim().isNotEmpty ||
      _lines.length > 1 ||
      _lines.any((l) => l.categoryId != null || l.description.text.trim().isNotEmpty || l.amount.text.trim().isNotEmpty || l.receipt != null);

  @override
  Widget build(BuildContext context) {
    final ready = !(_loading || _cats.isEmpty);   // Owner (17 Oct): loaded categories stay usable on a failed refresh
    return UnsavedGuard(
      isDirty: () => !_sending && _dirty,
      child: BannerScaffold(
      banner: selfBanner(context, eyebrow: 'Expenses', title: 'New expense claim', subtitle: 'Paid with your salary after approval'),
      bottomBar: !ready
          ? null
          : AppBottomBar(
              summary: Text('Total ${money(_total, _cur)} · ${_lines.length} item${_lines.length == 1 ? '' : 's'}',
                  style: AppUi.title.copyWith(fontSize: 13.5)),
              child: AppButton(label: 'Send for approval', icon: Icons.send_rounded, loading: _sending, onPressed: _sending ? null : _submit),
            ),
      // v10.10 (run 1, R10): room after the last item, so closing the keyboard does not pull
      // the form down under the finger (the next tap landed in Description)
      body: RequestFormList(onRefresh: _load, keepKeyboardRoom: ready, children: _body()),
      ),
    );
  }

  List<Widget> _body() {
    if (_loading) return const [AppLoadingList(message: 'Loading categories…')];
    // Owner (17 Oct): never an error — saved copy or AppNoDataYet
    if (_error != null && _cats.isEmpty) {
      return [_loadProblem(_error!, 'the expense categories', _load)];
    }
    if (_cats.isEmpty) {
      return [const AppEmptyState(icon: Icons.receipt_long_rounded, title: 'No expense categories', message: 'HR has not set up expense categories yet.')];
    }
    return [
      SectionCard(number: 1, title: 'Claim', children: [
        TextField(controller: _title, maxLength: 120, decoration: fieldDecoration('Title', hint: 'e.g. Client visit Lahore')),
      ]),
      for (var i = 0; i < _lines.length; i++) _lineCard(i),
      OutlinedButton.icon(
        onPressed: _lines.length >= 50 ? null : () => setState(() => _lines.add(_Line())),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add another item'),
      ),
    ];
  }

  Widget _lineCard(int i) {
    final l = _lines[i];
    final hint = _receiptHint(l);
    final limit = double.tryParse('${_cat(l.categoryId)?['limitPerLine'] ?? ''}');
    final over = limit != null && (double.tryParse(l.amount.text.trim()) ?? 0) > limit;
    return SectionCard(
      key: ObjectKey(l),
      number: i + 2,
      title: 'Item ${i + 1}',
      trailing: _lines.length > 1
          ? IconButton(
              tooltip: 'Remove',
              icon: Icon(Icons.delete_outline_rounded, color: AppColors.error),
              onPressed: () => setState(() => _lines.removeAt(i).dispose()),
            )
          : null,
      children: [
        FittedDropdown(
          child: DropdownButtonFormField<String>(
            initialValue: l.categoryId,
            isExpanded: true,
            decoration: fieldDecoration('Category'),
            items: [for (final c in _cats) DropdownMenuItem(value: '${c['id']}', child: Text('${c['name']}', overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() => l.categoryId = v),
          ),
        ),
        InkWell(
          borderRadius: BorderRadius.circular(AppUi.rInput),
          onTap: () async {
            final now = DateTime.now();
            final d = await showDatePicker(context: context, initialDate: l.date, firstDate: DateTime(now.year - 1), lastDate: now);
            if (d != null) setState(() => l.date = d);
          },
          child: InputDecorator(
            decoration: fieldDecoration('Date', suffix: const Icon(Icons.calendar_month_rounded)),
            child: Text(DateFormat('EEE, dd MMM yyyy').format(l.date)),
          ),
        ),
        TextField(controller: l.description, maxLength: 300, decoration: fieldDecoration('Description', hint: 'e.g. Fuel to client site')),
        TextField(
          controller: l.amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [amountInput(_cur)],   // v10.5: the currency's decimals
          decoration: fieldDecoration('Amount ($_cur)',
              helper: over ? 'Above the company limit of ${money(limit, _cur)} for this category — HR will review it.' : null),
          onChanged: (_) => setState(() {}),
        ),
        if (l.receipt == null)
          Row(children: [
            OutlinedButton.icon(
              onPressed: () async {
                final d = await pickDocument(context);
                if (d != null) {
                  if (!mounted) return;   // v10.5: the screen may be closed by now
                  setState(() {
                    l.receipt = d;
                    l.receiptFileId = null;
                  });
                }
              },
              icon: const Icon(Icons.receipt_rounded),
              label: const Text('Attach receipt'),
            ),
            const SizedBox(width: 10),
            if (hint != null)
              Expanded(
                child: Text(hint,
                    style: AppUi.caption.copyWith(color: _receiptNeeded(l) ? AppColors.error : AppColors.textSecondary, fontWeight: FontWeight.w600)),
              ),
          ])
        else
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(l.receipt!.isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded, color: AppColors.tealLight),
            title: Text(l.receipt!.name, overflow: TextOverflow.ellipsis),
            subtitle: Text(l.receipt!.sizeText),
            trailing: IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: () => setState(() {
                l.receipt = null;
                l.receiptFileId = null;
              }),
            ),
          ),
      ],
    );
  }
}
