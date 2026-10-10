// ══════════════════════════════════════════════════════════════════════════════
// request_summary_widget.dart — combined Leave + Loan + Expense summary
//
// Mobile API stage 2 (D-87): the lists of GET /leave, /loans and /expenses (only the areas the
// company's plan has). v10.10 (test run 1, R5): the counts come from the rows by state
// (RequestCounts), so Total = Pending + Approved + Rejected (+ withdrawn, said under the tiles)
// and approved / rejected loans and expenses count too; the server summaries of loans and
// expenses give amounts only, and the hub used to count leave alone for Approved / Rejected.
// ══════════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../ui/app_ui.dart';
import '../requests_common.dart';

class RequestSummaryWidget extends StatelessWidget {
  final RequestCounts? counts;
  final bool loading;

  const RequestSummaryWidget({super.key, this.counts, this.loading = false});

  @override
  Widget build(BuildContext context) {
    final c = counts;
    final note = loading || c == null ? null : requestTotalsNote(c);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: loading || c == null
          ? const StatStrip(items: [
              StatItem('–', 'Total'),
              StatItem('–', 'Pending'),
              StatItem('–', 'Approved'),
              StatItem('–', 'Rejected'),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              StatStrip(items: [
                StatItem('${c.total}', 'Total'),
                StatItem('${c.pending}', 'Pending', color: c.pending > 0 ? AppColors.warning : null),
                StatItem('${c.approved}', 'Approved', color: AppColors.success),
                StatItem('${c.rejected}', 'Rejected', color: c.rejected > 0 ? AppColors.error : null),
              ]),
              if (note != null) ...[
                const SizedBox(height: 8),
                RequestTotalsNote(note),
              ],
            ]),
    );
  }
}
