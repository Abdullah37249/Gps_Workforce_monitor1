// ══════════════════════════════════════════════════════════════════════════════
// request_summary_widget.dart  —  Combined Leave + Loan Summary
//
// Leave aur Loan counts jod ke ek hi row mein dikhata hai:
//   Pending  = leave.pending  + loan.pending
//   Approved = leave.approved + loan.approved
//   Rejected = leave.rejected + loan.rejected
//   Total    = leave.total    + loan.total
// ══════════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
import 'package:get/get.dart';

import '../../AppColors.dart';
import '../leave_report_get_screen.dart';
import '../loan_history_screen.dart';


class RequestSummaryWidget extends StatelessWidget {
  final String empName;
  final LeaveHistoryViewModel leaveVm;
  final List<LoanRecord> loanRecords;
  final bool loanLoading;

  const RequestSummaryWidget({
    super.key,
    required this.empName,
    required this.leaveVm,
    required this.loanRecords,
    this.loanLoading = false,
  });

  // ── Combined counts (leave + loan jod) ──────────────────────────────────
  int _combined(LeaveHistoryViewModel vm, String status) {
    final leaveCnt = vm.leaves
        .where((l) => l.status.trim().toLowerCase() == status)
        .length;
    final loanCnt = loanRecords
        .where((r) => r.status.trim().toLowerCase() == status)
        .length;
    return leaveCnt + loanCnt;
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Obx(() {
        final isLoading =
            (leaveVm.isLoading.value && leaveVm.leaves.isEmpty) ||
                (loanLoading && loanRecords.isEmpty);
        if (isLoading) {
          return const StatStrip(items: [
            StatItem('–', 'Pending'),
            StatItem('–', 'Approved'),
            StatItem('–', 'Rejected'),
            StatItem('–', 'This month'),
          ]);
        }
        final pending  = _combined(leaveVm, 'pending');
        final approved = _combined(leaveVm, 'approved');
        final rejected = _combined(leaveVm, 'rejected');
        final total    = leaveVm.totalLeaves + loanRecords.length;
        return StatStrip(items: [
          StatItem('$pending', 'Pending', color: pending > 0 ? const Color(0xFF8A4204) : null),
          StatItem('$approved', 'Approved', color: AppColors.success),
          StatItem('$rejected', 'Rejected', color: rejected > 0 ? const Color(0xFF9C1717) : null),
          StatItem('$total', 'This month'),
        ]);
      }),
    );
  }

}

// ─────────────────────────────────────────────────────────────────────────────
// _StatBox — single count box
// ─────────────────────────────────────────────────────────────────────────────
