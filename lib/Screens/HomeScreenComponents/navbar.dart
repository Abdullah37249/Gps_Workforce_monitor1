import 'dart:async';
import '../../Services/wf_my_photo.dart';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../../ViewModels/location_tracker_bulk_viewmodel.dart'; // adjust path if needed
// ← [ADD]

import '../attendance_sync_dialog_screen.dart';
import '../notifications_inbox_screen.dart' show NotificationBell;
import '../sync_status_card_screen.dart' show SyncController;
import 'package:intl/intl.dart';
import '../../Database/util.dart' show emp_id, emp_job;
import '../../ui/app_ui.dart';
import '../../AppColors.dart';
import '../../Services/wf_today.dart';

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

  /// Home screen only: compact header with the employee's avatar (presentation only).
  final bool homeStyle;
  static const double homeBannerHeight = 168;

  const Navbar({
    super.key,
    this.userName = '',
    this.userInitials = '',
    this.lastSync,
    this.scaffoldKey,
    this.title,
    this.eyebrow,
    this.subtitle,
    this.homeStyle = false,
  });

  @override
  Size get preferredSize => Size.fromHeight(homeStyle ? homeBannerHeight : AppUi.bannerHeight);

  @override
  State<Navbar> createState() => _NavbarState();
}

class _NavbarState extends State<Navbar> {
  static Widget _initialsDisc(String initials) => Container(
        alignment: Alignment.center,
        decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF0A5F4D)),
        child: Text(
          initials,
          style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: 0.5),
        ),
      );

  // ── Brand colours ────────────────────────────────────────────────────────

  // ── Sync loading state ───────────────────────────────────────────────────
  bool _isSyncing = false;

  // v10.10: the sync pill's dot is amber while the phone has no connection (it was always green)
  bool _online = true;
  StreamSubscription<List<ConnectivityResult>>? _netSub;

  @override
  void initState() {
    super.initState();
    unawaited(WfMyPhoto.load());
    _netSub = Connectivity().onConnectivityChanged.listen((r) {
      final on = r.any((x) => x != ConnectivityResult.none);
      if (mounted && on != _online) setState(() => _online = on);
    });
    Connectivity().checkConnectivity().then((r) {
      final on = r.any((x) => x != ConnectivityResult.none);
      if (mounted && on != _online) setState(() => _online = on);
    });
    WfNetMonitor.view.addListener(_onNet);   // v10.12 (P1 network): the honest state wins when known
  }

  void _onNet() { if (mounted) setState(() {}); }

  @override
  void dispose() {
    _netSub?.cancel();
    WfNetMonitor.view.removeListener(_onNet);
    super.dispose();
  }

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

  @override
  Widget build(BuildContext context) {
    final String first = widget.userName.trim().isEmpty ? 'there' : widget.userName.trim().split(' ').first;
    final String id = emp_id.isNotEmpty ? emp_id : '';
    final String job = emp_job.isNotEmpty ? emp_job : '';
    final String sub = [id, job].where((e) => e.isNotEmpty).join(' · ');

    if (widget.homeStyle) {
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: _homeHeader(context, first, sub),
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: AppBanner(
        // UI (15 Oct): company day, not the phone date.
        eyebrow: widget.eyebrow ?? DateFormat('EEEE, dd MMMM').format(WfToday.lastCompanyToday ?? DateTime.now()),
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
        // Bell (D-87: decisions on leave / loan / expense requests) + sync pill
        action: _actions(),
      ),
    );
  }

  // ── Shared action slot: notification bell + sync pill ─────────────────────
  Widget _actions() {
    return Row(mainAxisSize: MainAxisSize.min, children: [
        const NotificationBell(),
        const SizedBox(width: 8),
        Flexible(child: Obx(() {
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
              // Infinix offline test (30 Oct): the open sync sheet said "Syncing…" in Airplane mode —
              // offline, the pill keeps saying so
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 8, height: 8,
                  decoration: BoxDecoration(
                    color: !netOnline(_online) ? const Color(0xFFFBBF24) : (_isSyncing ? const Color(0xFF93C5FD) : const Color(0xFF6EE7B7)),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                // owner (17 Oct): shrinks on a narrow phone — never "Verified 6:31 …"
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      !netOnline(_online) ? netOfflineLabel() : (_isSyncing ? 'Syncing…' : (lv.isEmpty ? 'Sync now' : 'Verified $lv')),
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _isSyncing && netOnline(_online)
                    ? const SizedBox(
                        width: 14, height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation<Color>(Colors.white)),
                      )
                    : const Icon(Icons.sync_rounded, color: Colors.white, size: 15),
              ]),
            ),
          );
        })),
        ]);
  }

  // ── Home header (presentation only) ───────────────────────────────────────
  // Same brand gradient and ring motif as the clock card; compact so the clock
  // card stays the hero of the page.
  Widget _homeHeader(BuildContext context, String first, String sub) {
    final top = MediaQuery.of(context).padding.top;
    final String initials = widget.userInitials.trim().isEmpty ? '?' : widget.userInitials.trim().toUpperCase();
    return Container(
      width: double.infinity,
      height: Navbar.homeBannerHeight + top,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0B6B57), Color(0xFF0A5F4D), Color(0xFF083C32)],
          stops: [0.0, 0.5, 1.0],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: AppColors.bannerEnd.withOpacity(0.45),
            blurRadius: 26,
            spreadRadius: -18,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        child: Stack(
          children: [
            // soft mint glow — top right (same as the clock card)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(1.0, -1.0),
                    radius: 1.1,
                    colors: [AppColors.bannerGlow.withOpacity(0.30), AppColors.bannerGlow.withOpacity(0.0)],
                    stops: const [0.0, 0.6],
                  ),
                ),
              ),
            ),
            const Positioned(right: -30, top: -40, child: IgnorePointer(child: CustomPaint(size: Size(220, 200), painter: _HomeRingsPainter()))),
            Padding(
              padding: EdgeInsets.fromLTRB(18, top + 10, 18, 26),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 44,
                    child: Row(children: [
                      BannerIconButton(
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
                      const SizedBox(width: 8),
                      Expanded(child: Align(alignment: Alignment.centerRight, child: _actions())),
                    ]),
                  ),
                  // v10.10 (run 1, G5): a gap under the buttons, and with a larger text size the
                  // avatar row scales down to fit the fixed-height header (same as AppBanner)
                  // instead of overflowing into the menu / bell row.
                  const SizedBox(height: 8),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, c) => Align(
                        alignment: Alignment.bottomLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.bottomLeft,
                          child: SizedBox(
                            width: c.maxWidth,
                            child: Row(
                              children: [
                                // Avatar — initials on a mint ring
                                Container(
                                  width: 50,
                                  height: 50,
                                  padding: const EdgeInsets.all(2),
                                  decoration: const BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: LinearGradient(colors: [Color(0xFF8FE3C6), Color(0xFF3DAF93)]),
                                  ),
                                  // owner 16 Oct: the employee's photo from the server, initials without one
                                  child: ValueListenableBuilder<Uint8List?>(
                                    valueListenable: WfMyPhoto.photo,
                                    builder: (_, img, __) => img != null
                                        ? ClipOval(child: Image.memory(img, width: 46, height: 46, fit: BoxFit.cover,
                                            gaplessPlayback: true,
                                            errorBuilder: (_, __, ___) => _initialsDisc(initials)))
                                        : _initialsDisc(initials),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '$_greeting · ${DateFormat('EEE dd MMM').format(DateTime.now())}'.toUpperCase(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.2, color: AppColors.bannerEyebrow),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        first,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800, letterSpacing: -0.3, height: 1.1, color: Colors.white),
                                      ),
                                      if (sub.isNotEmpty) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          sub,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 12.5, color: Colors.white.withOpacity(0.75)),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeRingsPainter extends CustomPainter {
  const _HomeRingsPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = Colors.white.withOpacity(0.07);
    final c = Offset(size.width - 30, 40);
    for (final r in const [50.0, 90.0, 130.0, 170.0]) {
      canvas.drawCircle(c, r, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
