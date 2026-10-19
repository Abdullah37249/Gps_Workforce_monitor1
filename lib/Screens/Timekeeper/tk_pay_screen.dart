// ═══════════════════════════════════════════════════════════════════════════
// tk_pay_screen.dart — Wager pay (Timekeeper review part 2, 16 Oct)
//   GET /timekeeper/pay, grouped by pay run. An unpaid line has "Cash handed over": the date
//   (today by default) and an optional receipt photo, then POST /timekeeper/pay/:lineId/handed-over.
//   Online only (money). 409 ALREADY_PAID / NOT_APPROVED / NOTHING_TO_PAY: plain words, list reread.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_field_ops.dart';
import '../../Services/wf_timekeeper.dart';
import '../../ui/app_toast.dart';
import '../../ui/app_ui.dart';
import '../../ui/owned_dialog.dart';
import '../FieldOps/fo_widgets.dart';
import '../SelfService/self_service_ui.dart';
import '../../Services/wf_errors.dart';

class TkPayScreen extends StatefulWidget {
  const TkPayScreen({super.key});
  @override
  State<TkPayScreen> createState() => _TkPayScreenState();
}

class _TkPayScreenState extends State<TkPayScreen> {
  List<Map<String, dynamic>>? _lines;
  Object? _error;
  String? _busyLine;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final l = await WfTimekeeper.pay();
      if (mounted) setState(() { _lines = l; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _handOver(Map<String, dynamic> line) async {
    if (_busyLine != null) return;
    // Phase 1 (17 Oct audit): busy BEFORE the confirm (a money record) — a second tap opens no
    // second confirm and sends no second hand-over; released in the finally below.
    setState(() => _busyLine = '${line['line_id']}');
    try {
      var paidOn = DateTime.now();
      final photo = <FoPhoto>[];
      // Phase 1 (17 Oct audit): not closed by an outside tap; each button closes its OWN route.
      final go = await showDialog<bool>(context: context, barrierDismissible: false, builder: (ctx) => StatefulBuilder(builder: (ctx, set) => AlertDialog(
        title: const Text('Cash handed over?'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${line['full_name'] ?? ''} · ${line['currency'] ?? ''} ${line['net'] ?? ''}', style: AppUi.body),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            icon: const Icon(Icons.event_rounded),
            label: Text('Paid on ${foDay(paidOn)}'),
            onPressed: () async {
              final now = DateTime.now();
              final d = await showDatePicker(context: ctx, initialDate: paidOn, firstDate: now.subtract(const Duration(days: 60)), lastDate: now);
              if (d != null) set(() => paidOn = d);
            },
          ),
          const SizedBox(height: 10),
          Text('Receipt photo (optional)', style: AppUi.caption),
          FoPhotoStrip(photos: photo, max: 1, label: 'Receipt', onChanged: () => set(() {})),
        ])),
        actions: [
          AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 44, onPressed: () => closeOwnRoute(ctx, false)),
          AppButton(label: 'Handed over', kind: AppButtonKind.primary, height: 44, onPressed: () => closeOwnRoute(ctx, true)),
        ],
      )));
      if (go != true || !mounted) return;
      try {
        final r = await WfTimekeeper.handedOver('${line['line_id']}', paidOn, photo: photo.firstOrNull);
        AppToast.show(r['runPaid'] == true ? 'Handed over · the whole run is paid'
            : 'Handed over${r['left'] == null ? '' : ' · ${r['left']} left in this run'}', tone: ToastTone.success);
      } on WfApiError catch (e) {
        if (mounted) showError(context, WfApiError(e.status, e.code, WfTimekeeper.payErrorWords(e.code, WfErrors.text(e))));
      } catch (e) {
        if (mounted) showError(context, e);
      }
      // Phase 1 (17 Oct audit): reread before the button comes back, so a stale "unpaid" line is not tapped again
      await _load();
    } finally {
      if (mounted) setState(() => _busyLine = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final runs = WfTimekeeper.payByRun(_lines ?? const []);
    return BannerScaffold(
      banner: selfBanner(context, eyebrow: 'TIMEKEEPER', title: 'Wager pay', subtitle: 'Cash handed over'),
      onRefresh: () async { await WfFieldOps.syncQueue(); await _load(); },
      children: [
        if (_lines == null && _error == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        // Owner (17 Oct): never an error — nothing saved yet: AppNoDataYet
        if (_lines == null && _error != null)
          AppNoDataYet(what: 'the pay lines', onRefresh: _load),
        if (_lines != null && runs.isEmpty)
          const AppEmptyState(icon: Icons.payments_outlined, title: 'Nothing to pay', message: 'Approved pay for your wagers shows here.'),
        for (final (run, lines) in runs)
          SectionCard(
            title: '${run['run_code'] ?? 'Pay run'} · ${niceDate(run['period_from'])} – ${niceDate(run['period_to'])}',
            trailing: '${run['run_status'] ?? ''}'.isEmpty ? null : stateChip('${run['run_status']}'),
            children: [for (final l in lines) _line(l)],
          ),
        const SizedBox(height: 48),
      ],
    );
  }

  Widget _line(Map<String, dynamic> l) {
    final unpaid = WfTimekeeper.payUnpaid(l);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      // round 5: the button sits under the details (it was clipped beside them on narrow phones)
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${l['full_name'] ?? ''}', style: AppUi.body.copyWith(fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
          Text([l['code'], '${l['currency'] ?? ''} ${l['net'] ?? ''}'.trim()].where((e) => e != null && '$e'.isNotEmpty).join(' · '), style: AppUi.caption),
          if (!unpaid)
            Text(['Paid ${niceDate(l['paid_on'])}', l['method'], if (l['paid_by'] != null) 'by ${l['paid_by']}']
                .where((e) => e != null && '$e'.isNotEmpty).join(' · '), style: AppUi.caption.copyWith(color: AppColors.success)),
        ]),
        if (unpaid) ...[
          const SizedBox(height: 8),
          AppButton(label: 'Cash handed over', icon: Icons.payments_outlined, height: 40, loading: _busyLine == '${l['line_id']}',
              onPressed: _busyLine != null ? null : () => _handOver(l)),
        ],
      ]),
    );
  }
}
