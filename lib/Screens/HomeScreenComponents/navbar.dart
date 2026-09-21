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

// ── StatefulWidget so we can show loading spinner on the button ──────────────
class Navbar extends StatefulWidget implements PreferredSizeWidget {
  final String userName;
  final String userInitials;
  final String? lastSync;
  final GlobalKey<ScaffoldState>? scaffoldKey;

  const Navbar({
    super.key,
    this.userName = 'Ahmed Khan',
    this.userInitials = 'AK',
    this.lastSync,
    this.scaffoldKey,
  });

  @override
  Size get preferredSize => const Size.fromHeight(80);

  @override
  State<Navbar> createState() => _NavbarState();
}

class _NavbarState extends State<Navbar> {
  // ── Brand colours ────────────────────────────────────────────────────────
  static const Color _tealLight = Color(0xFF3DAF93);
  static const Color _tealDark  = Color(0xFF1A6E59);
  static const Color _greenDot  = Color(0xFF4ADE80);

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
          backgroundColor: const Color(0xFF10B981),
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
    final topPad = MediaQuery.of(context).padding.top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Container(
        height: widget.preferredSize.height + topPad,
        padding: EdgeInsets.only(
          top: topPad + 8,
          left: 16,
          right: 16,
          bottom: 8,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [_tealLight, _tealDark],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x331A6E59),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // ── LEFT: Avatar ───────────────────────────────────────────────
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.18),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withOpacity(0.40),
                  width: 1.5,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                widget.userInitials,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.5,
                ),
              ),
            ),

            const SizedBox(width: 12),

            // ── CENTER: Greeting + Name + Sync status ──────────────────────
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    _greeting,
                    style: const TextStyle(
                      color: Color(0xCCFFFFFF),
                      fontSize: 11,
                      fontWeight: FontWeight.w400,
                      letterSpacing: 0.2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.userName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.1,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: _greenDot,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Color(0x554ADE80),
                              blurRadius: 4,
                              spreadRadius: 1,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        // Same source as the Sync Status card (SyncController)
                        // so both always show identical times.
                        child: Obx(() {
                          final ok = Get.isRegistered<SyncController>();
                          final lv = ok ? SyncController.to.lastVerifiedAt.value : '';
                          final txt = lv.isEmpty ? 'Verified: Sync now' : 'Verified: $lv';
                          return Text(
                            txt,
                            style: const TextStyle(
                              color: Color(0xCCFFFFFF),
                              fontSize: 10,
                              fontWeight: FontWeight.w400,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          );
                        }),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(width: 8),

            // ── RIGHT: Drawer + Sync buttons ───────────────────────────────
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Drawer Menu Button
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    splashColor: Colors.white.withOpacity(0.15),
                    highlightColor: Colors.white.withOpacity(0.08),
                    onTap: () {
                      if (widget.scaffoldKey != null) {
                        widget.scaffoldKey!.currentState?.openDrawer();
                      } else {
                        Scaffold.of(context).openDrawer();
                      }
                    },
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.white.withOpacity(0.20),
                          width: 1,
                        ),
                      ),
                      child: const Icon(
                        Icons.menu_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),
                ),

                const SizedBox(width: 8),

                // Sync Button — spinner while syncing, icon when idle
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    splashColor: Colors.white.withOpacity(0.15),
                    highlightColor: Colors.white.withOpacity(0.08),
                    onTap: _onSyncTap,
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.white.withOpacity(0.25),
                          width: 1,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: _isSyncing
                          ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation<Color>(
                              Colors.white),
                        ),
                      )
                          : const Icon(
                        Icons.sync_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}