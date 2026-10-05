// ══════════════════════════════════════════════════════════════════════════════
// request_summary_widget.dart — combined Leave + Loan + Expense summary
//
// Mobile API stage 2 (D-87): the counts come from the server summaries of
// GET /leave, /loans and /expenses (only the areas the company's plan has):
//   Pending  = leave.pending  + loans.pending  + expenses.pending
//   Approved = leave.approved + loans approved + expenses approved
//   Rejected = leave.rejected + loans rejected + expenses rejected
//   Total    = every request
// (Replaces the old ORDS leave/loan lists.)
// ══════════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../ui/app_ui.dart';

class RequestSummaryWidget extends StatelessWidget {
  final Map<String, dynamic>? leave;
  final Map<String, dynamic>? loans;
  final Map<String, dynamic>? expenses;
  final bool loading;

  const RequestSummaryWidget({super.key, this.leave, this.loans, this.expenses, this.loading = false});

  static int _n(Map<String, dynamic>? m, String k) => (m?[k] as num?)?.toInt() ?? 0;

  /// Loans and expenses give amounts; the counts are derived from the totals.
  int get _pending => _n(leave, 'pending') + _n(loans, 'pending') + _n(expenses, 'pending');
  int get _total => _n(leave, 'total') + _n(loans, 'total') + _n(expenses, 'total');
  int get _approved => _n(leave, 'approved');
  int get _rejected => _n(leave, 'rejected');

  @override
  Widget build(BuildContext context) {
    final none = leave == null && loans == null && expenses == null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: loading || none
          ? const StatStrip(items: [
              StatItem('–', 'Total'),
              StatItem('–', 'Pending'),
              StatItem('–', 'Approved'),
              StatItem('–', 'Rejected'),
            ])
          : StatStrip(items: [
              StatItem('$_total', 'Total'),
              StatItem('$_pending', 'Pending', color: _pending > 0 ? AppColors.warning : null),
              StatItem('$_approved', 'Approved', color: AppColors.success),
              StatItem('$_rejected', 'Rejected', color: _rejected > 0 ? AppColors.error : null),
            ]),
    );
  }
}
