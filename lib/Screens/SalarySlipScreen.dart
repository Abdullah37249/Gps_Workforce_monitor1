// ═══════════════════════════════════════════════════════════════════════════
// SalarySlipScreen.dart — my payslips (v7, owner 2026-09-30)
//
// From OUR server (replaces the old salaryslip/get on the Oracle server and
// SalarySlipViewModel / SalarySlip model):
//   • GET /mobile/payslips            — locked / paid payroll months
//   • GET /mobile/payslips/:runId     — earnings, deductions, days
//   • GET /mobile/payslips/:runId/pdf — the same payslip as the portal prints
// Shown only when /config features.payslip is true (company plan).
// ═══════════════════════════════════════════════════════════════════════════
import '../Services/wf_refresh.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import '../ui/secure_screen.dart';   // owner (19 Oct, MASVS): no screenshots here
import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';

import '../ui/app_toast.dart';
import '../AppColors.dart';
import '../Services/wf_api.dart';
import '../Services/wf_tasks.dart';
import '../ui/app_ui.dart';
import '../ui/online_gate.dart';
import 'SelfService/self_service_ui.dart';

/// Owner (17 Oct): a load that fails with nothing on screen is never an error — a passing problem
/// (offline, timeout, server down) shows [AppNoDataYet]; a refusal (not in the plan, not found) is said neutrally.
Widget _loadProblem(Object e, String what, VoidCallback retry) => e is WfApiError && !isPassingProblem(e)
    ? AppEmptyState(icon: Icons.info_outline_rounded, title: 'Not available', message: errorText(e), actionLabel: 'Refresh', actionIcon: Icons.refresh_rounded, onAction: retry)
    : AppNoDataYet(what: what, onRefresh: retry);

/// owner (19 Oct, MASVS): the payslip PDF's temp name. The month comes from the server, so it is
/// reduced to a plain file name (WfTasks.safeFileName) — always "payslip-….pdf" in the temp folder.
String payslipPdfName(Object? month) => 'payslip-${WfTasks.safeFileName(month, fallback: 'month')}.pdf';

/// Pure: a temp file this screen wrote (deleted again by [purgePayslipPdfs]).
bool isPayslipPdfName(String name) => name.startsWith('payslip-') && name.endsWith('.pdf');

/// owner (19 Oct, MASVS): the decrypted payslip is not left in the temp folder. OpenFile returns
/// before the viewer closes, so old copies go when a payslip screen opens or closes, not at once.
Future<void> purgePayslipPdfs([Directory? dir]) async {
  try {
    final d = dir ?? await getTemporaryDirectory();
    if (!await d.exists()) return;
    await for (final e in d.list()) {
      if (e is File && isPayslipPdfName(e.uri.pathSegments.last)) {
        try { await e.delete(); } catch (_) {}
      }
    }
  } catch (_) {}
}

class SalarySlipScreen extends StatefulWidget {
  const SalarySlipScreen({super.key});

  @override
  State<SalarySlipScreen> createState() => _SalarySlipScreenState();
}

class _SalarySlipScreenState extends State<SalarySlipScreen> with WfRefreshOnChange<SalarySlipScreen>, SecureScreenMixin<SalarySlipScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'payslip'};
  @override
  void onServerChange() => _load();

  bool _loading = true;
  Object? _error;
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    purgePayslipPdfs();   // owner (19 Oct, MASVS): no payslip PDF left from last time
    _load();
  }

  @override
  void dispose() {
    purgePayslipPdfs();   // owner (19 Oct, MASVS): leaving payslips — the viewed PDF goes
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final j = await WfSelf.payslips();
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() {
        _items = [for (final i in (j['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map)];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() { _error = e; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return BannerScaffold(
      showOfflineBanner: true, // UI (15 Oct): connectivity bar under the banner
      banner: selfBanner(context, eyebrow: 'Payroll', title: 'My payslips', subtitle: 'Salary of each month after payroll is final'),
      onRefresh: _load,
      children: [
        if (_loading)
          const AppLoadingList()
        // Owner (17 Oct): never an error — saved copy or AppNoDataYet; rows on screen stay on a failed refresh
        else if (_error != null && _items.isEmpty)
          _loadProblem(_error!, 'your payslips', _load)
        else if (_items.isEmpty)
          const AppCard(child: AppEmptyState(icon: Icons.receipt_long_rounded, title: 'No payslips yet', message: 'Your payslip shows here once the month\'s payroll is final.'))
        else
          for (final p in _items)
            AppCard(
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SalarySlipDetailScreen(runId: '${p['runId']}', month: '${p['month']}'))),
              child: Row(children: [
                DateBlock(date: '${p['month']}-01', fallbackIcon: Icons.receipt_long_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(niceMonth(p['month']) + (p['runType'] == 'final_pay' ? ' · final pay' : ''), style: AppUi.title),
                    Text('Gross ${money(p['gross'], p['currency'])} · Deductions ${money(p['deductions'], p['currency'])}', style: AppUi.caption),
                  ]),
                ),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(money(p['net'], p['currency']), style: AppUi.mono.copyWith(fontSize: 15, fontWeight: FontWeight.w700)),
                  StatusChip(label: p['status'] == 'paid' ? 'Paid' : 'Final', tone: p['status'] == 'paid' ? ChipTone.success : ChipTone.info),
                ]),
              ]),
            ),
      ],
    );
  }
}

class SalarySlipDetailScreen extends StatefulWidget {
  final String runId;
  final String month;
  const SalarySlipDetailScreen({super.key, required this.runId, required this.month});

  @override
  State<SalarySlipDetailScreen> createState() => _SalarySlipDetailScreenState();
}

class _SalarySlipDetailScreenState extends State<SalarySlipDetailScreen> with WfRefreshOnChange<SalarySlipDetailScreen>, SecureScreenMixin<SalarySlipDetailScreen> {
  // Owner (17 Oct): reloads by itself when HR changes this (push / heartbeat / refresh)
  @override
  Set<String> get refreshTopics => const {'payslip'};
  @override
  void onServerChange() => _load();

  Map<String, dynamic>? _p;
  Object? _error;
  bool _pdfBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    purgePayslipPdfs();   // owner (19 Oct, MASVS): back from the viewer and leaving — PDF deleted
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await WfSelf.payslip(widget.runId);
      if (mounted) setState(() { _p = p; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _pdf() async {
    // v10.12 (P1 feedback): busy guard + online-only gate + "Downloading…" popup.
    if (!await OnlineGate.begin(context, _pdfBusy, (v) => setState(() => _pdfBusy = v))) return;
    try {
      if (!mounted) return;
      final (bytes, _) = await WfWait.run(context, () => WfSelf.payslipPdf(widget.runId), what: WfWait.downloading);
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/${payslipPdfName(widget.month)}');   // owner (19 Oct, MASVS): safe name
      await f.writeAsBytes(bytes);
      // Audit (15 Oct): say so when the phone has no app that opens PDFs
      final res = await OpenFile.open(f.path);
      if (res.type != ResultType.done && mounted) {
        AppToast.show(
            res.type == ResultType.noAppToOpen
                ? 'No app on this phone can open PDF files. Install a PDF viewer and try again.'
                : 'Could not open the payslip on this phone. Please try again.',
            tone: ToastTone.error);
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    final cur = p?['currency'];
    final lines = [for (final l in (p?['lines'] as List? ?? const [])) Map<String, dynamic>.from(l as Map)];
    final earnings = lines.where((l) => l['kind'] == 'earning').toList();
    final deductions = lines.where((l) => l['kind'] == 'deduction').toList();
    final days = Map<String, dynamic>.from(p?['days'] as Map? ?? const {});
    return BannerScaffold(
      showOfflineBanner: true, // UI (15 Oct): connectivity bar under the banner
      banner: AppBanner(
        eyebrow: 'Payslip',
        title: niceMonth(widget.month),
        subtitle: p == null ? null : 'Net pay ${money(p['net'], cur)}',
        leading: const BannerBackButton(),
      ),
      bottomBar: AppBottomBar(child: AppButton(label: 'Download PDF', icon: Icons.picture_as_pdf_rounded, loading: _pdfBusy, onPressed: _pdfBusy ? null : _pdf)),
      onRefresh: _load,
      // Owner (17 Oct): never an error — saved copy or AppNoDataYet; a shown payslip stays on a failed refresh
      children: _error != null && p == null
          ? [_loadProblem(_error!, 'this payslip', _load)]
          : p == null
              ? const [AppLoadingList(count: 2)]
              : [
                  StatStrip(items: [
                    StatItem(money(p['gross'], cur), 'Gross'),
                    StatItem(money(p['deductions'], cur), 'Deductions', color: AppColors.error),
                    StatItem(money(p['net'], cur), 'Net pay', color: AppColors.success),
                  ]),
                  SectionCard(title: 'Earnings', children: [for (final l in earnings) _line(l, cur)]),
                  SectionCard(title: 'Deductions', children: deductions.isEmpty ? [Text('None', style: AppUi.caption)] : [for (final l in deductions) _line(l, cur)]),
                  if (days.isNotEmpty)
                    SectionCard(title: 'Days', children: [
                      InfoRow('Days in the month', '${days['basis'] ?? '–'}'),
                      InfoRow('Paid days', '${days['paid'] ?? '–'}'),
                      if ((days['unpaid'] ?? 0) != 0) InfoRow('Unpaid days', '${days['unpaid']}'),
                      if ((days['paidLeave'] ?? 0) != 0) InfoRow('Paid leave', '${days['paidLeave']}'),
                      if ((days['absent'] ?? 0) != 0) InfoRow('Absent', '${days['absent']}', color: AppColors.error),
                    ]),
                ],
    );
  }

  Widget _line(Map<String, dynamic> l, dynamic cur) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: Text('${l['label']}${l['quantity'] != null ? ' (${l['quantity']})' : ''}', style: AppUi.body.copyWith(fontSize: 13.5))),
          Text(money(l['amount'], cur), style: AppUi.mono.copyWith(fontSize: 13.5)),
        ]),
      );
}
