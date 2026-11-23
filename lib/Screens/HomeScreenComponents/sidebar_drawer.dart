import 'dart:io';
import 'dart:async';

import 'package:package_info_plus/package_info_plus.dart';


import '../Timekeeper/tk_hub_screen.dart';
import '../my_month_screen.dart';
import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../AppColors.dart';
import '../../Services/biometric_service.dart';

import '../../ViewModels/login_view_model.dart';
import '../../ViewModels/attendance_view_model.dart';
import '../SalarySlipScreen.dart';
import '../SelfService/team_screen.dart';
import '../company_screen.dart';
import '../news_screen.dart' show NewsService;   // run 1 (C4): News & Policies opens the Company screen
import '../../Services/wf_api.dart';
import '../../Services/wf_menu_entitlement.dart';
import '../../constants.dart'; // v10.10 (audit L6): routeHome
import '../../Database/util.dart' show emp_job;

import '../side_drawer_screens/attendance_report.dart';
import '../my_timeline_screen.dart';
import '../live_location_screen.dart';
import '../side_drawer_screens/profile_view_screen.dart';
import '../Tasks/timesheet_screen.dart';
import '../../Services/wf_saved_login.dart';
import '../../Services/wf_wipe.dart';
import '../Tasks/task_notification_settings_screen.dart';
import '../Tasks/task_performance_screen.dart';
import '../Performance/my_reviews_screen.dart';
import '../SelfService/surveys_screen.dart';
import '../SelfService/change_password_screen.dart';
import '../FieldOps/field_ops_hub_screen.dart';
import '../Crm/crm_hub_screen.dart';
import '../HelpDesk/hd_hub_screen.dart';
import '../Fleet/fleet_hub_screen.dart';
import '../../Services/wf_helpdesk.dart';
import '../../Services/wf_modules.dart';
import '../../Services/wf_tasks.dart';

import '../../ui/app_toast.dart';
import '../settings_screen.dart';
import '../../ui/nav_guard.dart';
import '../../ui/owned_dialog.dart';
class AppDrawer extends StatefulWidget {
  const AppDrawer({super.key});

  @override
  State<AppDrawer> createState() => _AppDrawerState();
}

class _AppDrawerState extends State<AppDrawer>
    with SingleTickerProviderStateMixin {

  String _empName = '';
  String _empId   = '';
  String _empRole = '';

  // ── Biometric state ───────────────────────────────────────────────────────
  bool _biometricEnabled   = false;
  bool _biometricAvailable = false;
  bool _biometricToggling  = false;   // prevents double-taps

  /// Resolved once in [_loadUserData]; drives icon & label in the tile.
  BiometricModality _modality = BiometricModality.none;
  // ─────────────────────────────────────────────────────────────────────────

  late final AnimationController _ctrl;
  late final Animation<Offset>   _slideAnim;

  @override
  void initState() {
    super.initState();
    _loadUserData();
    // v7: menu entries follow the company's plan (/config features)
    () async {
      final p = await WfFeatures.on('payslip'), t = await WfFeatures.on('team'), a = await WfFeatures.on('announcements'), ts = await WfFeatures.on('timesheet'), tk = await WfFeatures.on('tasks');
      final fo = await WfFeatures.on('fieldOps');   // v10.0 (D-98)
      final fl = await WfFeatures.on('fleet');      // Fleet §29
      final trk = await WfFeatures.on('tracking');  // 24 Oct (owner): Live location
      // prod test (19 Oct): My reviews / Surveys hidden when the company is not entitled
      final rv = await WfMenuEntitlement.shown(WfMenuEntitlement.reviews);
      final sv = await WfMenuEntitlement.shown(WfMenuEntitlement.surveys);
      // Contract (15 Oct): CRM / Timekeeper from the same switches as the bottom bar (WfModules)
      await WfModules.refresh();
      final crm = WfModules.crmOn;
      final hd = await WfHelpDesk.enabled();          // v10.10 (D-109)
      final tkp = WfModules.timekeeperOn;
      if (mounted) setState(() { _fPayslip = p; _fTeam = t; _fAnnouncements = a; _fTimesheet = ts; _fTasks = tk; _fFieldOps = fo; _fCrm = crm; _fHelpDesk = hd; _fTimekeeper = tkp; _fFleet = fl; _fReviews = rv; _fSurveys = sv; _fTracking = trk; });
      if (a) unawaited(_loadNewsUnread());
    }();
    unawaited(_loadCollapsed());
    _ctrl = AnimationController(
      vsync:    this,
      duration: const Duration(milliseconds: 380),
    );
    _slideAnim = Tween<Offset>(
      begin: const Offset(-1, 0),
      end:   Offset.zero,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (!mounted) return;

    // Check hardware + persisted preference + modality
    final available = await BiometricService.isAvailable();
    final enabled   = await WfSavedLogin.biometricOn();   // v9.6: secure storage
    final modality  = await BiometricService.getPrimaryModality();

    if (mounted) {
      setState(() {
        _empName = prefs.getString('userName')    ?? 'Employee';
        _empId   = prefs.getString('userId')      ?? '--';
        // 17 Oct: the same job text as the Home header (emp_job); 'designation' was empty on most phones
        _empRole = emp_job.isNotEmpty ? emp_job : (prefs.getString('designation') ?? '');

        _biometricAvailable = available;
        _biometricEnabled   = enabled;
        _modality           = modality;
      });
    }
  }

  // ── Adaptive icon & label helpers ─────────────────────────────────────────

  /// Icon for the security tile — face for Face ID devices, fingerprint
  /// for everything else.
  IconData get _biometricIcon {
    if (Platform.isIOS && _modality == BiometricModality.face) return Icons.face_rounded;   // 22 Oct (iPhone)
    switch (_modality) {
      case BiometricModality.face:
      case BiometricModality.fingerprint:
      case BiometricModality.none:
        return Icons.fingerprint_rounded;
    }
  }

  /// "Face ID Login" or "Fingerprint Login"
  String get _biometricTileTitle {
    if (Platform.isIOS && _modality == BiometricModality.face) return 'Face ID login';   // 22 Oct (iPhone)
    if (Platform.isIOS && _modality == BiometricModality.fingerprint) return 'Touch ID login';   // build 99
    switch (_modality) {
      case BiometricModality.face:
      case BiometricModality.fingerprint:
      case BiometricModality.none:
        return 'Fingerprint login';
    }
  }

  // ── Menu groups ───────────────────────────────────────────────────────────
  bool _fTracking = false, _fPayslip = false, _fTeam = false, _fAnnouncements = false, _fTimesheet = false, _fTasks = false, _fFieldOps = false, _fCrm = false, _fHelpDesk = false, _fTimekeeper = false, _fFleet = false;
  bool _fReviews = false, _fSurveys = false;   // prod test (19 Oct)   // v9: Task notifications; v10.10: Timekeeper

  /// 17 Oct (owner's design): unread news + policies ("2 new"); the offline copy counts too.
  int _newsUnread = 0;

  Future<void> _loadNewsUnread() async {
    var n = 0;
    for (final kind in const ['news', 'policy']) {
      try {
        n += (await NewsService.fetchKind(kind)).items.where((i) => !i.read).length;
      } catch (_) {}
    }
    if (mounted) setState(() => _newsUnread = n);
  }

  /// 17 Oct (owner's design): each group folds; the folded ones are remembered on this phone.
  static const String _kCollapsed = 'wf_drawer_collapsed';
  Set<String> _collapsed = {};

  Future<void> _loadCollapsed() async {
    try {
      final v = (await SharedPreferences.getInstance()).getStringList(_kCollapsed);
      if (v != null && mounted) setState(() => _collapsed = v.toSet());
    } catch (_) {}
  }

  void _toggleGroup(String key) {
    setState(() => _collapsed.contains(key) ? _collapsed.remove(key) : _collapsed.add(key));
    () async {
      try { await (await SharedPreferences.getInstance()).setStringList(_kCollapsed, _collapsed.toList()); } catch (_) {}
    }();
  }

  /// The menu, in the owner's groups (17 Oct). The company's switches still decide which items exist.
  List<_NavGroup> get _groups => [
    _NavGroup('me', 'Me', [
      // v10.10 (audit L6): back to the existing Home route (the drawer is closed before onTap)
      const _NavItem(icon: Icons.home_outlined, label: 'Home', onTap: _backToHome),
      _NavItem(icon: Icons.person_outline_rounded, label: 'Profile', onTap: () => NavGuard.to(() => const EmployeeProfileScreen())),
      _NavItem(icon: Icons.event_available_outlined, label: 'Attendance', onTap: () => NavGuard.to(() => const AttendanceReportScreen())),
      if (_fPayslip)
        _NavItem(icon: Icons.receipt_long_outlined, label: 'Salary slip', onTap: () => NavGuard.to(() => const SalarySlipScreen())),
    ]),
    _NavGroup('work', 'My work', [
      // §18.12 / §18.15 (16 Oct): the server's month and the month's warnings
      _NavItem(icon: Icons.calendar_month_outlined, label: 'My month', onTap: () => NavGuard.to(() => const MyMonthScreen())),
      // Audit (15 Oct): the employee's own day
      _NavItem(icon: Icons.timeline_rounded, label: 'My timeline', onTap: () => NavGuard.to(() => const MyTimelineScreen())),
      if (_fTracking)
        _NavItem(icon: Icons.location_on_outlined, label: 'Live location', onTap: () => NavGuard.to(() => const LiveLocationScreen())),
      if (_fTimesheet)
        _NavItem(icon: Icons.schedule_outlined, label: 'My timesheet', onTap: () => NavGuard.to(() => const TimesheetScreen())),
      if (_fTasks)
        _NavItem(icon: Icons.notifications_none_rounded, label: 'Task notifications',
            count: WfTasks.unreadTaskNotifications,   // 17 Oct (owner's design): heartbeat unreadTaskNotifications
            onTap: () {
              // 26 Oct (stale-data audit): seen — the badge clears now (the next heartbeat sets the server's count)
              WfTasks.unreadTaskNotifications.value = 0;
              NavGuard.to(() => const TaskNotificationSettingsScreen());
            }),
      if (_fTeam)
        _NavItem(icon: Icons.groups_outlined, label: 'My team', onTap: () => NavGuard.to(() => const TeamScreen())),
    ]),
    _NavGroup('field', 'Field and support', [
      // ONE entry per module; its screens open as cards inside it (v10.0 D-98, Fleet §29, D-104, D-117, D-109)
      if (_fFieldOps)
        _NavItem(icon: Icons.storefront_outlined, label: 'Field operations', onTap: () => NavGuard.to(() => const FieldOpsHubScreen())),
      if (_fFleet)
        _NavItem(icon: Icons.local_shipping_outlined, label: 'Fleet', onTap: () => NavGuard.to(() => const FleetHubScreen())),
      if (_fCrm)
        _NavItem(icon: Icons.handshake_outlined, label: 'CRM', onTap: () => NavGuard.to(() => const CrmHubScreen())),
      if (_fTimekeeper)
        _NavItem(icon: Icons.timer_outlined, label: 'Timekeeper', onTap: () => NavGuard.to(() => const TkHubScreen())),
      if (_fHelpDesk)
        _NavItem(icon: Icons.support_agent_outlined, label: 'Help desk', onTap: () => NavGuard.to(() => const HdHubScreen())),
    ]),
    _NavGroup('performance', 'Performance', [
      if (_fTasks)
        _NavItem(icon: Icons.insights_outlined, label: 'My performance', onTap: () => NavGuard.to(() => const TaskPerformanceScreen())),
      // prod test (19 Oct): hidden when /config says off or after a 403 FEATURE_NOT_ENTITLED
      if (_fReviews)
        _NavItem(icon: Icons.rate_review_outlined, label: 'My reviews', onTap: () => NavGuard.to(() => const MyReviewsScreen())),
    ]),
    _NavGroup('company', 'Company', [
      if (_fAnnouncements)
        // Run 1 (C4): the same screen as More > Company (News / Policy / Help)
        _NavItem(icon: Icons.campaign_outlined, label: 'News and policies',
            pill: _newsUnread > 0 ? '$_newsUnread new' : null,
            onTap: () => NavGuard.to(() => CompanyScreen(currentIndex: 5, onNavTap: (_) => _backToHome()))),
      // prod test (19 Oct): hidden when /config says off or after a 403 FEATURE_NOT_ENTITLED
      if (_fSurveys)
        _NavItem(icon: Icons.poll_outlined, label: 'Surveys', onTap: () => NavGuard.to(() => const SurveysScreen())),
    ]),
    _NavGroup('account', 'Account', [
      // Run 1 (G7): Settings first in its group
      _NavItem(icon: Icons.settings_outlined, label: 'Settings', onTap: () => NavGuard.to(() => const SettingsScreen())),
      _NavItem(icon: Icons.lock_reset_outlined, label: 'Change password', onTap: () => NavGuard.to(() => const ChangePasswordScreen())),
    ], biometric: _biometricAvailable),
  ];

  @override
  Widget build(BuildContext context) {
    final groups = [for (final g in _groups) if (g.items.isNotEmpty || g.biometric) g];
    return SlideTransition(
      position: _slideAnim,
      child: Drawer(
        width: 304,
        backgroundColor: AppColors.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(topRight: Radius.circular(28), bottomRight: Radius.circular(28)),
        ),
        clipBehavior: Clip.antiAlias,
        // 17 Oct (owner's design): dark-green header, light grouped list (follows dark mode)
        child: Column(
          children: [
            _buildHeader(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                physics: const BouncingScrollPhysics(),
                children: [
                  for (final g in groups) ...[
                    _buildSectionHeader(g),
                    if (!_collapsed.contains(g.key)) ...[
                      for (final item in g.items) _buildNavTile(item),
                      if (g.biometric) _buildBiometricTile(),
                    ],
                  ],
                  // Run 1 (G7): Logout stays the last row of the list (pinned under it, it hid
                  // items on short screens)
                  const SizedBox(height: 10),
                  _buildFooter(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Back to the existing Home route (v10.10 audit L6: not a fresh HomeScreen).
  static void _backToHome() => Get.until(isHomeOrFirst);

  /// Phase 0 (17 Oct audit): closes the menu itself. Get.back() only hid a visible toast, so the
  /// menu stayed open under the screen it opened.
  void _closeDrawer() {
    if (mounted) Navigator.of(context).pop();
  }

  /// Pure: the route Home-bound navigation stops at (Home, or the first route when Home is not
  /// in the stack — never further).
  static bool isHomeOrFirst(Route<dynamic> r) => r.isFirst || r.settings.name == routeHome;

  // ── Header ────────────────────────────────────────────────────────────────
  // Same look as the home header: brand gradient, ring motif, initials on a mint ring.
  // Same initials as the Home header: first letters of two words, or the first two letters.
  static String _initialsOf(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length >= 2) return (parts[0][0] + parts[1][0]).toUpperCase();
    final w = parts[0];
    return (w.length >= 2 ? w.substring(0, 2) : w).toUpperCase();
  }

  Widget _buildHeader() {
    final top = MediaQuery.of(context).padding.top;
    final name = _empName.isNotEmpty ? _empName : 'Employee';
    final sub = [if (_empId.isNotEmpty) _empId, if (_empRole.isNotEmpty) _empRole].join(' · ');
    final hasAvm = Get.isRegistered<AttendanceViewModel>();
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _closeDrawer();
        _backToHome();   // run 1 (G10)
        NavGuard.to(() => const EmployeeProfileScreen());
      },
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(22, top + 22, 18, 20),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [AppColors.bannerStart, Color(0xFF084A3D)],
          ),
          borderRadius: BorderRadius.only(bottomRight: Radius.circular(28)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Container(
                width: 60, height: 60,
                alignment: Alignment.center,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFFE3F4EE)),
                child: Text(_initialsOf(name),
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: 0.5, color: AppColors.bannerStart)),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.3, color: Colors.white)),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(sub,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: Colors.white.withOpacity(0.78))),
                  ],
                ]),
              ),
            ]),
            if (hasAvm) ...[
              const SizedBox(height: 14),
              Obx(() {
                final on = Get.find<AttendanceViewModel>().isClockedIn.value;
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                  decoration: BoxDecoration(
                    color: on ? const Color(0xFF6EE7B7).withOpacity(0.18) : Colors.white.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 7, height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: on ? const Color(0xFF6EE7B7) : Colors.white.withOpacity(0.55),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(on ? 'On duty' : 'Off duty',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                            color: on ? const Color(0xFF6EE7B7) : Colors.white.withOpacity(0.85))),
                  ]),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }

  // ── Group header: title, item count, fold ────────────────────────────────
  Widget _buildSectionHeader(_NavGroup g) {
    final folded = _collapsed.contains(g.key);
    final count = g.items.length + (g.biometric ? 1 : 0);
    return Semantics(
      button: true,
      label: '${g.title}, $count items, ${folded ? 'folded' : 'open'}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _toggleGroup(g.key),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 16, 6, 8),
          child: Row(children: [
            Text(g.title.toUpperCase(),
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 1.2, color: AppColors.textMuted)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(color: AppColors.tealDarkLt, borderRadius: BorderRadius.circular(999)),
              child: Text('$count', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.tealLight)),
            ),
            const Spacer(),
            Icon(folded ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 20, color: AppColors.textMuted),
          ]),
        ),
      ),
    );
  }

  // ── Nav tile ──────────────────────────────────────────────────────────────
  /// The row of the screen the menu was opened on (Home) is highlighted.
  bool _isCurrent(_NavItem item) {
    if (item.label != 'Home') return false;
    final r = ModalRoute.of(context);
    return r == null || isHomeOrFirst(r);
  }

  Widget _pill(String text, {bool strong = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: AppColors.tealDarkLt, borderRadius: BorderRadius.circular(999)),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: strong ? FontWeight.w800 : FontWeight.w700, color: AppColors.tealLight)),
      );

  Widget _buildNavTile(_NavItem item) {
    final current = _isCurrent(item);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: current ? AppColors.tealDarkLt : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            _closeDrawer();
            // Run 1 (G10): a menu screen opens over Home, also when the menu was opened on a tab
            if (item.label != 'Home') _backToHome();
            item.onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(children: [
              Icon(item.icon, size: 21, color: AppColors.tealLight),
              const SizedBox(width: 16),
              Expanded(
                child: Text(item.label,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500,
                        color: current ? AppColors.tealLight : AppColors.textPrimary)),
              ),
              if (item.pill != null) _pill(item.pill!),
              if (item.count != null)
                Obx(() {
                  final n = item.count!.value;
                  if (n <= 0) return const SizedBox.shrink();
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(color: AppColors.errorBg, borderRadius: BorderRadius.circular(999)),
                    child: Text(n > 99 ? '99+' : '$n',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.error)),
                  );
                }),
            ]),
          ),
        ),
      ),
    );
  }

  // ── Biometric toggle tile ─────────────────────────────────────────────────
  //  The icon and label adapt automatically:
  //    • Face ID devices  → face_unlock_rounded icon + "Face ID Login"
  //    • Fingerprint devices → fingerprint_rounded icon + "Fingerprint Login"

  Widget _buildBiometricTile() {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _biometricToggling ? null : _handleBiometricToggle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(children: [
            Icon(_biometricIcon, size: 21, color: AppColors.tealLight),
            const SizedBox(width: 16),
            Expanded(
              child: Text(_biometricTileTitle,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: AppColors.textPrimary)),
            ),
            if (_biometricToggling)
              SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.tealLight))
            else if (_biometricEnabled)
              _pill('On', strong: true)
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(color: AppColors.neutralBg, borderRadius: BorderRadius.circular(999)),
                child: Text('Off', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textMuted)),
              ),
          ]),
        ),
      ),
    );
  }

  /// Handles the tap/toggle on the biometric tile.
  Future<void> _handleBiometricToggle() async {
    if (_biometricToggling) return;

    final loginVM = Get.find<LoginViewModel>();

    if (_biometricEnabled) {
      // ── Turning OFF: just confirm then disable ───────────────────────────
      setState(() => _biometricToggling = true);
      try {
        final confirmed = await _showConfirmDisableDialog();
        if (confirmed) {
          await loginVM.disableBiometricLogin();
          if (mounted) {
            setState(() {
              _biometricEnabled = false;
              _modality         = BiometricModality.none;
            });
          }
          _showResultSnackbar(
            title:   'Biometric sign-in turned off',
            message: 'You will need to sign in with your password next time.',
            isError: false,
          );
        }
      } finally {
        if (mounted) setState(() => _biometricToggling = false);
      }
    } else {
      // ── Turning ON: first ask the user which method they prefer ──────────
      // Do NOT set _biometricToggling here — the sheet handles its own spinner
      final chosen = await _showBiometricChoiceSheet();
      if (chosen == null) return; // user dismissed without choosing

      if (!mounted) return;   // v10.5: the screen may be closed by now
      setState(() => _biometricToggling = true);
      try {
        final error = await loginVM.enableBiometricLogin(chosenModality: chosen);

        if (error.isEmpty) {
          if (mounted) {
            setState(() {
              _biometricEnabled = true;
              _modality         = chosen;
            });
          }
          _showResultSnackbar(
            title:   '${loginVM.biometricLabel} Enabled',
            message: 'You can now sign in with ${loginVM.biometricLabel}.',
            isError: false,
          );
        } else {
          _showResultSnackbar(
            title:   'Setup failed',
            message: error,
            isError: true,
          );
        }
      } finally {
        if (mounted) setState(() => _biometricToggling = false);
      }
    }
  }

  /// Shows a bottom sheet that lets the user pick Face Scan or Fingerprint.
  /// Returns the chosen [BiometricModality], or null if dismissed.
  Future<BiometricModality?> _showBiometricChoiceSheet() async {
    // Build 99 (iPhone test 23 Nov): the phone's own method — it always offered "Fingerprint", on a
    // Face ID iPhone too. Read now: turning sign-in off resets [_modality] to none.
    final opt = BiometricService.signInOption(ios: Platform.isIOS, device: await BiometricService.getPrimaryModality());
    if (!mounted) return null;

    return await showModalBottomSheet<BiometricModality>(
      context: context,
      isScrollControlled: true,
      builder: (_) => Padding(
        // Drag handle, colour and top corners come from the app's bottom-sheet theme.
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Title
            Text(
              'Choose sign-in method',
              style: TextStyle(
                fontSize:   18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color:      AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Select how you want to sign in next time',
              style: TextStyle(
                fontSize: 13,
                color:    AppColors.textSecondary.withOpacity(0.75),
              ),
            ),
            const SizedBox(height: 24),

            // The phone's own option: Face ID / Touch ID on an iPhone, fingerprint on Android
            _buildChoiceOption(
              icon:     opt.face ? Icons.face_rounded : Icons.fingerprint_rounded,
              title:    opt.title,
              subtitle: opt.subtitle,
              onTap:    () => Navigator.of(context).pop(opt.modality),
            ),

            const SizedBox(height: 16),

            // Cancel
            SizedBox(
              width: double.infinity,
              child: AppButton(
                label: 'Cancel',
                kind: AppButtonKind.secondary,
                height: 52,
                onPressed: () => Navigator.of(context).pop(null),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A single tappable option card inside the choice bottom sheet.
  Widget _buildChoiceOption({
    required IconData icon,
    required String   title,
    required String   subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            border:       Border.all(color: AppColors.divider, width: 1.3),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              // Icon container
              Container(
                width: 48, height: 48,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [AppColors.tealLight, AppColors.tealLight],
                    begin:  Alignment.topLeft,
                    end:    Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: Colors.white, size: 26),
              ),
              const SizedBox(width: 16),

              // Text
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                          fontSize:   15,
                          fontWeight: FontWeight.w700,
                          color:      AppColors.textPrimary,
                        )),
                    const SizedBox(height: 3),
                    Text(subtitle,
                        style: TextStyle(
                          fontSize: 12.5,
                          color:    AppColors.textSecondary.withOpacity(0.7),
                        )),
                  ],
                ),
              ),

              Icon(Icons.arrow_forward_ios_rounded,
                  size: 16, color: AppColors.cyanMid),
            ],
          ),
        ),
      ),
    );
  }

  /// Confirmation dialog before disabling biometric.
  Future<bool> _showConfirmDisableDialog() async {
    bool confirmed = false;
    await Get.defaultDialog(
      title: 'Disable $_biometricTileTitle',
      titleStyle: TextStyle(
          fontWeight: FontWeight.w800,
          color:      AppColors.textPrimary,
          fontSize:   18),
      titlePadding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
      middleText: 'Are you sure you want to disable ${_biometricTileTitle.toLowerCase()}?\n'
          'You will need your password to sign in next time.',
      middleTextStyle: TextStyle(
          color: AppColors.textSecondary, fontSize: 13.5, height: 1.5),
      textCancel:       'Cancel',
      textConfirm:      'Disable',
      confirmTextColor: Colors.white,
      cancelTextColor:  AppColors.textPrimary,
      buttonColor:      AppColors.error,
      radius: 28,
      onConfirm: () {
        confirmed = true;
        popTop();   // Phase 0: Get.back() only hid a visible toast (the dialog stayed)
      },
    );
    return confirmed;
  }

  void _showResultSnackbar({
    required String title,
    required String message,
    required bool isError,
  }) {
    AppToast.closeCurrent();
    AppToast.getSnackbar(
      title,
      message,
      backgroundColor: isError ? AppColors.error : AppColors.primary,
      colorText:       Colors.white,
      snackPosition:   SnackPosition.TOP,
      duration:        const Duration(seconds: 4),
      margin:          const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      borderRadius:    12,
      icon: Icon(
        isError
            ? Icons.error_outline_rounded
            : Icons.check_circle_outline_rounded,
        color: Colors.white,
        size:  24,
      ),
    );
  }

  // ── Footer ────────────────────────────────────────────────────────────────
  Widget _buildFooter() {
    return Padding(
      padding: EdgeInsets.only(bottom: 6 + MediaQuery.of(context).padding.bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(height: 1, color: AppColors.divider, margin: const EdgeInsets.only(bottom: 6)),
        Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _confirmLogout,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              child: Row(children: [
                Icon(Icons.logout_rounded, size: 21, color: AppColors.error),
                const SizedBox(width: 16),
                Expanded(
                  child: Text('Logout', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.error)),
                ),
                // v10.5: the real version of this app
                FutureBuilder<PackageInfo>(
                  future: PackageInfo.fromPlatform(),
                  builder: (_, snap) => Text(snap.hasData ? 'v${snap.data!.version}' : '',
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  // ── Logout dialog ─────────────────────────────────────────────────────────
  void _confirmLogout() {
    // Get the AttendanceViewModel to check if user is clocked in
    final attendanceViewModel = Get.find<AttendanceViewModel>();

    // Check if user is currently clocked in
    if (attendanceViewModel.isClockedIn.value) {
      // Show error message if user is clocked in
      AppToast.getSnackbar(
        'Can’t sign out yet',
        'Please clock out before logging out',
        backgroundColor: AppColors.error,
        colorText: Colors.white,
        snackPosition: SnackPosition.TOP,
        duration: const Duration(seconds: 4),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        borderRadius: 12,
        icon: const Icon(
          Icons.error_outline_rounded,
          color: Colors.white,
          size: 24,
        ),
      );
      return;
    }

    if (Get.isDialogOpen ?? false) return;   // v10.10: a double tap stacked two dialogs
    Get.defaultDialog(
      title: 'Logout',
      titleStyle: TextStyle(
          fontWeight: FontWeight.w800, color: AppColors.textPrimary, fontSize: 18),
      titlePadding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
      middleText: 'You’ll need your password or biometrics to sign in again.',
      middleTextStyle: TextStyle(color: AppColors.textSecondary, fontSize: 13.5, height: 1.45),
      textCancel:       'Cancel',
      textConfirm:      'Logout',
      confirmTextColor: Colors.white,
      cancelTextColor:  AppColors.textPrimary,
      buttonColor:      AppColors.error,
      radius: 28,
      onConfirm: () async {
        // Phone test 23 Nov: this question stayed open behind the sign-out's own dialogs ("Not
        // everything is sent", progress) and was on screen again after "Sign out anyway" — it closes
        // first now (a second tap was already ignored, WfWipe runs once).
        popTop();
        // v9.3 (§19.8): end the session on the server, then delete everything of the
        // employee on this phone (WfWipe — the same as a forced sign-out).
        await WfWipe.signOutAndWipe(tellServer: true);
      },
    );
  }
}

// ── Data models ───────────────────────────────────────────────────────────────
class _NavGroup {
  final String key, title;
  final List<_NavItem> items;
  /// The Account group ends with the fingerprint login row (when the phone has the hardware).
  final bool biometric;
  const _NavGroup(this.key, this.title, this.items, {this.biometric = false});
}

class _NavItem {
  final IconData     icon;
  final String       label;
  final VoidCallback onTap;
  /// A small note on the right ("2 new").
  final String?      pill;
  /// A live unread count on the right (red pill; hidden at 0).
  final RxInt?       count;
  const _NavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.pill,
    this.count,
  });
}
