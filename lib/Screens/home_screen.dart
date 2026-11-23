import '../Services/wf_login_email_notice.dart';
import '../ui/update_notice_banner.dart';
import '../Services/wf_usage.dart';
import '../Services/wf_unsent_warning.dart';
import '../Services/wf_refresh.dart';
import '../Services/power_off_service.dart';
import '../main.dart' show bootClock, bootLine;
import '../Services/wf_native_clockout.dart';
import '../Services/wf_device_logs.dart';
import '../ui/offline_banner.dart';
import 'dart:async';
import '../Database/db_helper.dart';
import '../constants.dart' show prefCompanyCode;
import '../Database/util.dart' show loadEmployeeData;
import 'package:GPS_Workforce_Monitor/Screens/schedule_hub_screen.dart';

import 'package:GPS_Workforce_Monitor/Screens/sync_status_card_screen.dart';
import 'package:GPS_Workforce_Monitor/Screens/task_screen.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../ui/app_ui.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../Services/background_tracker.dart' show shiftServiceShouldStop;
import '../Repositories/attendance_out_repository.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:url_launcher/url_launcher.dart';
import '../Services/interval_selfie_service.dart';
import '../Services/session_recovery_dialog.dart';
import '../Services/update_check_service.dart';
import '../Services/selfie_notification_policy_service.dart';
import '../Services/developer_options_check_service.dart';

import '../AppColors.dart';
import '../ViewModels/attendance_out_view_model.dart';
import '../ViewModels/attendance_view_model.dart';
import '../ViewModels/break_viewmodel.dart';
import '../ViewModels/short_break_viewmodel.dart';
import '../ViewModels/location_view_model.dart';
import '../Services/wf_tasks.dart';
import 'HomeScreenComponents/quick_action_rules.dart';
import 'SelfService/change_password_screen.dart';
import 'HomeScreenComponents/DeviceHealthWidget.dart';
import 'device_health_screen.dart' show maybeAutoShowHealth;
import '../ui/keep_running_guide.dart' show maybeShowKeepRunningOnce, maybeShowKeepRunningAfterStop; // v10.12 (P1 keep running); build 98
import '../ui/battery_guide.dart' show BatteryGuide; // owner (20 Oct)
import 'HomeScreenComponents/app_bottom_navbar.dart';
import 'actions_screen.dart';
import 'attendance_sync_dialog_screen.dart';
import 'break_screen.dart';
import 'HomeScreenComponents/navbar.dart';
import 'HomeScreenComponents/sidebar_drawer.dart';
import 'HomeScreenComponents/timer_card.dart';
import '../Services/wf_api.dart';
import '../Services/wf_isolate_init.dart';
import 'location_consent_dialog.dart';
import '../Services/wf_auth_state.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'HomeScreenComponents/wf_travel_card.dart';
import '../Services/wf_network.dart';
import '../Services/wf_status.dart';
import '../Services/background_location_permission.dart';


import '../ui/app_toast.dart';
import '../ui/owned_dialog.dart';
import '../Services/wf_background_sync.dart';
import '../Services/wf_outbox.dart';
import '../ui/app_date_fmt.dart';
import 'HomeScreenComponents/app_usage_card.dart';
// ── Responsive helper ────────────────────────────────────────────────────────
extension Responsive on BuildContext {
  double get screenW => MediaQuery.of(this).size.width;

  double get sf => (screenW / 390).clamp(0.78, 1.25);

  double rs(double base) => (base * sf).clamp(base * 0.78, base * 1.25);
}

// ── App Setup Dialog (PUBLIC - accessible from main.dart) ──
class AppSetupDialog extends StatelessWidget {
  const AppSetupDialog();

  // ✅ SharedPreferences key used to remember that the user has already
  // acknowledged this dialog (via either footer button), so it doesn't
  // pop up again on subsequent visits to HomeScreen.
  static const String prefSetupDialogAcknowledged = 'setup_dialog_acknowledged';

  /// True once the dialog was shown in this run of the app (reset on every app start).
  static bool shownThisLaunch = false;

  // ✅ Saves the "don't show again" flag, then closes the dialog.
  static Future<void> _dismissPermanently(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefSetupDialogAcknowledged, true);
    // Phase 0 (17 Oct audit): close THIS dialog (after the await another one can be on top)
    if (context.mounted) closeOwnRoute<void>(context);
  }

  @override
  Widget build(BuildContext context) {
    // Standard app pop-up: white card r28, icon tile + title + message, pill buttons.
    return Dialog(
      backgroundColor: AppColors.cardBg,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: AppColors.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Header ──
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IconTile(
                    icon: Icons.checklist_rounded,
                    color: AppColors.tealLight,
                    background: AppColors.tealSurface,
                    size: 56,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Before you start',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Please ensure the following requirements are met',
                    style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),

            // UI (15 Oct): English only — the hard-coded Urdu lines were removed.
            // ── Requirements List ──
            const Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(20, 14, 20, 4),
                child: Column(
                  children: [
                    _RequirementTile(
                      icon: Icons.gps_fixed_rounded,
                      title: 'Location Services (GPS) are enabled',
                    ),
                    _RequirementTile(
                      icon: Icons.radar_rounded,
                      title: 'High Accuracy mode is selected',
                    ),
                    _RequirementTile(
                      icon: Icons.schedule_rounded,
                      title: 'Automatic Date & Time are enabled',
                    ),
                    _RequirementTile(
                      icon: Icons.wifi_rounded,
                      title: 'Internet connection is active',
                    ),
                    _RequirementTile(
                      icon: Icons.check_circle_outline_rounded,
                      title: 'Required permissions are granted',
                    ),
                    _RequirementTile(
                      icon: Icons.battery_charging_full_rounded,
                      title: 'Battery Saver mode is disabled',
                    ),
                    _RequirementTile(
                      icon: Icons.location_off_rounded,
                      title: 'Mock/Fake Location is disabled',
                    ),
                    _RequirementTile(
                      icon: Icons.vpn_lock_rounded,
                      title: 'VPN or location spoofing tools are not being used',
                    ),
                    _RequirementTile(
                      icon: Icons.phone_android_rounded,
                      title: 'Keep the app active while attendance is being recorded',
                    ),
                  ],
                ),
              ),
            ),

            // ── Warning Message ──
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                decoration: BoxDecoration(
                  color: AppColors.warningBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFF2C77C)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 20, color: Color(0xFF9A4A06)),
                    SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Failure to meet these requirements may prevent accurate attendance or location tracking.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF9A4A06),
                              fontWeight: FontWeight.w600,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Footer ──
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: AppButton(
                      label: 'Later',
                      kind: AppButtonKind.secondary,
                      height: 48,
                      onPressed: () => _dismissPermanently(context),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 3,
                    child: AppButton(
                      label: 'I Understand',
                      icon: Icons.check_rounded,
                      height: 48,
                      onPressed: () => _dismissPermanently(context),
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

// ── Single requirement tile ──
class _RequirementTile extends StatelessWidget {
  final IconData icon;
  final String title;

  const _RequirementTile({
    required this.icon,
    required this.title,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AppColors.tealSurface,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, color: AppColors.tealLight, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          // v10.10: no green tick — this is a list of requirements, not a check result (a tick on
          // "Internet connection is active" showed while the phone was offline). The real checks
          // run in the clock-in checklist.
        ],
      ),
    );
  }
}

/// Run 1 (G2): "press back again to exit" on Home (pure, tested).
class HomeBack {
  HomeBack._();
  static const Duration window = Duration(seconds: 2);

  /// true when this Back press ([now]) follows the previous one ([last]) within [window].
  static bool shouldExit(DateTime? last, DateTime now) =>
      last != null && !now.isBefore(last) && now.difference(last) <= window;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  DateTime? _lastBackPress; // Home: "press back again to exit"

  // ── ViewModels ─────────────────────────────────────────────────────────────
  final LocationViewModel locationVM              = Get.put(LocationViewModel());
  final AttendanceViewModel attendanceViewModel   = Get.put(AttendanceViewModel());
  final AttendanceOutViewModel attendanceOutViewModel = Get.put(AttendanceOutViewModel());
  final BreakViewModel breakViewModel             = Get.put(BreakViewModel());
  final ShortBreakViewModel shortBreakVM          = Get.put(ShortBreakViewModel());

  // ── State ──────────────────────────────────────────────────────────────────
  String _empName  = '';
  String _empId    = '';
  int _navIndex = 0;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  late final AnimationController _fadeCtrl;
  late final Animation<double>   _fadeAnim;

  // Last sync time for navbar
  String _lastSyncTime = 'Just now';

  // ✅ Flag to track if dialog is currently showing
  bool _isDialogShowing = false;

  // ✅ Cooldown timestamp to prevent multiple dialog opens
  DateTime? _lastDialogClosedTime;

  @override
  void initState() {
    // v10.5: the employee data the hidden ProfileSection used to load (that widget is gone)
    unawaited(loadEmployeeData());
    super.initState();
    // Owner (17 Oct): name / designation changed in the portal show at once (no new sign-in)
    WfRefresh.profile.addListener(_onProfileChanged);
    // 26 Oct (stale-data audit): a new minimum / latest version set in the portal (/config.app)
    _wfRefreshSub = WfRefresh.changes.listen((t) {
      if (mounted && WfRefresh.matches(t, const {'config'})) _maybeCheckForUpdate();
    });
    _fadeCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
    _fadeAnim = CurvedAnimation(parent: _fadeCtrl, curve: Curves.easeOut);
    _fadeCtrl.forward();

    WidgetsBinding.instance.addObserver(this);
    WfDeviceLogs.init();   // Contract (15 Oct): log ring for SEND_LOGS (debugPrint wrapper, once)

    // v9.1: one permanent instance (their static .to getters are read from other screens too)
    if (!Get.isRegistered<SelfieNotificationPolicyService>()) Get.put(SelfieNotificationPolicyService(), permanent: true);
    if (!Get.isRegistered<IntervalSelfieService>()) Get.put(IntervalSelfieService(), permanent: true);
    SyncController.init(); // navbar + sync card read times from here

    _loadUserData();
    WfTasks.refreshState(force: true);   // v8: Task Manager on our server (D-90)
    // v9.5: background location only for companies that track, asked after sign-in with an explanation
    Future.delayed(const Duration(seconds: 3), () { if (mounted) BackgroundLocationPermission.ensure(); });
    // v9.4 (D-94): the old phone still holds records not sent — told once after sign-in
    SharedPreferences.getInstance().then((p) async {
      final raw = p.getString('wf_previous_phone');
      if (raw == null || !mounted) return;
      await p.remove('wf_previous_phone');
      try {
        final prev = jsonDecode(raw) as Map;
        final model = '${prev['model'] ?? 'unknown model'}';
        OwnedDialog.show<void>(context, builder: (ctx) => AppDialog(
          icon: Icons.phonelink_erase_rounded,
          tone: ChipTone.warning,
          title: 'Your old phone has unsent records',
          message: 'Your old phone ($model) still has ${prev['pending']} records not sent. '
              'Open the app on it with internet once to send them.',
          actions: [AppButton(label: 'OK', height: 48, onPressed: () => closeOwnRoute<void>(ctx))],
        ));
      } catch (_) {}
    });
    // v8.1: a password given by HR must be changed before using the app (POST /auth/password)
    // D-147: then, after an old-ID sign-in, once: the email to sign in with from now on
    SharedPreferences.getInstance().then((p) async {
      if ((p.getBool('wf_must_change_password') ?? false) && mounted) {
        await Get.to(() => const ChangePasswordScreen(required: true));
      }
      if (mounted) await WfLoginEmailNotice.showIfAny();
      if (mounted) await WfLoginEmailNotice.showWindowReminder();   // 23 Oct (v1.14.0)
    });

    WfAuthState.onUpdateRequired = () { if (mounted) _checkForUpdate(); };   // v10.5: a 426 from any call
    WfAuthState.onUpdateReminder = () {   // server 1.17: "Remind to update" — shown again for a new reminder
      if (!mounted) return;
      _updateReminderShown = false;
      _reminderNow = true;
      _checkForUpdate();
    };
    WfUsage.note('home_open');   // Phase D (28 Oct): success signal
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Run 1 (G12): when Home was first drawn, counted from the app's launch
      debugPrint('⏱️ ${bootLine('first Home frame', bootClock.elapsedMilliseconds)}');
      // Run 1 (G12): the bell badge after a relaunch — it waited for the next heartbeat. Loaded
      // in the background after the first frame (one row; the answer carries the unread count).
      unawaited(WfSelf.notifications(limit: 1).then((_) {}, onError: (_) {}));
      _checkForUpdate();
      _checkConsent();
      _checkDeveloperOptions();
      // ✅ Show setup dialog - HAR BAR home screen open ho to show
      _showSetupDialog();
      // ✅ Unfinished shift on the server from a previous install (cache
      // cleared / reinstalled while clocked in) → offer resume / clock-out.
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) SessionRecoveryDialog.checkAndShow(context);
      });
      // v10.12 (P3): Device Health Check by itself after first sign-in / app or OS update /
      // permission change, once, only when something needs attention. Waits while any dialog
      // (setup, clock-in, recovery …) is on top of Home.
      Future.delayed(const Duration(seconds: 12), () {
        if (!mounted) return;
        unawaited(maybeAutoShowHealth(context,
            busy: () => !mounted || _isDialogShowing || clockActionRunning || attendanceViewModel.isLoading.value || !(ModalRoute.of(context)?.isCurrent ?? false)));
      });
      // Build 98: the app was stopped during the shift (force stop / the phone closed it) → the
      // guide with what happened, at most once a day
      Future.delayed(const Duration(seconds: 30), () {
        if (!mounted) return;
        unawaited(maybeShowKeepRunningAfterStop(context,
            busy: () => !mounted || _isDialogShowing || clockActionRunning || attendanceViewModel.isLoading.value || !(ModalRoute.of(context)?.isCurrent ?? false)));
      });
      // v10.12 (P1 keep running): once, after the first sign-in, on aggressive brands
      Future.delayed(const Duration(seconds: 45), () {
        if (!mounted) return;
        unawaited(maybeShowKeepRunningOnce(context,
            busy: () => !mounted || _isDialogShowing || clockActionRunning || attendanceViewModel.isLoading.value || !(ModalRoute.of(context)?.isCurrent ?? false)));
      });
      // owner (20 Oct): the battery guide when a restriction is found later (weekly at most)
      Future.delayed(const Duration(seconds: 75), () {
        if (!mounted) return;
        unawaited(BatteryGuide.maybeShow(context,
            busy: () => !mounted || _isDialogShowing || clockActionRunning || attendanceViewModel.isLoading.value || !(ModalRoute.of(context)?.isCurrent ?? false)));
      });
    });

    // "Shift Active" foreground task only while actually clocked in.
    // (Was started unconditionally here → app kept running with a "Shift
    // Active" notification after clock-out.)
    SharedPreferences.getInstance().then((p) {
      if (p.getBool('isClockedIn') ?? false) startShiftForegroundTask();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    WfRefresh.profile.removeListener(_onProfileChanged);
    _wfRefreshSub?.cancel();
    _fadeCtrl.dispose();
    super.dispose();
  }

  static DateTime? _lastResumeBeat;   // Contract (15 Oct): resume heartbeat throttle

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      WfApi.resetTz();   // v10.5 (audit 6): the employee may have changed the phone's time zone
      unawaited(WfNativeClockOut.flushInBackground());     // v10.10: a pending automatic clock-out
      unawaited(WfNativeClockOut.sendLocationOnIfBack());  // v10.10: close an open LOCATION_OFF
      unawaited(WfUnsentWarning.update());
      debugPrint('🔄 [HOME] App resumed — re-checking developer options...');
      _checkDeveloperOptions();
      // Contract (15 Oct): commands + inbox badge on every resume, clocked in or not (≤ once per 30 s)
      final now = DateTime.now();
      if (_lastResumeBeat == null || now.difference(_lastResumeBeat!) >= const Duration(seconds: 30)) {
        _lastResumeBeat = now;
        unawaited(WfApi.heartbeat(force: true).catchError((_) => null));
      }
      _maybeCheckForUpdate();   // 26 Oct (stale-data audit): at most every 10 min
      // v10.5: the setup dialog is not shown again on every resume
    }
  }

  // ── Show Setup Dialog - HAR BAR show hoga ──────────────────────────────
  Future<void> _showSetupDialog() async {
    // Shown once per app launch: not again when Home re-opens or the app comes
    // back from the background during the same run.
    if (AppSetupDialog.shownThisLaunch) return;
    if (!mounted) return;
    // v10.10: acknowledged once ("I Understand" / "Later") → not shown on every start any more.
    // The flag was saved but never read.
    final prefsAck = await SharedPreferences.getInstance();
    if (prefsAck.getBool(AppSetupDialog.prefSetupDialogAcknowledged) ?? false) return;
    if (!mounted) return;

    // ✅ Check if dialog is currently showing
    if (_isDialogShowing) {
      debugPrint('⚠️ Dialog already showing, skipping...');
      return;
    }

    // ✅ Check if any other dialog is open
    if (Get.isDialogOpen == true) {
      debugPrint('⚠️ Another dialog already open, skipping...');
      return;
    }

    // ✅ COOLDOWN: Don't show dialog if it was just closed (within 2 seconds)
    if (_lastDialogClosedTime != null) {
      final elapsed = DateTime.now().difference(_lastDialogClosedTime!);
      if (elapsed.inSeconds < 2) {
        debugPrint('⏳ Cooldown active (${elapsed.inMilliseconds}ms), skipping dialog...');
        return;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        if (AppSetupDialog.shownThisLaunch) return;
        debugPrint('📋 Showing setup dialog...');
        AppSetupDialog.shownThisLaunch = true;
        _isDialogShowing = true;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => const AppSetupDialog(),
        ).then((_) {
          _isDialogShowing = false;
          // ✅ Set cooldown timestamp when dialog closes
          _lastDialogClosedTime = DateTime.now();
          debugPrint('📋 Setup dialog closed at $_lastDialogClosedTime');
        });
      }
    });
  }

  void _onProfileChanged() {
    unawaited(loadEmployeeData().then((_) => _loadUserData()));
  }

  int _userDataRetries = 0;

  static String _companyCodeOf(SharedPreferences prefs) {
    for (final k in [prefCompanyCode, 'company_code']) {
      final v = (prefs.getString(k) ?? '').trim();
      if (v.isNotEmpty) return v;
    }
    return DBHelper.getCompanyCode() ?? '';
  }

  Future<void> _loadUserData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (!mounted) return;
    setState(() {
      _empName = prefs.getString('userName')    ?? 'Employee';
      _empId   = prefs.getString('userId')      ?? '--';
    });

    // keyed on the server's employee code (EMP-0001), never the int emp_id: that one is only the
    // code's digits ("1"), filled by the sign-in for older code (the reply has no numeric id)
    String empId = (prefs.getString('wf_employee_code') ?? '').trim();
    if (empId.isEmpty) empId = prefs.getInt('emp_id')?.toString() ?? prefs.getString('emp_id') ?? '';
    if (empId.isEmpty) empId = _empId;
    // Email sign-in fix: the company code lives under prefCompanyCode ('companyCode'); the old
    // 'company_code' key was only written once tracking started, so Home read "" after sign-in.
    final String companyCode = _companyCodeOf(prefs);

    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('🏠 [HOME] _loadUserData: empId="$empId"  companyCode="$companyCode"');

    if (empId.isNotEmpty && companyCode.isNotEmpty) {
      SelfieNotificationPolicyService.to.initialize(empId, companyCode);
      IntervalSelfieService.to.initialize(empId, companyCode);
    } else {
      debugPrint('❌ [HOME] empId or companyCode empty — selfie service NOT initialized (retry ${_userDataRetries + 1})');
      // retry once the code arrives (a few short tries; never blocks Home)
      if (_userDataRetries < 5) {
        _userDataRetries++;
        Future.delayed(const Duration(seconds: 2), () { if (mounted) _loadUserData(); });
      }
    }
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');
  }

  // ── Force Update Check ────────────────────────────────────────────────────────
  /// v10.5 (audit 8): a notice the server still needs (new version, or the app was closed during
  /// the sign-in notice) is asked before anything is recorded (D-86).
  Future<void> _checkConsent() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool('wf_consent_required') ?? false) || !mounted) return;
    await LocationConsentDialog.show(context, onConsentGranted: () {});
  }

  bool _updateDialogShown = false, _updateReminderShown = false;
  bool _reminderNow = false;   // server 1.17: a "Remind to update" shows even if one was shown today
  // 26 Oct (stale-data audit): the update check also runs on resume and on a /config change — at
  // most every 10 min from those, and never a second update dialog over an open one
  bool _updateDialogOpen = false;
  DateTime? _lastUpdateCheck;
  StreamSubscription<Set<String>>? _wfRefreshSub;

  void _maybeCheckForUpdate() {
    final now = DateTime.now(), last = _lastUpdateCheck;
    if (last != null && now.difference(last) < const Duration(minutes: 10) && !now.isBefore(last)) return;
    _checkForUpdate();
  }

  Future<void> _checkForUpdate() async {
    _lastUpdateCheck = DateTime.now();
    if (_updateDialogOpen) return;
    final required = await UpdateCheckService.isUpdateRequired();
    // v10.5 (§11): a newer build without a forced minimum is a reminder that can be closed
    // MOBILE_API §11: the closable reminder at most once a day (a "Remind to update" from the portal
    // shows at once: [_reminderNow])
    final prefs = await SharedPreferences.getInstance();
    final dayOk = _reminderNow || WfAppVersion.reminderDue(prefs.getString(WfAppVersion.kReminderDay), DateTime.now());
    final optional = !required && !_updateReminderShown && dayOk && await UpdateCheckService.isUpdateAvailable();
    if (!mounted || _updateDialogShown || _updateDialogOpen) return;
    if (required) {
      _updateDialogShown = true;
      _showForceUpdateDialog();
    } else if (optional) {
      _updateReminderShown = true;
      _reminderNow = false;
      final d = DateTime.now();
      await prefs.setString(WfAppVersion.kReminderDay, '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}');
      if (!mounted) return;
      _showForceUpdateDialog(dismissible: true);
    }
  }

  void _showForceUpdateDialog({bool dismissible = false}) {
    _updateDialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: dismissible,
      builder: (ctx) => PopScope(
        canPop: dismissible,
        child: AppDialog(
          icon: Icons.system_update_alt_rounded,
          tone: ChipTone.success,
          title: dismissible ? 'Update available' : 'Update required',
          message: dismissible
              ? 'A newer version is available.'
              : 'A newer version is available. Please update to continue.',
          actions: [
            if (dismissible)
              AppButton(
                label: 'Later',
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            AppButton(
              label: 'Update Now',
              icon: Icons.open_in_new_rounded,
              height: 48,
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                UpdateCheckService.postUpdateAction(
                  empId       : _empId,
                  empName     : _empName,
                  companyCode : _companyCodeOf(prefs),
                );
                WfUsage.note('update_prompt');   // Phase D (28 Oct)
                final uri = Uri.parse(UpdateCheckService.playStoreUrlOr(await WfAppVersion.storeUrl()));
                if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
              },
            ),
          ],
        ),
      ),
    ).whenComplete(() => _updateDialogOpen = false);   // 26 Oct (stale-data audit)
  }

  /// Phase 0 (17 Oct audit, "UI stuck"): one developer-options dialog at a time. The check runs
  /// on every resume and stacked a new undismissable dialog each time.
  OwnedDialog<void>? _devDialog;

  Future<void> _checkDeveloperOptions() async {
    final result = await DeveloperOptionsCheckService.checkAndPost();
    if (DeveloperOptionsCheckService.bypassForTesting) return; // TEMP: testing only (debug builds)
    if (!mounted) return;
    if (result.isDeveloperOptionsEnabled) {
      _showDeveloperOptionsDialog();
    } else {
      _devDialog?.close();   // turned off meanwhile
      _devDialog = null;
    }
  }

  void _showDeveloperOptionsDialog() {
    if (_devDialog?.isOpen == true) return;
    _devDialog = OwnedDialog.show<void>(context,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AppDialog(
          icon: Icons.developer_mode_rounded,
          tone: ChipTone.warning,
          title: 'Developer options are on',
          message: 'Developer Options are currently ON.\nPlease turn them OFF to use the app.',
          actions: [
            AppButton(
              label: 'Open Settings',
              icon: Icons.settings_rounded,
              height: 48,
              onPressed: () {
                        closeOwnRoute<void>(ctx);
                        const MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor')
                            .invokeMethod('openDeveloperSettings').catchError((_) {});
                      },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _doSync() async {
    // Opens the Attendance Sync dialog (records list + live progress).
    // The dialog runs the sync itself; SyncController is released when it
    // closes so the card's "Syncing…" state never sticks.
    try {
      await AttendanceSyncDialog.show(context);
    } finally {
      SyncController.maybeComplete();
      SyncController.to.refreshPending();
    }
    if (!mounted) return;
    setState(() {
      _lastSyncTime = AppDateFmt.time(DateTime.now());
    });
  }

  // Previous inline sync (kept for reference — replaced by the dialog above)

  // ══════════════════════════════════════════════════════════════════════════
  // MAIN BUILD - FIXED NAVBAR + PROFILE SECTION (NO SCROLL)
  // ══════════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ));

    // Get user initials for navbar
    // v10.5: from the employee's own name (no "AK" / "Ahmed Khan" placeholder)
    // Same rule as the side menu: first letters of two words, or the first two letters of one word.
    final nameParts = _empName.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    String initials = nameParts.length >= 2
        ? '${nameParts[0][0]}${nameParts[1][0]}'.toUpperCase()
        : (nameParts.isEmpty ? '?' : nameParts[0].substring(0, nameParts[0].length >= 2 ? 2 : 1).toUpperCase());

    // Run 1 (G2): PopScope instead of WillPopScope. With predictive back on (Android 13+ and
    // enableOnBackInvokedCallback in the manifest) a WillPopScope on the first route is not
    // reported to the system, so one Back left the app at once (A32, DCODE). PopScope is.
    // Phase D (28 Oct): home_tap = touches on Home that ended without an error (ERR-GYWQPW's success side)
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerUp: (_) => WfUsage.note('home_tap'),
      child: PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Back closes the side menu when it is open.
        if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
          _scaffoldKey.currentState?.closeDrawer();
          return;
        }
        // Otherwise: press back twice within 2 seconds to leave the app.
        final now = DateTime.now();
        if (!HomeBack.shouldExit(_lastBackPress, now)) {
          _lastBackPress = now;
          AppToast.show('Press back again to exit', tone: ToastTone.info, duration: HomeBack.window);
          return;
        }
        SystemNavigator.pop();
      },
      child: Scaffold(
        key: _scaffoldKey,
        drawer: const AppDrawer(),
        backgroundColor: AppColors.surface,
        // Layered layout (approved preview): the green banner stays fixed on top,
        // the content (clock card first) starts lifted 14px into the banner's
        // rounded edge and slides *behind* the banner when scrolling.
        body: Stack(
          children: [
            Positioned.fill(
              child: FadeTransition(
                opacity: _fadeAnim,
                child: CustomScrollView(
                  // Run 1 (A11): the platform's own scrolling (was BouncingScrollPhysics, the iOS
                  // feel, where medium swipes on Infinix did not move the list). Also no empty
                  // gap above the clock card after a fling to the top (Pixel).
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    // Space for the fixed banner (minus the lifted overlap)
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: Navbar.homeBannerHeight + MediaQuery.of(context).padding.top + 16,
                      ),
                    ),


                    // ✅ Main Content
                    SliverPadding(
                      padding: EdgeInsets.only(
                        left: context.rs(18),
                        right: context.rs(18),
                        top: 0,
                        bottom: context.rs(20),
                      ),
                      sliver: SliverList(
                        delegate: SliverChildListDelegate([
                          // v10.10 (spec §18): says so when there is no connection (no height when online)
                          const OfflineBanner(),
                          const UpdateNoticeBanner(),   // §11 (28 Oct): "please update by …" until requiredBy
                          // Clock In / Clock Out card — scrolls with the page (approved preview)
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: context.rs(5)),
                            child: const TimerCard(),
                          ),
                          SizedBox(height: context.rs(12)),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: context.rs(5)),
                            // v10.2 (D-100): Start / End Travel on our server (the old card clocked out and in)
                            child: const WfTravelCard(),
                          ),
                          SizedBox(height: context.rs(14)),
                          const SelfieGraceButton(),
                          // E2E 21 Nov (Pixel): the interval-selfie banner showed twice — it lives on the clock card
                          SizedBox(height: context.rs(4)),
                          _buildQuickActions(),
                          SizedBox(height: context.rs(16)),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: context.rs(5)),
                            child: SyncStatusCard(onSyncNow: _doSync),
                          ),
                          SizedBox(height: context.rs(16)),
                          // ✅ Device Health Card
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: context.rs(5)),
                            child: const DeviceHealthWidget(),
                          ),
                          SizedBox(height: context.rs(16)),
                          // App usage today — screen time, data, points (measured on this phone)
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: context.rs(5)),
                            child: const AppUsageCard(),
                          ),
                          SizedBox(height: context.rs(30)),
                        ]),
                      ),
                    ),

                  ],
                ),
              ),
            ),

            // ✅ Navbar - FIXED at top (painted above the scrolling content)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Navbar(
                userName: _empName,
                userInitials: initials,
                lastSync: _lastSyncTime,
                scaffoldKey: _scaffoldKey,
                homeStyle: true,
              ),
            ),
          ],
        ),

        // ✅ Bottom Navigation Bar
        bottomNavigationBar: AppBottomNavBar(
          currentIndex: _navIndex,
          chatBadgeCount: 0,
          onTap: (i) => setState(() => _navIndex = i),
        ),
      ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ALL EXISTING WIDGETS (unchanged from your original code)
  // ══════════════════════════════════════════════════════════════════════════



  Widget _buildQuickActions() {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.rs(5)),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.divider),
          boxShadow: AppColors.cardShadow,
        ),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Section Header ───────────────────────────────────────────────
          _cardHeader('Quick actions', Icons.bolt_rounded),
          SizedBox(height: context.rs(12)),

          // ── Row 1 — Leave / Tasks ─────────────────────────────────────────
          Obx(() => Row(
            children: [
              // ── Leave · Tasks · Break · Schedule — one compact row (approved preview)
              _quickActionCard(
                icon: Icons.beach_access_rounded,
                label: 'Leave',
                iconBg: const Color(0xFF0B6B57),
                // prod test (19 Oct): opened without Back / bottom bar — now the Requests tab, as the bar opens it
                onTap: () => Get.to(
                      () => ActionsScreen(
                    currentIndex: 1,
                    chatBadgeCount: 0,
                    onNavTap: (int index) {
                      setState(() => _navIndex = index);
                      if (Get.isDialogOpen != true) popTop();
                    },
                  ),
                  transition: Transition.rightToLeft,
                  duration: const Duration(milliseconds: 300),
                ),
              ),
              // prod test (19 Oct): Tasks did nothing for a company without the module — hidden then
              if (QuickActionRules.visible(tasks: WfTasks.enabled.value).contains('tasks')) ...[
              SizedBox(width: context.rs(12)),
              _quickActionCard(
                icon: Icons.checklist_rounded,
                label: 'Tasks',
                iconBg: const Color(0xFF93C5FD),
                onTap: () => !WfTasks.enabled.value
                    ? AppToast.getSnackbar('Tasks', 'Task Manager is not enabled for your company.', snackPosition: SnackPosition.BOTTOM)
                    : Get.to(
                      () => TaskScreen(
                    currentIndex: 3,
                    chatBadgeCount: 0,
                    onNavTap: (int index) {
                      // When navigating from TaskScreen back, update bottom nav index
                      setState(() {
                        _navIndex = index;
                      });
                      // Pop back to home screen if needed
                      if (Get.isDialogOpen != true) {
                        popTop();   // Phase 0: Get.back() only hid a visible toast
                      }
                    },
                  ),
                  transition: Transition.rightToLeft,
                  duration: const Duration(milliseconds: 300),
                ),
              ),
              ],
              SizedBox(width: context.rs(12)),
              _quickActionCard(
                icon: Icons.free_breakfast_rounded,
                label: 'Break',
                iconBg: const Color(0xFF0B6B57),
                onTap: () => Get.to(
                      () => BreaksScreen(
                    currentIndex: 4,   // v10.5: the Breaks tab is index 4
                    chatBadgeCount: 0,
                    onNavTap: (int index) {
                      setState(() {
                        _navIndex = index;
                      });
                      if (Get.isDialogOpen != true) {
                        popTop();   // Phase 0: Get.back() only hid a visible toast
                      }
                    },
                  ),
                  transition: Transition.rightToLeft,
                  duration: const Duration(milliseconds: 300),
                ),
              ),
              SizedBox(width: context.rs(12)),
              _quickActionCard(
                icon: Icons.calendar_today_rounded,
                label: 'Schedule',
                iconBg: const Color(0xFF93C5FD),
                onTap: () {
                  Get.to(
                        () => ScheduleHubScreen(
                      currentIndex: 2,
                      chatBadgeCount: 0,
                      onNavTap: (int index) {
                        setState(() {
                          _navIndex = index;
                        });
                        if (Get.isDialogOpen != true) {
                          popTop();   // Phase 0: Get.back() only hid a visible toast
                        }
                      },
                    ),
                    transition: Transition.rightToLeft,
                    duration: const Duration(milliseconds: 300),
                  );
                },
              ),
            ],
          )),
        ],
        ),
      ),
    );
  }

  // Card header used by the home cards: teal-gradient icon chip + title.
  Widget _cardHeader(String title, IconData icon) {
    return Row(
      children: [
        Container(
          width: 30, height: 30,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF0B6B57), Color(0xFF083C32)],
              begin: Alignment.topLeft, end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 17, color: Colors.white),
        ),
        const SizedBox(width: 10),
        Text(title, style: TextStyle(color: AppColors.textPrimary, fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
      ],
    );
  }

  // ── Quick Action tile — teal-gradient icon (clock card style), label beneath
  Widget _quickActionCard({
    required IconData icon,
    required String label,
    required Color iconBg,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF0B6B57), Color(0xFF0A5F4D), Color(0xFF083C32)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF0A5F4D).withOpacity(0.28),
                        blurRadius: 14,
                        spreadRadius: -6,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Icon(icon, size: 23, color: Colors.white),
                ),
                const SizedBox(height: 8),
                // DS-BD3 test (30 Oct): at "Larger" text the label read "Schedu…" — it shrinks to
                // fit its quarter of the row instead of being cut
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

}

// ── Foreground task ──────────────────────────────────────────────────────────
/// Persistent "Shift Active" notification/service — started at clock-in,
/// stopped at clock-out (timer_card) and at app start when clocked in.
/// v10.2 (D-100, §21.2): the service also keeps recording points while the app is closed
/// (MyTaskHandler → LocationBulkTracker.backgroundTick every 10 s; the app's own loop wins
/// while it runs) and starts again after a reboot. Before 10.2 it was never initialised,
/// so startService() always failed quietly.
void startShiftForegroundTask() {
  FlutterForegroundTask.init(
    // v10.3 (§22.4): the same channel and id as the native service — ONE notification
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: WfStatus.channelId,
      channelName: 'Location monitor',
      channelDescription: 'Shown while you are on duty: tracking and points waiting to be sent',
      onlyAlertOnce: true,
    ),
    iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.repeat(10000),
      autoRunOnBoot: true,
      autoRunOnMyPackageReplaced: true,
      allowWakeLock: true,
      allowWifiLock: true,
    ),
  );
  WfStatus.compute().then((t) => FlutterForegroundTask.startService(
    serviceId: WfStatus.notificationId,
    notificationTitle: t.$1,
    notificationText: t.$2,
    callback: startCallback,
  )).then((r) {
    if (r is ServiceRequestFailure) debugPrint('⚠️ [SHIFT SERVICE] not started: ${r.error}');
  });
}

@pragma('vm:entry-point')
void startCallback() {
  wfIsolateInit();   // owner (19 Oct, MASVS): the shift service's isolate — no release logs, pinned server
  FlutterForegroundTask.setTaskHandler(MyTaskHandler());
}

class MyTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WfBackgroundSync.inBackground = true;   // Phase 0: no screen, no GetX, no MainActivity channels here
    await WfIds.load();   // client refs / seq owner for this isolate
    await WfNetwork.load();   // v10.3: API address, pacing and live feed for this isolate
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    unawaited(LocationBulkTracker.instance.backgroundTick());
    // v10.10: an automatic clock-out made by the native service goes to the server now, not at
    // the next app open (the server never closes a session by itself)
    // v10.12 (Pixel shift-end): once clocked out (a native automatic clock-out) and that
    // clock-out is sent, the service stops itself — it kept "tracking" after the shift end.
    unawaited(_flushAndStopIfClockedOut());
    unawaited(WfNativeClockOut.sendLocationOnIfBack());
    unawaited(WfUnsentWarning.update());   // owner 16 Oct: records waiting → "do not uninstall"
    // Phase 0 (17 Oct audit, blocker 5): the app was swiped away → the heartbeat (server commands)
    // and every queue go from here, about once a minute
    unawaited(WfBackgroundSync.tick());
    // v10.10 (server test): native events (POWER_ON, LOCATION_OFF, AIRPLANE …) and the power-off
    // record were sent only when the app was opened — the service now sends them about once a minute
    if (timestamp.difference(_lastDrain).inSeconds >= 60) {
      _lastDrain = timestamp;
      unawaited(PowerOffService.checkAndPostPowerOffEvent().then((_) => WfApi.drainNativeOutbox(),
          onError: (_) => WfApi.drainNativeOutbox()));
    }
  }

  DateTime _lastDrain = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _flushAndStopIfClockedOut() async {
    try {
      // Phase 0 (17 Oct audit): the server ended recording (sign-out / wipe / closed session) — the
      // service stays only to send what is saved (at most 15 min), then stops
      final p0 = await SharedPreferences.getInstance();
      await p0.reload();
      if (WfBackgroundSync.stopped(p0.getString(WfBackgroundSync.kServerStop))) {
        if (WfBackgroundSync.serviceMayStop(pending: WfOutbox.total(await WfOutbox.pendingCounts()),
            stoppedAtMs: p0.getInt(WfBackgroundSync.kServerStopAt), nowMs: DateTime.now().millisecondsSinceEpoch)) {
          await FlutterForegroundTask.stopService();
        }
        return;
      }
      final sent = await WfNativeClockOut.flushInBackground();
      if (!sent) return;
      final p = await SharedPreferences.getInstance();
      await p.reload();
      if (!shiftServiceShouldStop(p)) return;
      // Field test (F80): a clock-out the app made (not only a native one) is sent from here
      // too, and the service stays until nothing is left to send
      final repo = AttendanceOutRepository();
      if ((await repo.getUnposted()).isNotEmpty) {
        await repo.syncUnposted();
        if ((await repo.getUnposted()).isNotEmpty) return;
      }
      await FlutterForegroundTask.stopService();
    } catch (_) {}
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}
