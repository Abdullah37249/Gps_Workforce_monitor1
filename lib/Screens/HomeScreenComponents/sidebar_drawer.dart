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
import '../company_screen.dart';   // run 1 (C4): News & Policies opens the Company screen
import '../../Services/wf_api.dart';
import '../../constants.dart'; // v10.10 (audit L6): routeHome

import '../side_drawer_screens/attendance_report.dart';
import '../my_timeline_screen.dart';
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
      // Contract (15 Oct): CRM / Timekeeper from the same switches as the bottom bar (WfModules)
      await WfModules.refresh();
      final crm = WfModules.crmOn;
      final hd = await WfHelpDesk.enabled();          // v10.10 (D-109)
      final tkp = WfModules.timekeeperOn;
      if (mounted) setState(() { _fPayslip = p; _fTeam = t; _fAnnouncements = a; _fTimesheet = ts; _fTasks = tk; _fFieldOps = fo; _fCrm = crm; _fHelpDesk = hd; _fTimekeeper = tkp; _fFleet = fl; });
    }();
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
        _empRole = prefs.getString('designation') ?? '';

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
    switch (_modality) {
      case BiometricModality.face:
      case BiometricModality.fingerprint:
      case BiometricModality.none:
        return Icons.fingerprint_rounded;
    }
  }

  /// "Face ID Login" or "Fingerprint Login"
  String get _biometricTileTitle {
    switch (_modality) {
      case BiometricModality.face:
      case BiometricModality.fingerprint:
      case BiometricModality.none:
        return 'Fingerprint Login';
    }
  }

  // ── Nav sections ──────────────────────────────────────────────────────────
  bool _fPayslip = false, _fTeam = false, _fAnnouncements = false, _fTimesheet = false, _fTasks = false, _fFieldOps = false, _fCrm = false, _fHelpDesk = false, _fTimekeeper = false, _fFleet = false;   // v9: Task notifications; v10.10: Timekeeper

  List<_NavSection> get _sections => [
    _NavSection(header: 'MAIN', items: [
      const _NavItem(
        icon:  Icons.home_rounded,
        label: 'Home',
        // v10.10 (audit L6): return to the existing Home route instead of
        // stacking a fresh HomeScreen (which re-ran its Get.put calls).
        // The drawer itself is already closed (_closeDrawer) before onTap.
        onTap: _backToHome,
      ),
      _NavItem(
        icon:  Icons.person_rounded,
        label: 'Profile',
        onTap: () => NavGuard.to(() => const EmployeeProfileScreen()),
      ),
      _NavItem(
        icon:  Icons.access_time_rounded,
        label: 'Attendance',
        onTap: () => NavGuard.to(() => const AttendanceReportScreen()),
      ),
      // §18.12 / §18.15 (16 Oct): the server's month and the month's warnings
      _NavItem(
        icon:  Icons.calendar_month_rounded,
        label: 'My month',
        onTap: () => NavGuard.to(() => const MyMonthScreen()),
      ),
      // Audit (15 Oct): the employee's own day, next to Attendance
      _NavItem(
        icon:  Icons.timeline_rounded,
        label: 'My timeline',
        onTap: () => NavGuard.to(() => const MyTimelineScreen()),
      ),
      // v10.0 (D-98): ONE entry for the whole module; its screens open as cards inside it
      if (_fFieldOps)
        _NavItem(
          icon:  Icons.storefront_rounded,
          label: 'Field Operations',
          onTap: () => NavGuard.to(() => const FieldOpsHubScreen()),
        ),
      // Fleet §29: ONE entry for Fleet; vehicle check-out / check-in, fuel, defects, trips open inside it
      if (_fFleet)
        _NavItem(
          icon:  Icons.local_shipping_rounded,
          label: 'Fleet',
          onTap: () => NavGuard.to(() => const FleetHubScreen()),
        ),
      // v10.8 (D-104): ONE entry for CRM; leads, pipeline, activities, visits and contacts open inside it
      if (_fCrm)
        _NavItem(
          icon:  Icons.handshake_rounded,
          label: 'CRM',
          onTap: () => NavGuard.to(() => const CrmHubScreen()),
        ),
      // v10.10 (D-109): ONE entry for Help Desk; tickets, queue and customers open inside it
      if (_fHelpDesk)
        _NavItem(
          icon:  Icons.support_agent_rounded,
          label: 'Help Desk',
          onTap: () => NavGuard.to(() => const HdHubScreen()),
        ),
      // v10.10 (D-117, §27): ONE entry for Timekeeper; crew, marks, wagers open inside it
      if (_fTimekeeper)
        _NavItem(
          icon:  Icons.groups_rounded,
          label: 'Timekeeper',
          onTap: () => NavGuard.to(() => const TkHubScreen()),
        ),
      if (_fPayslip)
        _NavItem(
          icon:  Icons.payment,
          label: 'Salary Slip',
          onTap: () => NavGuard.to(() => const SalarySlipScreen()),
        ),
      if (_fTeam)
        _NavItem(
          icon:  Icons.groups_rounded,
          label: 'My Team',
          onTap: () => NavGuard.to(() => const TeamScreen()),
        ),
      _NavItem(
        icon:  Icons.lock_reset_rounded,
        label: 'Change Password',
        onTap: () => NavGuard.to(() => const ChangePasswordScreen()),
      ),
      if (_fTasks)
        _NavItem(
          icon:  Icons.insights_rounded,
          label: 'My Performance',
          onTap: () => NavGuard.to(() => const TaskPerformanceScreen()),
        ),
      // Self-review (16 Oct): always listed; a company without the feature sees "Not available"
      // on the screen (403 FEATURE_NOT_ENTITLED) rather than a missing entry
      _NavItem(
        icon:  Icons.rate_review_rounded,
        label: 'My reviews',
        onTap: () => NavGuard.to(() => const MyReviewsScreen()),
      ),
      if (_fTasks)
        _NavItem(
          icon:  Icons.notifications_active_rounded,
          label: 'Task Notifications',
          onTap: () => NavGuard.to(() => const TaskNotificationSettingsScreen()),
        ),
      if (_fTimesheet)
        _NavItem(
          icon:  Icons.schedule_rounded,
          label: 'My Timesheet',
          onTap: () => NavGuard.to(() => const TimesheetScreen()),
        ),
      if (_fAnnouncements)
        _NavItem(
          icon:  Icons.campaign_rounded,
          label: 'News & Policies',
          // Run 1 (C4): the same screen as More > Company (News / Policy / Help); it was a second,
          // different-looking list of the same announcements.
          onTap: () => NavGuard.to(() => CompanyScreen(currentIndex: 5, onNavTap: (_) => _backToHome())),
        ),
      // Surveys (16 Oct): always listed; the screen says "Not available for your company" on 403
      _NavItem(
        icon:  Icons.poll_rounded,
        label: 'Surveys',
        onTap: () => NavGuard.to(() => const SurveysScreen()),
      ),
      _NavItem(
        icon:  Icons.settings_rounded,
        label: 'Settings',
        onTap: () => NavGuard.to(() => const SettingsScreen()),
      ),

    ]),
  ];

  // ─────────────────────────────────────────────────────────────────────────
  // Presentation-only grouping of the menu items (same items, same order inside a group).
  static const _groupOf = <String, String>{
    'Home': 'ME', 'Profile': 'ME', 'Attendance': 'ME', 'Salary Slip': 'ME',
    'Field Operations': 'WORK', 'Fleet': 'WORK', 'CRM': 'WORK', 'My Team': 'WORK', 'My Timesheet': 'WORK',
    'My Performance': 'WORK', 'My reviews': 'WORK', 'Task Notifications': 'WORK',
    'News & Policies': 'COMPANY', 'Surveys': 'COMPANY',
    'Change Password': 'ACCOUNT', 'Settings': 'ACCOUNT',
  };
  static const _groupOrder = ['ME', 'WORK', 'COMPANY', 'ACCOUNT'];
  static const _groupTitle = {'ME': 'Me', 'WORK': 'Work', 'COMPANY': 'Company', 'ACCOUNT': 'Account'};

  /// Run 1 (G7): Settings first in its group — on a short screen it was below the fold.
  static const _accountOrder = ['Settings', 'Change Password'];

  List<MapEntry<String, List<_NavItem>>> get _groups {
    final all = [for (final sec in _sections) ...sec.items];
    final map = <String, List<_NavItem>>{};
    for (final it in all) {
      map.putIfAbsent(_groupOf[it.label] ?? 'WORK', () => []).add(it);
    }
    map['ACCOUNT']?.sort((a, b) => _accountOrder.indexOf(a.label).compareTo(_accountOrder.indexOf(b.label)));
    return [for (final g in _groupOrder) if (map[g]?.isNotEmpty ?? false) MapEntry(g, map[g]!)];
  }

  @override
  Widget build(BuildContext context) {
    return SlideTransition(
      position: _slideAnim,
      child: Drawer(
        width: 300,
        backgroundColor: const Color(0xFF06332B),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            topRight:    Radius.circular(28),
            bottomRight: Radius.circular(28),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        // "Night panel": the same deep-green map look as the sign-in screens and the
        // clock card — identical in light and dark mode.
        child: Stack(
          children: [
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [AppColors.bannerStart, Color(0xFF084A3D), Color(0xFF06332B)],
                    stops: [0.0, 0.35, 1.0],
                  ),
                ),
              ),
            ),
            const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _PanelGridPainter()))),
            Column(
              children: [
                _buildHeader(),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    physics: const BouncingScrollPhysics(),
                    children: [
                      for (final g in _groups) ...[
                        _buildSectionHeader(_groupTitle[g.key] ?? g.key),
                        for (final item in g.value) _buildNavTile(item),
                      ],
                      // SECURITY section — only shown when biometric hw is available
                      if (_biometricAvailable) ...[
                        _buildSectionHeader('Security'),
                        _buildBiometricTile(),
                      ],
                      // Run 1 (G7): Logout is the last row of the list. Pinned under the list, it
                      // hid Change Password / News & Policies and pushed Settings and Fingerprint
                      // Login below the fold on short screens (Infinix, Tecno).
                      const SizedBox(height: 14),
                      _buildFooter(),
                    ],
                  ),
                ),
              ],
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
    final sub = [if (_empRole.isNotEmpty) _empRole, if (_empId.isNotEmpty) _empId].join(' · ');
    final hasAvm = Get.isRegistered<AttendanceViewModel>();
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _closeDrawer();
        _backToHome();   // run 1 (G10)
        NavGuard.to(() => const EmployeeProfileScreen());
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(22, top + 26, 18, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              // Avatar with a soft radar halo
              Container(
                width: 64, height: 64,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.bannerEyebrow.withOpacity(0.25)),
                ),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withOpacity(0.10),
                    border: Border.all(color: AppColors.bannerEyebrow, width: 1.6),
                  ),
                  child: Text(_initialsOf(name),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: 0.5, color: Colors.white)),
                ),
              ),
              const Spacer(),
              if (hasAvm)
                Obx(() {
                  final on = Get.find<AttendanceViewModel>().isClockedIn.value;
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: on ? const Color(0xFF6EE7B7).withOpacity(0.16) : Colors.white.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: on ? const Color(0xFF6EE7B7).withOpacity(0.45) : Colors.white.withOpacity(0.14)),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                        width: 6, height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: on ? const Color(0xFF6EE7B7) : Colors.white.withOpacity(0.5),
                          boxShadow: on ? [BoxShadow(color: const Color(0xFF6EE7B7).withOpacity(0.7), blurRadius: 6)] : null,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(on ? 'On duty' : 'Off duty',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.3,
                              color: on ? const Color(0xFF6EE7B7) : Colors.white.withOpacity(0.75))),
                    ]),
                  );
                }),
            ]),
            const SizedBox(height: 14),
            Text(name,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: Colors.white)),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 3),
              Row(children: [
                Flexible(
                  child: Text(sub,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: Colors.white.withOpacity(0.65))),
                ),
                const SizedBox(width: 4),
                Icon(Icons.arrow_forward_rounded, size: 14, color: AppColors.bannerEyebrow.withOpacity(0.9)),
              ]),
            ],
            const SizedBox(height: 16),
            Container(height: 1, color: Colors.white.withOpacity(0.08)),
          ],
        ),
      ),
    );
  }




  // ── Section label ─────────────────────────────────────────────────────────
  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
      child: Text(title.toUpperCase(),
          style: TextStyle(
            fontSize:      10.5,
            fontWeight:    FontWeight.w800,
            letterSpacing: 1.6,
            color:         AppColors.bannerEyebrow.withOpacity(0.75),
          )),
    );
  }

  // ── Nav tile ──────────────────────────────────────────────────────────────
  // One consistent outline icon per menu item (presentation only).
  static const _outlineIcon = <String, IconData>{
    'Home': Icons.home_outlined,
    'Profile': Icons.person_outline_rounded,
    'Attendance': Icons.event_available_outlined,
    'Salary Slip': Icons.receipt_long_outlined,
    'Field Operations': Icons.storefront_outlined,
    'Fleet': Icons.local_shipping_outlined,
    'CRM': Icons.handshake_outlined,
    'My Team': Icons.groups_outlined,
    'My Timesheet': Icons.schedule_outlined,
    'My Performance': Icons.insights_outlined,
    'My reviews': Icons.rate_review_outlined,
    'Task Notifications': Icons.notifications_none_rounded,
    'News & Policies': Icons.campaign_outlined,
    'Surveys': Icons.poll_outlined,
    'Change Password': Icons.lock_reset_outlined,
    'Settings': Icons.settings_outlined,
  };

  Widget _buildNavTile(_NavItem item) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius:   BorderRadius.circular(14),
        splashColor:    Colors.white.withOpacity(0.10),
        highlightColor: Colors.white.withOpacity(0.06),
        onTap: () {
          _closeDrawer();
          // Run 1 (G10): a menu screen opens over Home, also when the menu was opened on a tab
          // (Tasks, Breaks, Company …) — Back from it then lands on Home, not on that tab.
          if (item.label != 'Home') _backToHome();
          item.onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              Icon(_outlineIcon[item.label] ?? item.icon, size: 21, color: AppColors.bannerEyebrow),
              const SizedBox(width: 16),
              Expanded(
                child: Text(item.label,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Colors.white)),
              ),
            ],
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
    return Container(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(999)),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius:   BorderRadius.circular(16),
          splashColor:    Colors.white.withOpacity(0.10),
          highlightColor: Colors.white.withOpacity(0.06),
          onTap: _biometricToggling ? null : _handleBiometricToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(_biometricIcon, size: 21, color: AppColors.bannerEyebrow),
                const SizedBox(width: 16),

                // Label + subtitle
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        // ── Adaptive label ───────────────────────────────────
                        _biometricTileTitle,
                        style: const TextStyle(
                          fontSize:   14.5,
                          fontWeight: FontWeight.w500,
                          color:      Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _biometricEnabled ? 'Enabled' : 'Tap to enable',
                        style: TextStyle(
                          fontSize:   11.5,
                          color: _biometricEnabled
                              ? AppColors.bannerEyebrow
                              : Colors.white.withOpacity(0.5),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),

                // Switch (or loading indicator)
                if (_biometricToggling)
                  const SizedBox(
                    width: 20, height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                else
                  Transform.scale(
                    scale: 0.82,
                    child: Switch(
                      value:              _biometricEnabled,
                      onChanged:          (_) => _handleBiometricToggle(),
                      activeColor:        Colors.white,
                      activeTrackColor:   AppColors.tealLighter,
                      inactiveThumbColor: Colors.white.withOpacity(0.7),
                      inactiveTrackColor: Colors.white.withOpacity(0.15),
                    ),
                  ),
              ],
            ),
          ),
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
    // Always show fingerprint option only
    const hasFingerprint = true;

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

            // Fingerprint option
            if (hasFingerprint)
              _buildChoiceOption(
                icon:     Icons.fingerprint_rounded,
                title:    'Fingerprint',
                subtitle: 'Use your fingerprint to sign in',
                onTap:    () => Navigator.of(context).pop(BiometricModality.fingerprint),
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
    if (Get.isSnackbarOpen) Get.closeCurrentSnackbar();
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
      padding: EdgeInsets.fromLTRB(4, 0, 4, 6 + MediaQuery.of(context).padding.bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.white.withOpacity(0.07),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: Colors.white.withOpacity(0.10)),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _confirmLogout,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                child: Row(children: [
                  const Icon(Icons.logout_rounded, size: 20, color: Color(0xFFFF8A80)),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Text('Logout',
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: Colors.white)),
                  ),
                  // v10.5: the real version and build of this app (was a fixed "v2.5")
                  FutureBuilder<PackageInfo>(
                    future: PackageInfo.fromPlatform(),
                    builder: (_, snap) => Text(
                        snap.hasData ? 'v${snap.data!.version}' : '',
                        style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.45))),
                  ),
                ]),
              ),
            ),
          ),
        ],
      ),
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
        // v9.3 (§19.8): end the session on the server, then delete everything of the
        // employee on this phone (WfWipe — the same as a forced sign-out).
        await WfWipe.signOutAndWipe(tellServer: true);
      },
    );
  }
}

// ── Data models ───────────────────────────────────────────────────────────────
class _NavSection {
  final String         header;
  final List<_NavItem> items;
  const _NavSection({required this.header, required this.items});
}

class _NavItem {
  final IconData     icon;
  final String       label;
  final VoidCallback onTap;
  const _NavItem({
    required this.icon,
    required this.label,
    required this.onTap,
  });
}

/// Faint dotted map grid + radar rings behind the side menu.
class _PanelGridPainter extends CustomPainter {
  const _PanelGridPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final dot = Paint()..color = Colors.white.withOpacity(0.045);
    for (double y = 10; y < size.height; y += 22) {
      for (double x = 10; x < size.width; x += 22) {
        canvas.drawCircle(Offset(x, y), 1.0, dot);
      }
    }
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = Colors.white.withOpacity(0.06);
    final c = Offset(size.width - 30, 70);
    for (final r in const [60.0, 105.0, 150.0, 195.0]) {
      canvas.drawCircle(c, r, ring);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
