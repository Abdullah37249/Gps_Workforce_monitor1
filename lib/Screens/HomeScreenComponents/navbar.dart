import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../../ViewModels/attendance_view_model.dart';           // adjust path if needed
import '../../ViewModels/attendance_out_view_model.dart';       // adjust path if needed
import '../../ViewModels/location_tracker_bulk_viewmodel.dart'; // adjust path if needed
import '../../Database/db_helper.dart';                         // ← [ADD]
import '../../Services/sync_report_service.dart';               // ← [ADD]

import '../attendance_sync_dialog_screen.dart';
import '../sync_status_card_screen.dart' show SyncController;
import 'package:intl/intl.dart';
import '../../Database/util.dart' show emp_id, emp_job;
import '../../ui/app_ui.dart';

// ── StatefulWidget so we can show loading spinner on the button ──────────────
class Navbar extends StatefulWidget implements PreferredSizeWidget {
  final String userName;
  final String userInitials;
  final String? lastSync;
  final GlobalKey<ScaffoldState>? scaffoldKey;

  /// Optional module content for the banner slots (presentation only).
  /// When [title] is null the Home greeting is shown.
  final String? title;
  final String? eyebrow;
  final String? subtitle;

  const Navbar({
    super.key,
    this.userName = 'Ahmed Khan',
    this.userInitials = 'AK',
    this.lastSync,
    this.scaffoldKey,
    this.title,
    this.eyebrow,
    this.subtitle,
  });

  @override
  Size get preferredSize => const Size.fromHeight(AppUi.bannerHeight);

  @override
  State<Navbar> createState() => _NavbarState();
}

class _NavbarState extends State<Navbar> {
  // ── Brand colours ────────────────────────────────────────────────────────

  // ── Sync loading state ───────────────────────────────────────────────────
  bool _isSyncing = false;

  // ── Greeting based on time ───────────────────────────────────────────────
  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good Morning';
    if (h < 17) return 'Good Afternoon';
    return 'Good Evening';
  }

  // ── Sync tap → open the Attendance Sync dialog ───────────────────────────
  // Previously: a raw Socket.connect('1.1.1.1', 80) gate (blocked/slow on many
  // carriers → button looked dead), then a silent sync with no per-record
  // feedback. Now the dialog owns the online check, the record list, the live
  // progress and the result message. GPS bulk queue is drained alongside.
  Future<void> _onSyncTap() async {
    if (_isSyncing) return; // double-tap guard
    setState(() => _isSyncing = true);

    // GPS points: background drain (its own internal guard + online check).
    unawaited(LocationBulkTracker.instance.syncPendingRecords());

    try {
      // The dialog's verify() posts the 'Manual' sync report itself with the
      // verified time shown in-app (no second report from here).
      if (mounted) await AttendanceSyncDialog.show(context);
    } catch (e) {
      debugPrint('❌ [Navbar] Sync dialog error: $e');
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  // Legacy silent sync (no longer wired to the button; kept for reference).
  Future<void> _onSyncTapLegacy() async {
    if (_isSyncing) return; // double-tap guard
    setState(() => _isSyncing = true);

    // ── Step 1: Real internet check via Socket ────────────────────────────
    bool isOnline = false;
    try {
      final Socket socket = await Socket.connect(
        '1.1.1.1',
        80,
        timeout: const Duration(seconds: 3),
      );
      socket.destroy();
      isOnline = true;
    } catch (_) {
      isOnline = false;
    }

    if (!isOnline) {
      setState(() => _isSyncing = false);
      Get.showSnackbar(
        GetSnackBar(
          message: 'No internet — sync not possible',
          duration: const Duration(seconds: 3),
          backgroundColor: Colors.orange.shade700,
          icon: const Icon(Icons.wifi_off_rounded, color: Colors.white),
          borderRadius: 10,
          margin: const EdgeInsets.all(12),
        ),
      );
      debugPrint('🌐 [Navbar] Sync skipped — no internet');
      return;
    }

    // ── [ADD] Snapshot BEFORE sync ────────────────────────────────────────
    final syncSnapshot = await SyncReportService.captureSnapshot();

    // ── Step 2: Real sync ─────────────────────────────────────────────────
    bool success = false;
    int gpsSynced = 0;
    try {
      if (Get.isRegistered<AttendanceViewModel>()) {
        await Get.find<AttendanceViewModel>().syncUnposted();
      }
      if (Get.isRegistered<AttendanceOutViewModel>()) {
        await Get.find<AttendanceOutViewModel>().syncUnposted();
      }
      gpsSynced = await LocationBulkTracker.instance.syncPendingRecords();
      success = true;
      debugPrint('✅ [Navbar] Sync done | GPS: $gpsSynced');
    } catch (e) {
      success = false;
      debugPrint('❌ [Navbar] Sync error: $e');
    }

    setState(() => _isSyncing = false);

    // ── [ADD] Post sync report (only on success) ──────────────────────────
    if (success) {
      unawaited(SyncReportService.postReport(
        syncType: 'Manual',
        beforeCounts: syncSnapshot,
      ));
    }

    // ── Step 3: Show result ONLY after actual POST ────────────────────────
    if (success) {
      final String msg = gpsSynced > 0
          ? 'All data synced ($gpsSynced GPS records)'
          : 'All data synced successfully';
      Get.showSnackbar(
        GetSnackBar(
          message: msg,
          duration: const Duration(seconds: 3),
          backgroundColor: const Color(0xFF1F9D78),
          icon: const Icon(Icons.check_circle_outline_rounded, color: Colors.white),
          borderRadius: 10,
          margin: const EdgeInsets.all(12),
        ),
      );
    } else {
      Get.showSnackbar(
        GetSnackBar(
          message: 'Sync failed — please try again',
          duration: const Duration(seconds: 3),
          backgroundColor: Colors.red.shade700,
          icon: const Icon(Icons.error_outline_rounded, color: Colors.white),
          borderRadius: 10,
          margin: const EdgeInsets.all(12),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final String first = widget.userName.trim().isEmpty ? 'there' : widget.userName.trim().split(' ').first;
    final String id = emp_id.isNotEmpty ? emp_id : '';
    final String job = emp_job.isNotEmpty ? emp_job : '';
    final String sub = [id, job].where((e) => e.isNotEmpty).join(' · ');

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: AppBanner(
        eyebrow: widget.eyebrow ?? DateFormat('EEEE, d MMMM').format(DateTime.now()),
        title: widget.title ?? '$_greeting, $first',
        subtitle: widget.subtitle ?? sub,
        leading: BannerIconButton(
          icon: Icons.menu_rounded,
          tooltip: 'Open menu',
          onTap: () {
            if (widget.scaffoldKey != null) {
              widget.scaffoldKey!.currentState?.openDrawer();
            } else {
              Scaffold.of(context).openDrawer();
            }
          },
        ),
        // Sync pill — same source as the Sync Status card (SyncController)
        action: Obx(() {
          final ok = Get.isRegistered<SyncController>();
          final lv = ok ? SyncController.to.lastVerifiedAt.value : '';
          return GestureDetector(
            onTap: _onSyncTap,
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.10),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white.withOpacity(0.16)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 8, height: 8,
                  decoration: BoxDecoration(
                    color: _isSyncing ? const Color(0xFF93C5FD) : const Color(0xFF6EE7B7),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _isSyncing ? 'Syncing…' : (lv.isEmpty ? 'Sync now' : 'Verified $lv'),
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 8),
                _isSyncing
                    ? const SizedBox(
                        width: 14, height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation<Color>(Colors.white)),
                      )
                    : const Icon(Icons.sync_rounded, color: Colors.white, size: 15),
              ]),
            ),
          );
        }),
      ),
    );
  }
}