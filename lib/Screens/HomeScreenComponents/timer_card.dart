import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:GPS_Workforce_Monitor/Services/shift_start_window.dart';
import '../device_health_screen.dart';
import '../../Services/wf_health.dart' show HealthFix;
import '../../Services/wf_permission_request.dart';
import '../../Services/wf_sites.dart';
import '../../Services/wf_refresh.dart';
import '../site_map_screen.dart';
import '../../ui/nav_guard.dart';
import 'site_status_chip.dart';
import 'dart:async';
import 'package:GPS_Workforce_Monitor/Services/wf_net_monitor.dart';
import '../../Services/timezone_check_service.dart';
import '../pre_clockin_check_dialog.dart';
import '../face_capture_screen.dart';
import '../attendance_sync_dialog_screen.dart';
import '../../Tracker/Fake_gps_log.dart';
import '../home_screen.dart' show startShiftForegroundTask;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../../Services/wf_outbox.dart' show WfNet;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';
import '../../AppColors.dart';
import '../../Repositories/LoginRepositories/login_repository.dart';
import '../../Services/auto_time_log_service.dart';
import '../../Services/battery_consumption_service.dart';
import '../../Services/developer_options_check_service.dart';
import '../../Services/fcm_service.dart';
import '../../Services/location_accuracy_indicator_service.dart';
import '../../Services/selfie_notification_policy_service.dart';
import '../../Services/wf_api.dart';
import '../../Services/wf_login_email_notice.dart';
import '../../Services/wf_session_end.dart';
import '../../Services/wf_wipe.dart';
import '../../Services/wf_overtime_rules.dart';
import '../../Services/wf_overtime_end.dart';
import '../../Services/wf_geo_fence.dart';
import '../../Services/wf_setup.dart';
import '../setup_screen.dart';
import '../../Services/wf_shift_clock.dart';
import '../../Services/wf_clock_in_window.dart';
import '../../Services/wf_loc_off_grace.dart';
import '../../Services/wf_worked_today.dart';
import '../../Services/wf_today.dart';
import '../../Services/wf_day_sessions.dart' show DaySpan, mergeDaySpans, todayFromSpans, closeOpenWithLocalOut;
import '../../Services/wf_recovery.dart';
import '../../Services/wf_clock_state.dart';
import '../../Services/wf_clockin_blocked.dart';
import '../../ui/notification_tap.dart';
import '../../ViewModels/short_break_viewmodel.dart';
import '../../Services/wf_sync_scheduler.dart';
import '../../Services/wf_policy.dart';
import '../../Services/interval_selfie_service.dart';
import '../../Services/sync_report_service.dart';
import '../../ViewModels/attendance_out_view_model.dart';
import '../../ViewModels/attendance_view_model.dart';
import '../../ViewModels/location_tracker_bulk_viewmodel.dart';
import '../../ViewModels/location_view_model.dart';
import '../../Database/db_helper.dart'; // ✅ FIX #5: conditional flag-clear check
import '../../constants.dart';
import '../location_session_screen.dart';

import '../../Services/background_tracker.dart';


import 'package:battery_plus/battery_plus.dart'; // ✅ Battery monitoring
import '../../Services/time_sync_service.dart';
import '../../Services/wf_time_check.dart';  // ✅ Server Time Sync
import '../../Services/gps_fraud_detection_service.dart';
import '../../ui/app_toast.dart';
import '../../Services/wf_early_out.dart';
import 'early_out_sheet.dart';
import '../../ui/app_feedback.dart';
import '../../ui/owned_dialog.dart';
import '../../Services/session_recovery_dialog.dart';
import '../../Services/session_beacon_service.dart' show ServerSession;
import '../../ui/app_strings.dart';
import '../../Services/wf_fresh_fix.dart';
import '../../ui/no_gps_dialog.dart';
import '../../ui/online_gate.dart' show WfWait, WfWaitText;
import '../../Services/live_distance.dart' show distanceReliabilityLine, ServerDistance;   // v10.12 (P2 distance); D-127
import 'clock_out_progress.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart' show FlutterForegroundTask;
import '../../Repositories/attendance_out_repository.dart';
import '../../Services/wf_native_clockout.dart';
import '../../ui/app_ui.dart' show AppDialog, AppButton, AppButtonKind, ChipTone;
import '../../Services/wf_errors.dart';
import '../../ui/battery_guide.dart' show BatteryGuide; // owner (20 Oct)
import '../sync_status_card_screen.dart'; // ✅ GPS Fraud Detection



/// Run 1 (A1): the clock-out reason kept on the row when the employee chose to
/// clock out without the photo the company asks for. WfApi.mapReason sends it
/// as 'user' (the server raises SELFIE_MISSING by itself).
const String kClockOutReasonNoPhoto = 'User - Clockout - no photo (employee chose)';

/// Run 1 (A10): "Last session 9:02 AM – 5:10 PM · 8 h 8 m" for a session that
/// ended today; null when there is none (or it ended on another day).
String? todaySessionSummary(DateTime? inAt, DateTime? outAt, DateTime now) {
  if (outAt == null) return null;
  final sameDay = outAt.year == now.year && outAt.month == now.month && outAt.day == now.day;
  if (!sameDay || outAt.isAfter(now.add(const Duration(minutes: 5)))) return null;
  // Infinix offline test (30 Oct): no-break spaces keep "04:32 PM" and "1 h 43 m" on one line
  // (a narrow card wrapped it as "· 1" / "h 43 m worked").
  // Rounded to the nearest minute like the server's "Today 1 h 44 m" (1:43:37 read 1 h 43 m beside it).
  String nb(String s) => s.replaceAll(' ', '\u00A0');
  final fmt = DateFormat('hh:mm a');
  if (inAt == null || inAt.isAfter(outAt)) return 'Clocked out at ${nb(fmt.format(outAt))}';
  // Owner 10 Nov (Pixel): "Last session" — the line under "Total today" is one session, not the day
  return 'Last session ${nb(fmt.format(inAt))} – ${nb(fmt.format(outAt))} · ${nb(cardDurationLabel(Duration(minutes: (outAt.difference(inAt).inSeconds + 30) ~/ 60)))}';
}

/// Seconds the clock-in GPS check waits for a fix. Owner (30 Oct): offline 90 s — without internet
/// help a phone can need one to three minutes to find the satellites, even outdoors.
int gpsWaitSec({required bool offline}) => offline ? 90 : 30;

/// Device audit (20 Oct): the card's last session = the newest of the one the card kept and the
/// newest clock-out on the phone (the shift service's automatic one at shift end included). The
/// card kept 4:51–4:56 while the 5:00 automatic clock-out closed a later session.
({DateTime? inAt, DateTime? outAt}) latestCardSession(
    DateTime? keptIn, DateTime? keptOut, DateTime? dbIn, DateTime? dbOut) {
  if (dbOut == null || (keptOut != null && !dbOut.isAfter(keptOut))) return (inAt: keptIn, outAt: keptOut);
  return (inAt: dbIn, outAt: dbOut);
}

/// Run 1 (A5): "6 h 3" lost its minutes unit.
String cardDurationLabel(Duration d) {
  final m = d.inMinutes.abs();
  final h = m ~/ 60, r = m % 60;
  if (h == 0) return '$r min';
  return r == 0 ? '$h h' : '$h h $r m';
}

/// Build 97 (A16 23 Nov, 1.36): the third tile in an overtime session. A clock-in in the waiting
/// time showed "Overtime left 14 min" — the time to the automatic clock-out at overtimeEndAt —
/// while only 10 min would count (from afterShift.overtimeStartsAt, 1:27, to 1:37). Until the
/// overtime starts counting the tile says when it starts, as the note at the clock-in does.
({String label, String value}) overtimeTileFor(DateTime now, DateTime end, DateTime? countsFrom) {
  if (countsFrom != null && now.isBefore(countsFrom)) {
    return (label: 'Overtime from', value: AppDateFmt.time(countsFrom));
  }
  return (label: 'Overtime left', value: cardDurationLabel(end.difference(now)));
}

/// Build 97 (A16 23 Nov, 1.36): after the date's overtimeEndAt the overtime tile still said
/// "Allowed · 5 min left" beside "Clock-in not allowed". It says when the overtime ended.
String? overtimeEndedValue(DateTime now, DateTime? dayEnd) =>
    (dayEnd != null && !now.isBefore(dayEnd)) ? 'Ended ${AppDateFmt.time(dayEnd)}' : null;


/// E2E 21 Nov (TECNO): a clock-in / clock-out is running (device check, selfie, saving). The
/// start-up guides (keep running, battery, phone health) wait while it does — the keep-running
/// sheet opened on top of a clock-in and its "Later" left the clock-in cancelled.
bool clockActionRunning = false;

class TimerCard extends StatefulWidget {
  const TimerCard({super.key});

  @override
  State<TimerCard> createState() => _TimerCardState();
}

class _TimerCardState extends State<TimerCard> with WidgetsBindingObserver {
  // ─── ViewModels ────────────────────────────────────────────────────────────
  final locationViewModel = Get.find<LocationViewModel>();
  final attendanceViewModel = Get.find<AttendanceViewModel>();
  final attendanceOutViewModel = Get.find<AttendanceOutViewModel>();


  // Geofence violation tracker

  // ✅ MQTT Tracker
  final BackgroundTracker _bgTracker = BackgroundTracker();   // v7: no MQTT

  // ✅ Auto Location POST — har 5 min mein lat/lng server ko bhejta hai

  // ─── Location / Connectivity ───────────────────────────────────────────────
  final Connectivity _connectivity = Connectivity();
  late FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin;

  // ─── Method Channel (Native monitoring service) ────────────────────────────
  static const platform =
  MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');

  // ─── Timer state ───────────────────────────────────────────────────────────
  Timer? _shiftEndClockOutTimer; // ✅ NEW: Shift end auto clock-out
  Timer? _permissionCheckTimer;
  Timer? _localBackupTimer;
  Timer? _distanceUpdateTimer;
  Worker? _fcmRefreshWorker; // ✅ FCM: reacts to backend-data-changed refreshes
  StreamSubscription<Set<String>>? _wfRefreshSub;   // owner (17 Oct): site / shift changed by HR
  Timer? _autoLogoutTimer;

  // ── ✅ OVERTIME Auto Clock-Out Service ─────────────────────────────────────
  // Jab overtime=yes user shift end ke baad clock-in kare to yeh service
  // API se DAILY_OT_CAP fetch karke auto clock-out schedule karti hai.
  // Koi doosra logic touch nahi hota — sirf overtime session ke liye kaam karta hai.

  // ── Battery ────────────────────────────────────────────────────────────────
  final Battery _battery = Battery();
  bool _isCharging = false;
  Timer? _batteryTimer;

  bool _autoClockOutInProgress = false;
  bool _criticalEventProcessing = false;
  bool _isOnline = false;
  bool _isSyncing = false;

  // ── Pre-clock-in validation (checklist dialog) ──────────────────────────
  // When the checklist passed, the older inline gates below are skipped so
  // nothing is checked twice (no duplicate GPS fetches / dialogs).
  bool _preflightOk = false;
  double _preflightAccuracy = 999.0;

  DateTime? _localClockInTime;
  String _localElapsedTime = '00:00:00';
  // v10.10 (audit H11): the running time is its own small listenable — the 1-second tick used to
  // setState() the whole card (and Obx rebuilt it a second time) every second
  final RxString _elapsedRx = '00:00:00'.obs;
  int _earlierTodaySec = 0; // run 2 (F60): earlier sessions today
  int _sessionsToday = 1;
  final RxString _todayRx = ''.obs;   // "Today 3 h 56 m · 3 sessions"
  String? _autoOutLine;               // "Clocked out automatically at 2:15 PM (shift end)"
  // Contract (15 Oct): today from the server — /me/shift today's entry and /me/day/<companyToday>
  Map<String, dynamic>? _todayShift;          // null = no /me/shift copy → old cache
  Map<String, dynamic>? _serverDay;           // null = offline → phone ledger "(estimated)"
  DateTime? _serverDayAt;
  // 21 Oct: today's /me/day for the clocked-out summary — the live reply, else the kept copy (offline)
  Map<String, dynamic>? _summaryDay;
  Timer? _serverDayTimer;
  String _hm(DateTime d) => AppDateFmt.time(d);

  /// Contract (15 Oct): reads today's shift and today's day from the server (start, resume, 5 min).
  Future<void> _refreshServerToday() async {
    final shift = await WfToday.todayShift();
    final d = await WfToday.today();
    final kept = d == null ? await WfToday.cachedToday() : null;
    // Build 97 (A16 23 Nov, offline): read AFTER the waits above (up to 15 s each). Read before them,
    // the app opened after a background shift-end clock-out (2:30) kept the older 1:37 automatic
    // clock-out it had read first and wrote it over the 2:30 line the pending event had just set.
    String? localAutoOut;
    try { localAutoOut = (await SharedPreferences.getInstance()).getString(WfWorkedToday.kLastAutoOut); } catch (_) {}
    if (!mounted) return;
    _summaryDay = d?.day ?? kept?.day ?? _summaryDay;
    // 26 Oct (stale-data audit): the server said "no shift today" (fetch heard, no entry) → forget
    // yesterday's entry; offline (fetch failed) keeps what is shown
    final heard = WfToday.lastShiftFetchOk;
    setState(() {
      if (shift != null || heard) _todayShift = shift;
      if (d != null) {
        _serverDay = d.day;
        _serverDayAt = d.fetchedAt;
        // the server's last automatic clock-out today; the pref stays the offline fallback
        // Owner (10 Nov): the server's latest clock-out decides; a later user clock-out clears the line
        // Phone test 10 Nov: offline the kept copy is old — a newer automatic clock-out on the phone wins
        _autoOutLine = WfToday.autoOutLatest(d.day, localAutoOut, DateTime.now(), _hm);
      } else {
        _serverDay = null;
      }
    });
    _refreshCardShiftInfo(force: true);   // 21 Oct: the clocked-out summary from the server's sessions
    // F3: a fresh server day (never a kept copy) may hold the server's own clock-out for this session
    if (d != null && WfToday.cachedAtOf(d.day) == null) unawaited(_reconcileClockState(d.day));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // F3 (prod 4 Nov, MSFAB1 EMP-0007; owner: "both app and server should be on same page")
  // The card says "Clocked in", but a clock-out for its current clock-in already exists — this
  // phone's own clock-out row, or the server's closed session. Then the card shows clocked out.
  // Nothing is made or sent here: no clock-out, no time; the record that exists decides.
  // ══════════════════════════════════════════════════════════════════════════
  bool _reconciling = false;
  DateTime? _mismatchCheckAt;

  Future<void> _reconcileClockState([Map<String, dynamic>? freshServerDay]) async {
    if (_reconciling || !mounted || !attendanceViewModel.isClockedIn.value) return;
    if (_criticalEventProcessing || _autoClockOutInProgress || _clockBusy.value) return;
    _reconciling = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      // an automatic clock-out the card has not applied yet → the usual path (notice + its row)
      if ((prefs.getBool(KEY_HAS_CRITICAL_EVENT) ?? false) || (prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false)) {
        _checkAndProcessCriticalEvent();
        return;
      }
      final id = prefs.getString('currentAttendanceId') ?? prefs.getString('attendanceId') ?? '';
      if (id.isEmpty) return;
      String? why;
      try {
        if (await AttendanceOutRepository().getById(id) != null) why = 'this phone already holds its clock-out';
      } catch (_) {}
      if (why == null && freshServerDay != null) {
        final s = serverClosedSession(
          freshServerDay,
          sessionId: prefs.getString(WfApi.kSessionId) ?? prefs.getString('wf_session_in_$id'),
          clockIn: DateTime.tryParse(prefs.getString(prefClockInTime) ?? ''),
        );
        if (s != null) why = 'the server closed session ${s['id']} (${(s['out'] as Map)['reason'] ?? 'clock-out'})';
      }
      if (why == null) return;
      // the state may have moved while the checks ran (a tap, a new clock-in)
      await prefs.reload();
      final still = prefs.getString('currentAttendanceId') ?? prefs.getString('attendanceId') ?? '';
      if (!mounted || still != id || !attendanceViewModel.isClockedIn.value || _clockBusy.value) return;
      debugPrint('🧭 [F3] Clock-in $id shown as clocked out: $why');
      await attendanceViewModel.clearClockInState();   // stops the timer and tracking; sends nothing
      _localBackupTimer?.cancel();
      _localBackupTimer = null;
      _localClockInTime = null;
      _localElapsedTime = '00:00:00';
      _elapsedRx.value = '00:00:00';
      locationViewModel.isClockedIn.value = false;
      WfRecovery.stateMismatch.value = null;   // phone and server agree now
      if (mounted) setState(() {});
      _refreshCardShiftInfo(force: true);
    } finally {
      _reconciling = false;
    }
  }

  /// F3: the heartbeat said phone and server disagree → read the server's day (its record decides,
  /// never the notice itself). At most once a minute.
  void _onStateMismatch() {
    if (WfRecovery.stateMismatch.value == null || !mounted) return;
    final now = DateTime.now(), last = _mismatchCheckAt;
    if (last != null && now.difference(last).inSeconds < 60) return;
    _mismatchCheckAt = now;
    unawaited(_refreshServerToday());
  }
  Timer? _wallClockTimer;

  /// 26 Oct (stale-data audit): after midnight (company day) the kept /config is applied again for
  /// the new day — cached_entry_time / cached_end_time were yesterday's. Checked at most once a minute.
  DateTime? _dayCheckAt;
  void _followCompanyDay() {
    final now = DateTime.now(), last = _dayCheckAt;
    if (last != null && now.difference(last).inSeconds < 60 && !now.isBefore(last)) return;
    _dayCheckAt = now;
    WfConfig.followCompanyDay().then((changed) {
      if (changed && mounted) unawaited(_refreshServerToday());
    }).catchError((_) {});
  }

  /// 26 Oct (stale-data audit): before a clock-in is refused on the saved /config (no shift, after
  /// the shift end, too early, outside the site), the rules are re-read ONCE when online — HR may
  /// have changed them since. No delay offline; skipped when /config was confirmed < 60 s ago (so
  /// a refusal that just re-read it is not asked twice). True when a fresh copy was asked for.
  Future<bool> _freshenConfigBeforeRefusal() async {
    if (!_isOnline) return false;
    try {
      final at = await WfConfig.fetchedAt();
      if (at != null) {
        final age = DateTime.now().difference(at);
        if (!age.isNegative && age < const Duration(seconds: 60)) return false;
      }
      await WfConfig.load(force: true).timeout(const Duration(seconds: 8));
      return true;
    } catch (_) {
      return false;
    }
  }
  // v10.12 (P2 distance): today's live estimate on the card (null = hidden / clocked out)
  String? _liveKm;
  String? _liveKmNote;
  Future<void> _refreshLiveDistance() async {
    String? km, note;
    if (attendanceViewModel.isClockedIn.value) {
      final r = await LocationBulkTracker.sessionDistanceReport();
      if (r != null) {
        km = '${(r.countedM / 1000).toStringAsFixed(1)} km · phone estimate';   // D-127: the official figure comes from the server
        note = distanceReliabilityLine(jumpsExcluded: r.jumpsExcluded, uncertainM: r.uncertainM);
      }
    }
    if (mounted && (km != _liveKm || note != _liveKmNote)) setState(() { _liveKm = km; _liveKmNote = note; });
  }
  bool _onBreak = false;   // v10.10: the status chip says "On break" during a break

  double _currentDistance = 0.0;
  int _notificationId = 0;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;

  // ─── SharedPreferences Keys ───────────────────────────────────────────────
  static const String KEY_EVENT_TIMESTAMP = 'critical_event_timestamp';
  static const String KEY_EVENT_REASON = 'critical_event_reason';
  static const String KEY_EVENT_DISTANCE = 'critical_event_distance';
  static const String KEY_HAS_CRITICAL_EVENT = 'has_critical_event_pending';
  static const String KEY_EVENT_LATITUDE = 'critical_event_latitude';
  static const String KEY_EVENT_LONGITUDE = 'critical_event_longitude';
  static const String KEY_IS_TIMER_FROZEN = 'is_timer_frozen';
  static const String KEY_FROZEN_DISPLAY_TIME = 'frozen_display_time';
  static const String KEY_GPX_FILE_PATH = 'currentGpxFilePath';
  static const String KEY_PENDING_GPX_CLOSE = 'pending_gpx_close';

  // ══════════════════════════════════════════════════════════════════════════
  // LIFECYCLE
  // ══════════════════════════════════════════════════════════════════════════

  @override
  void initState() {
    super.initState();
    // v9.1: registered once in main.dart; never a second, route-bound copy
    WidgetsBinding.instance.addObserver(this);
    // v10.10 (found on a Samsung A17): when not clocked in the card shows the current time and the
    // shift ring — refreshed here, since the per-second tick only runs during a shift (H11)
    _refreshCardShiftInfo(force: true);
    _refreshLiveDistance();   // v10.12 (P2 distance)
    _refreshServerToday();    // Contract (15 Oct)
    WfApi.alreadyClosedSeen.addListener(_onAlreadyClosed);   // build 92
    WfOvertimeRules.afterShiftNote.addListener(_onAfterShiftNote);   // D-182
    // Owner (17 Oct): a site or shift changed by HR shows at once (push / heartbeat / refresh)
    _wfRefreshSub = WfRefresh.changes.listen((t) {
      if (mounted && WfRefresh.matches(t, const {'sites', 'shift', 'config'})) {
        unawaited(_onSitesChanged());
        unawaited(_refreshServerToday());   // 26 Oct (stale-data audit): today's /me/shift + /me/day too
      }
    });
    unawaited(_onSitesChanged());
    _serverDayTimer = Timer.periodic(const Duration(minutes: 5), (_) { if (mounted) _refreshServerToday(); });
    _wallClockTimer = Timer.periodic(const Duration(seconds: 20), (_) async {
      if (!mounted) return;
      _followCompanyDay();      // 26 Oct (stale-data audit): a new company day re-applies the shift
      _refreshCardShiftInfo();
      _refreshLiveDistance();   // v10.12 (P2 distance): rides the existing 20 s tick
      if (!attendanceViewModel.isClockedIn.value) { setState(() {}); return; }
      final p = await SharedPreferences.getInstance();
      final b = p.getBool('isOnBreak') ?? false;
      if (mounted && b != _onBreak) {
        setState(() => _onBreak = b);
      } else if (mounted && _cardOtEnd != null) {
        setState(() {});   // build 97: an overtime session's tile turns to "Overtime left" at its start and counts down
      }
    });

    _initializeUrgentNotifications();
    _initializeFromPersistentState();
    SyncController.init();
    _startAutoSyncMonitoring();
    _startDistanceUpdater();
    _scheduleShiftEndClockOut(); // ✅ NEW
    _applyTodayScheduleToCache(); // ✅ Day-wise shift schedule
    _startNativeMonitoringService();
 // ✅ Live employee data refresh every 5 s
    _startAutoLogoutPolling();
    _listenForFcmRefresh(); // ✅ FCM: real-time reschedule on backend change
    WfOvertimeRules.refused.addListener(_onClockInRefused);
    WfOvertimeRules.pendingRefused().then((v) { if (v != null) WfOvertimeRules.refused.value = v; });
    WfOvertimeRules.serverClosed.addListener(_onServerClosed);
    WfOvertimeRules.pendingServerClosed().then((v) { if (v != null) WfOvertimeRules.serverClosed.value = v; });
    WfRecovery.stateMismatch.addListener(_onStateMismatch);   // F3


    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkAndProcessCriticalEvent();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreEverything();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockBusy.dispose();
    WfOvertimeRules.refused.removeListener(_onClockInRefused);
    WfOvertimeRules.serverClosed.removeListener(_onServerClosed);
    WfRecovery.stateMismatch.removeListener(_onStateMismatch);
    WfApi.alreadyClosedSeen.removeListener(_onAlreadyClosed);
    WfOvertimeRules.afterShiftNote.removeListener(_onAfterShiftNote);
    _wallClockTimer?.cancel();
    _serverDayTimer?.cancel();
    _localBackupTimer?.cancel();
    WfSyncScheduler.unregister('home-card');
    _connectivitySubscription?.cancel();
    _distanceUpdateTimer?.cancel();
    _shiftEndClockOutTimer?.cancel(); // ✅ NEW: Shift end auto clock-out
    _permissionCheckTimer?.cancel();
    _fcmRefreshWorker?.dispose(); // ✅ FCM listener
    _wfRefreshSub?.cancel();
    _autoLogoutTimer?.cancel();
    // ✅ Stop auto location tracker
    // ✅ Stop battery monitoring
    _batteryTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    debugPrint('🔄 [LIFECYCLE] App state: $state');
    if (state == AppLifecycleState.resumed) {
      _checkAndProcessCriticalEvent();
      _restoreEverything();
      _refreshServerToday();   // Contract (15 Oct)
      _checkConnectivityAndSync();
      _drainBulkPendingNow('app-resumed'); // ✅ NEW: level-triggered bulk drain
      _scheduleShiftEndClockOut(); // ✅ NEW
      _applyTodayScheduleToCache(); // ✅ Day-wise shift schedule
      _startNativeMonitoringService();
    } else if (state == AppLifecycleState.paused) {
      debugPrint('✅ [LIFECYCLE] Paused - native service continues monitoring');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // NATIVE MONITORING SERVICE
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _startNativeMonitoringService() async {
    try {
      if (Platform.isAndroid ||
          Platform.isIOS) { // ✅ FIX: iOS native service must start too
        final bool result = await platform.invokeMethod('startMonitoring');
        debugPrint('✅ [NATIVE SERVICE] Started: $result');
      }
    } on MissingPluginException {
      debugPrint('ℹ️ [NATIVE SERVICE] Not implemented — skipping');
    } catch (e) {
      debugPrint('⚠️ [NATIVE SERVICE] Error starting: $e');
    }
  }

  Future<void> _stopNativeMonitoringService() async {
    try {
      if (Platform.isAndroid ||
          Platform.isIOS) { // ✅ FIX: iOS native service must stop too
        final bool result = await platform.invokeMethod('stopMonitoring');
        debugPrint('🛑 [NATIVE SERVICE] Stopped: $result');
      }
    } on MissingPluginException {
      debugPrint('ℹ️ [NATIVE SERVICE] Not implemented — skipping');
    } catch (e) {
      debugPrint('⚠️ [NATIVE SERVICE] Error stopping: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // NOTIFICATIONS
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _initializeUrgentNotifications() async {
    flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();

    const AndroidNotificationChannel urgentChannel = AndroidNotificationChannel(
      'urgent_auto_clockout_channel',
      'URGENT Auto Clockout Notifications',
      description: 'High-priority channel for auto clockout notifications',
      importance: Importance.max,
      enableVibration: true,
      playSound: true,
      enableLights: true,
      ledColor: Colors.red,
    );

    const AndroidInitializationSettings androidSettings =
    AndroidInitializationSettings('@mipmap/ic_launcher');

    const DarwinInitializationSettings iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    const InitializationSettings initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await flutterLocalNotificationsPlugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) async {
        debugPrint('Notification tapped: ${response.payload}');
        await openFromNotificationPayload(response.payload);   // audit (15 Oct)
      },
    );

    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(urgentChannel);

    // v10.12 (Pixel shift-end): the shift-end alarm channel is created by the native service
    // (LocationMonitorService, 'shift_end_alarm_channel_v2', USAGE_ALARM). The old Flutter
    // channel 'shift_end_alarm_channel' had notification audio attributes, and a channel cannot
    // be changed once created — creating the v2 id here could freeze it without the alarm usage.
  }

  Future<void> _showUrgentNotification({
    required String title,
    required String body,
    String? payload,
  }) async {
    _notificationId++;

    const AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      'urgent_auto_clockout_channel',
      'URGENT Auto Clockout Notifications',
      channelDescription: 'High-priority auto clockout notifications',
      importance: Importance.max,
      priority: Priority.high,
      enableVibration: true,
      playSound: true,
      category: AndroidNotificationCategory.alarm,
      visibility: NotificationVisibility.public,
      color: Colors.red,
      fullScreenIntent: true,
      autoCancel: true,
    );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );

    const NotificationDetails notificationDetails =
    NotificationDetails(android: androidDetails, iOS: iosDetails);

    // Prod (31 Oct, ERR-6R4ALM): with notifications turned off, iOS refuses (UNErrorDomain 2003).
    // The caller runs the automatic clock-out AFTER this, so a refused notification must never stop it;
    // the in-app banner below still shows.
    try {
      await flutterLocalNotificationsPlugin.show(
        _notificationId,
        title,
        body,
        notificationDetails,
        payload: payload,
      );
      debugPrint('🔔 [NOTIFICATION] Sent: $title');
    } catch (e) {
      debugPrint('🔔 [NOTIFICATION] Not shown (notifications off?): $e');
    }

    if (mounted) {
      AppToast.getSnackbar(
        title,
        body,
        snackPosition: SnackPosition.TOP,
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 5),
        icon: const Icon(Icons.warning, color: Colors.white),
      );
    }
  }

  // ✅ NEW: Shift End specific notification — device alarm sound + 1-min max vibration
  Future<void> _showShiftEndAlarmNotification({
    required String title,
    required String body,
    String? payload,
  }) async {
    _notificationId++;

    // Vibration pattern: wait 0ms, then vibrate 60,000ms (1 full minute)
    final vibPattern = Int64List.fromList([0, 60000]);

    final AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      // v10.12 (Pixel shift-end): the native alarm channel (alarm sound at alarm volume)
      'shift_end_alarm_channel_v2',
      'Shift End Alarm',
      channelDescription: 'Full device alarm for shift end auto clockout',
      audioAttributesUsage: AudioAttributesUsage.alarm,
      importance: Importance.max,
      priority: Priority.high,
      enableVibration: true,
      vibrationPattern: vibPattern,
      // ✅ 1-minute vibration
      sound: const UriAndroidNotificationSound( // ✅ Device alarm sound
          'content://settings/system/alarm_alert'),
      playSound: true,
      category: AndroidNotificationCategory.alarm,
      visibility: NotificationVisibility.public,
      color: Colors.red,
      fullScreenIntent: true,
      autoCancel: true,
      // v10.12 (Pixel shift-end): FLAG_INSISTENT (4) — rings until the notification is opened
      additionalFlags: Int32List.fromList(<int>[4]),
    );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.critical,
    );

    final NotificationDetails notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    _shiftEndAlarmId = _notificationId;   // v10.12 (Pixel shift-end): silenced when the app opens
    // Prod (31 Oct, ERR-6R4ALM): a refused notification (turned off on the phone) must never stop
    // the automatic clock-out that runs after it; the in-app banner below still shows.
    try {
      await flutterLocalNotificationsPlugin.show(
        _notificationId,
        title,
        body,
        notificationDetails,
        payload: payload,
      );
    } catch (e) {
      debugPrint('⏰ [SHIFT END ALARM] Not shown (notifications off?): $e');
    }
    // Field test (F81): reported like the native alarm (NotificationApiLogger → NOTIFICATION_SHOWN)
    unawaited(WfApi.eventPostQueued('NOTIFICATION_SHOWN', {'title': title}));

    debugPrint(
        '⏰ [SHIFT END ALARM] Sent with device alarm sound + 60s vibration: $title');

    if (mounted) {
      AppToast.getSnackbar(
        title,
        body,
        snackPosition: SnackPosition.TOP,
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 5),
        icon: const Icon(Icons.alarm, color: Colors.white),
      );
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CRITICAL EVENT HANDLING
  // ══════════════════════════════════════════════════════════════════════════

  /// v10.12 (Pixel shift-end): opening the app stops the insistent shift-end alarm
  /// (the native one is id 9999, LocationMonitorService.showCriticalNotification).
  int? _shiftEndAlarmId;
  Future<void> _silenceShiftEndAlarm() async {
    try {
      await flutterLocalNotificationsPlugin.cancel(9999);
      final id = _shiftEndAlarmId;
      if (id != null) await flutterLocalNotificationsPlugin.cancel(id);
      _shiftEndAlarmId = null;
    } catch (_) {}
  }

  /// Build 92 (prod 12 Nov, INDUG1 EMP-0004): a late clock-out came back ALREADY_CLOCKED_OUT —
  /// the server's day is read again, and a session still open there (e.g. a newer clock-in the
  /// phone lost) is offered at once ("Continue").
  /// D-182 (§38): a clock-in after the shift end was accepted as overtime — say it needs approval.
  void _onAfterShiftNote() {
    final note = WfOvertimeRules.afterShiftNote.value;
    if (!mounted || note == null) return;
    WfOvertimeRules.afterShiftNote.value = null;
    // Build 94 (Pixel 14 Nov): the clock-in success toast came right after and replaced this note.
    // It waits until that toast is over.
    debugPrint('🕒 [D-182] overtime note: $note');
    Future.delayed(const Duration(seconds: 4), () {
      if (!mounted) return;
      AppToast.getSnackbar('Overtime', note,
          snackPosition: SnackPosition.TOP, duration: const Duration(seconds: 8),
          icon: const Icon(Icons.more_time_rounded, color: Colors.white));
    });
  }

  void _onAlreadyClosed() {
    if (!mounted) return;
    unawaited(_refreshServerToday());
    if (!attendanceViewModel.isClockedIn.value) {
      unawaited(SessionRecoveryDialog.checkAndShow(context, force: true));
    }
  }

  Future<void> _checkAndProcessCriticalEvent() async {
    // Field test (F78): only an employee who OPENED the app silences the alarm
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) unawaited(_silenceShiftEndAlarm());
    // v10.6 (audit 4): one clock-out at a time — the automatic clock-out and the native
    // service's critical event never both write one
    if (_criticalEventProcessing || _autoClockOutInProgress) return;
    _criticalEventProcessing = true;
    try {
      SharedPreferences prefs = await SharedPreferences.getInstance();
      // ✅ FIX: Force a fresh read from disk. Flutter's SharedPreferences maintains a
      // Dart-side in-memory cache that is NOT updated when the Kotlin background service
      // writes to the same SharedPreferences file while the app is backgrounded or killed.
      // Without reload(), every read below returns stale values (e.g. isClockedIn=true,
      // isTimerFrozen=false) and the critical event is silently skipped — leaving the
      // timer card stuck showing "clocked in" (trigger = 1) until the notification is
      // manually dismissed (which triggers a lifecycle event that eventually refreshes state).
      await prefs.reload();
      bool hasCriticalEvent = prefs.getBool(KEY_HAS_CRITICAL_EVENT) ?? false;
      bool isTimerFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;
      String? bgPayloadStr = prefs.getString('bg_clockout_payload');

      if (!hasCriticalEvent &&
          !isTimerFrozen &&
          (bgPayloadStr == null || bgPayloadStr.isEmpty)) {
        return;
      }

      debugPrint('🚨 [CRITICAL EVENT] Found pending event on startup');

      // Build 92 (prod 12 Nov, INDUG1 EMP-0004): an automatic clock-out left from an OLDER session
      // (e.g. yesterday's shift end, written while the app was closed or being updated) closes
      // that session only — sent with its own id and time. The session the phone shows now and the
      // card are never touched; one without a clock-in id goes to HR instead of being guessed.
      if (hasCriticalEvent) {
        Map<String, dynamic> fd = const {};
        try { fd = Map<String, dynamic>.from(jsonDecode(prefs.getString('fastClockOutData') ?? '{}') as Map); } catch (_) {}
        final eventId = '${fd['fast_attendanceId'] ?? ''}'.trim();
        final action = WfNativeClockOut.leftoverAction(eventId, WfNativeClockOut.currentIdOf(prefs));
        if (action != 'current') {
          debugPrint('🚨 [CRITICAL EVENT] $action automatic clock-out ($eventId) — current session kept');
          if (action == 'unmatched') {
            await WfNativeClockOut.reportUnmatched(prefs, fd);
          } else {
            await WfNativeClockOut.flushInBackground();   // makes and sends the older session's row
            await prefs.reload();
            try {
              if (await AttendanceOutRepository().getById(eventId) != null) await WfNativeClockOut.clearPending(prefs);
            } catch (_) {}
          }
          await prefs.remove(KEY_IS_TIMER_FROZEN);
          unawaited(_refreshServerToday());
          return;
        }
      }

      _localElapsedTime = '00:00:00';
      _elapsedRx.value = '00:00:00';
      attendanceViewModel.elapsedTime.value = '00:00:00';
      attendanceViewModel.isClockedIn.value = false;
      locationViewModel.isClockedIn.value = false;
      _localBackupTimer?.cancel();
      _localBackupTimer = null;
      if (mounted) setState(() {});

      String? eventTimeStr = prefs.getString(KEY_EVENT_TIMESTAMP);
      String? eventReason = prefs.getString(KEY_EVENT_REASON);
      double? eventDistance = prefs.getDouble(KEY_EVENT_DISTANCE);
      double? eventLat = prefs.getDouble(KEY_EVENT_LATITUDE);
      double? eventLng = prefs.getDouble(KEY_EVENT_LONGITUDE);

      if (eventTimeStr != null) {
        // v10.6 (audit 2): the native service's UTC instant first (local text from older builds)
        DateTime eventTime = WfApi.atUtcOf({'at_utc': prefs.getString('event_at_utc')}) ?? DateTime.parse(eventTimeStr);
        debugPrint(
            '🚨 [CRITICAL EVENT] Occurred at: $eventTime, Reason: $eventReason');
        // Owner (15 Oct): said on the home card for the rest of the day
        await WfWorkedToday.noteAutoOut(prefs, eventTime.toLocal(), eventReason ?? '');
        _autoOutLine = WfWorkedToday.autoOutLine(prefs.getString(WfWorkedToday.kLastAutoOut), DateTime.now(), (d) => AppDateFmt.time(d));
        unawaited(_refreshServerToday());   // Contract (15 Oct): the server's version once it has it

        AppToast.getSnackbar(
          'Automatically clocked out',
          'Event: ${_getReasonMessage(
              eventReason ?? 'unknown')}\nTime: ${AppDateFmt.time(eventTime)}',
          snackPosition: SnackPosition.TOP,
          backgroundColor: Colors.orange.shade700,
          colorText: Colors.white,
          duration: const Duration(seconds: 5),
          icon: const Icon(Icons.warning, color: Colors.white),
        );

        await _syncCriticalEventData(
          eventTime: eventTime,
          reason: eventReason ?? 'unknown',
          distance: eventDistance ?? 0.0,
          latitude: eventLat ?? 0.0,
          longitude: eventLng ?? 0.0,
        );

        _triggerAutoSync();
      }

      // ✅ FIX: Always run cleanup regardless of eventTimeStr.
      // If Kotlin writes isFrozen=true but process dies before writing timestamp,
      // eventTimeStr is null — without this, KEY_IS_TIMER_FROZEN is never cleared
      // and notification 9999 stays stuck in the tray permanently.
      await _clearCriticalEventData();
      await prefs.remove('bg_clockout_payload');
      // v10.12 (Pixel shift-end): an automatic clock-out made by the native service ends
      // tracking here too — the "Shift Active" service, live feed and break flags stayed on.
      try { await markClockedOut(prefs); } catch (_) {}
      // ✅ FIX: Dismiss the Kotlin-side auto-clockout notification (hardcoded ID 9999
      // in LocationMonitorService.showCriticalNotification). Without this, the
      // notification stays in the tray even after the event is fully processed,
      // causing a confusing UX where the trigger appears stuck at 1 while the
      // notification is visible.
      // Field test (F78): only when the employee has the app OPEN. Processed in the background
      // (screen off, app alive), this cancelled the insistent shift-end alarm 2 s after it rang;
      // the alarm stops when the app is opened (_silenceShiftEndAlarm on resume) or tapped.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        try {
          await flutterLocalNotificationsPlugin.cancel(9999);
        } catch (_) {}
      }
    } finally {
      _criticalEventProcessing = false;
    }
  }


  Future<void> _syncCriticalEventData({
    required DateTime eventTime,
    required String reason,
    required double distance,
    required double latitude,
    required double longitude,
  }) async {
    try {
      SharedPreferences prefs = await SharedPreferences.getInstance();
      final String empId = _safePrefsString(prefs, 'emp_id');

      await prefs.setString('fastClockOutTime', eventTime.toIso8601String());
      await prefs.setDouble('fastClockOutDistance', distance);
      await prefs.setString('fastClockOutReason', reason);
      await prefs.setBool('hasFastClockOutData', true);
      await prefs.setBool('clockOutPending', true);
      await prefs.setString(
          'pendingGpxDate', DateFormat('dd-MM-yyyy').format(eventTime));

      await attendanceOutViewModel.fastSaveAttendanceOut(
        empId: empId,
        clockOutTime: eventTime,
        totalDistance: distance,
        isAuto: true,
        reason: reason,
      );
      unawaited(_openPostShiftSelfie(eventTime));   // §30.5: after every clock-out

      debugPrint(
          '✅ [SYNC] Critical event data saved. empId=$empId, timestamp=$eventTime');
      _triggerAutoSync();
    } catch (e) {
      debugPrint('❌ [SYNC] Error: $e');
    }
  }

  Future<void> _saveCriticalEventData({
    required DateTime eventTime,
    required String reason,
    required double distance,
    required double latitude,
    required double longitude,
  }) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String elapsedAtEvent = _localElapsedTime;

    await prefs.setBool(KEY_HAS_CRITICAL_EVENT, true);
    await prefs.setBool(KEY_IS_TIMER_FROZEN, true);
    await prefs.setString(KEY_EVENT_TIMESTAMP, eventTime.toIso8601String());
    await prefs.setString(KEY_EVENT_REASON, reason);
    await prefs.setDouble(KEY_EVENT_DISTANCE, distance);
    await prefs.setDouble(KEY_EVENT_LATITUDE, latitude);
    await prefs.setDouble(KEY_EVENT_LONGITUDE, longitude);
    await prefs.setString(KEY_FROZEN_DISPLAY_TIME, '00:00:00');
    await prefs.setBool(KEY_PENDING_GPX_CLOSE, true);

    String? gpxPath = prefs.getString(KEY_GPX_FILE_PATH);
    if (gpxPath != null) {
      await prefs.setString('event_gpx_file_path', gpxPath);
    }

    await prefs.setString('fastClockOutTime', eventTime.toIso8601String());
    await prefs.setDouble('fastClockOutDistance', distance);
    await prefs.setString('fastClockOutReason', reason);
    await prefs.setBool('hasFastClockOutData', true);
    await prefs.setBool('clockOutPending', true);
    await markClockedOut(prefs);   // v9.5: all flags + native service

    await prefs.setString(
        'bg_clockout_payload',
        '{"timestamp":"${eventTime.toIso8601String()}","reason":"$reason",'
            '"elapsed_at_event":"$elapsedAtEvent","distance":$distance,'
            '"latitude":$latitude,"longitude":$longitude,"source":"flutter_foreground"}');

    debugPrint('💾 [CRITICAL EVENT] Saved at: $eventTime, reason: $reason');
  }

  Future<void> _clearCriticalEventData() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(KEY_HAS_CRITICAL_EVENT);
    await prefs.remove(KEY_EVENT_TIMESTAMP);
    await prefs.remove('event_at_utc');   // v10.6
    await prefs.remove(KEY_EVENT_REASON);
    await prefs.remove(KEY_EVENT_DISTANCE);
    await prefs.remove(KEY_EVENT_LATITUDE);
    await prefs.remove(KEY_EVENT_LONGITUDE);
    // ✅ FIX: KEY_IS_TIMER_FROZEN was never removed here. After the critical event
    // is processed, the frozen flag must be cleared so that:
    //   • _restoreEverything() falls through to the isClockedIn=false branch (correct)
    //   • _scheduleShiftEndClockOut() timer doesn't re-call _checkAndProcessCriticalEvent()
    //     on every 5-second tick after the event has already been handled.
    await prefs.remove(KEY_IS_TIMER_FROZEN);
    debugPrint('🧹 [CLEAR] Critical event data cleared');
  }

  void _startPermissionMonitoring() {
    _permissionCheckTimer?.cancel();
    _permissionCheckTimer = null;

    // v10.10 (audit H12): every 10 s (was 2 s) — the native service catches location-off at once
    // through its MODE_CHANGED receiver; this is the in-app backup
    _permissionCheckTimer =
        Timer.periodic(const Duration(seconds: 10), (timer) async {
          if (!mounted) { timer.cancel(); return; }
          SharedPreferences prefs = await SharedPreferences.getInstance();
          bool isFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;
          if (isFrozen) {
            timer.cancel();
            return;
          }

          if (!attendanceViewModel.isClockedIn.value) return;

          bool locationEnabled = await attendanceViewModel
              .isLocationAvailable();
          // Owner 5 Nov: location OFF = immediate automatic clock-out (no grace), dated when it
          // went off (the native service's stamp, else now). A missing GPS fix is not "off".
          if (locationEnabled) {
            await prefs.remove(kLocOffSince);
          }
          if (!locationEnabled) {
            await prefs.reload();
            final now = DateTime.now();
            final since = locOffAt(prefs.getInt(kLocOffSince), DateTime.tryParse(prefs.getString('clockInTime') ?? ''), now);
            await prefs.remove(kLocOffSince);
            debugPrint('📍 [MONITOR] Location OFF - immediate auto clockout');

            DateTime eventTime = DateTime.fromMillisecondsSinceEpoch(since);
            double currentDist = await _getCurrentDistance();
            double lat = locationViewModel.globalLatitude1.value;
            double lng = locationViewModel.globalLongitude1.value;

            await _saveCriticalEventData(
              eventTime: eventTime,
              reason: 'System Location - Off Clockout',
              distance: currentDist,
              latitude: lat,
              longitude: lng,
            );

            await _showUrgentNotification(
              title: 'Clocked out: location turned off',
              body: 'You were clocked out because location was turned off. Clock in again.',   // owner 5 Nov
              payload: 'System Clock out - Location Off',
            );

            await _handleAutoClockOut(
              reason: 'System Clock out - Location Off',
              eventTime: eventTime,
            );
            return;
          }
        });
  }


  /// Returns today's schedule map from [cached_shift_schedule], or null if absent/unparseable.
  Map<String, dynamic>? _getTodayShiftSchedule(SharedPreferences prefs) {
    try {
      final String? scheduleJson = prefs.getString('cached_shift_schedule');
      if (scheduleJson == null || scheduleJson.isEmpty) return null;
      final dynamic decoded = jsonDecode(scheduleJson);
      if (decoded is! Map<String, dynamic>) return null;
      // Contract (15 Oct): the company's day (server time), not the phone's
      final String dayName = DateFormat('EEEE').format(
          WfToday.lastCompanyToday ?? DateTime.now()); // "Monday", etc.
      final dynamic dayData = decoded[dayName];
      if (dayData == null || dayData is! Map<String, dynamic>) return null;
      return dayData;
    } catch (e) {
      debugPrint('⚠️ [SHIFT SCHEDULE] Parse error: $e');
      return null;
    }
  }

  /// Reads today's schedule entry from [cached_shift_schedule] and writes today's
  /// start/end times into [cached_entry_time] / [cached_end_time] so ALL existing
  /// logic (before-shift check, shift-end alarm, auto clockout, Kotlin service)
  /// automatically uses the correct times for today's day of week.
  ///
  /// Also sets [cached_shift_type] from SPANS_MIDNIGHT (avoids recalculation).
  /// Also sets [cached_is_working_day] so non-working day block works in _isBeforeShiftBlocked().
  ///
  /// NO-OP if [cached_shift_schedule] is absent (old API / offline / no shift assigned).
  Future<void> _applyTodayScheduleToCache() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      // v10.10 (night shifts): the shift RUNNING now from /config shifts[] (it includes
      // yesterday's), not the phone's weekday — after midnight on a 22:00–06:00 shift the weekday
      // is already the next day.
      final cfg = await WfConfig.cached();
      final running = WfShiftClock.runningShift(DateTime.now(), (cfg?['shifts'] as List?) ?? const []);
      if (running != null) {
        final st = DateTime.tryParse('${running['start'] ?? ''}')?.toLocal();
        final en = DateTime.tryParse('${running['end'] ?? ''}')?.toLocal();
        if ((running['kind'] ?? 'workday').toString() != 'workday' || st == null || en == null) {
          await prefs.setString('cached_end_time', '');
          await prefs.setString('cached_entry_time', '');
          return;
        }
        await prefs.setString('cached_entry_time', DateFormat('HH:mm').format(st));
        await prefs.setString('cached_end_time', DateFormat('HH:mm').format(en));
        await prefs.setString('cached_shift_type', running['spansMidnight'] == true ? 'Night Shift' : 'Day Shift');
        return;
      }
      final Map<String, dynamic>? todayData = _getTodayShiftSchedule(prefs);
      if (todayData == null) {
        debugPrint(
            '📅 [SHIFT SCHEDULE] No cached_shift_schedule — existing cache unchanged');
        return;
      }

      final String working = (todayData['working']?.toString() ?? 'Yes').trim();
      final String startTime = (todayData['start_time']?.toString() ?? '')
          .trim();
      final String endTime = (todayData['end_time']?.toString() ?? '').trim();
      final String spansMidnight = (todayData['spans_midnight']?.toString() ??
          'No').trim();
      final bool isWorking = working.toLowerCase() != 'no';

      // ✅ Non-working day ya null/empty times → purani API wali values as-is rehne do
      if (!isWorking || startTime.isEmpty || endTime.isEmpty) {
        // v10.5 (audit 11): no shift today → no shift times (yesterday's end time used to stay
        // and drive the shift-end checks on a day off)
        await prefs.setString('cached_end_time', '');
        await prefs.setString('cached_entry_time', '');
        debugPrint('📅 [SHIFT SCHEDULE] No shift today — shift times cleared');
        return;
      }

      // Working day with valid times → apply to cache
      await prefs.setString('cached_entry_time', startTime);
      await prefs.setString('cached_end_time', endTime);

      // SPANS_MIDNIGHT directly from DB → set shift type without recalculating
      final String shiftType =
      spansMidnight.toLowerCase() == 'yes' ? 'Night Shift' : 'Day Shift';
      await prefs.setString('cached_shift_type', shiftType);

      debugPrint(
          '📅 [SHIFT SCHEDULE] Applied: start=$startTime  end=$endTime  shiftType=$shiftType');
    } catch (e) {
      debugPrint('⚠️ [SHIFT SCHEDULE] Apply error: $e');
    }
  }



  // ══════════════════════════════════════════════════════════════════════════
  // SHIFT END AUTO CLOCKOUT  ✅ NEW
  // Reads END_TIME set during login (cached_end_time in SharedPreferences).
  // Schedules a one-shot Timer that fires when device clock reaches that time.
  // Works in foreground. Native LocationMonitorService handles background /
  // app-killed cases using the same SharedPreferences key (flutter.cached_end_time).
  // Reason stored: "shift_end_auto"
  // ══════════════════════════════════════════════════════════════════════════

  List<int>? _parseTimeTo24h(String raw) {
    try {
      final String upper = raw.trim().toUpperCase();
      final bool isPM = upper.contains('PM');
      final bool isAM = upper.contains('AM');

      // Strip AM/PM and any trailing whitespace
      final String cleaned = upper
          .replaceAll('PM', '')
          .replaceAll('AM', '')
          .trim();

      final List<String> parts = cleaned.split(':');
      if (parts.length < 2) return null;

      int? hour = int.tryParse(parts[0].trim());
      // parts[1] may be "33" or "33 " — take only digits
      int? minute = int.tryParse(parts[1].trim().split(RegExp(r'\s+'))[0]);

      if (hour == null || minute == null) return null;

      // Convert 12-hour → 24-hour
      if (isPM && hour != 12) hour += 12;
      if (isAM && hour == 12) hour = 0;

      return [hour, minute];
    } catch (e) {
      debugPrint('⚠️ [PARSE TIME] Error: $e  raw="$raw"');
      return null;
    }
  }

  /// v10.5 (audit 11): the ONE automatic clock-out — at the deadline from /config
  /// (`autoClockOut` + `shifts[]`, WfShiftClock): shift end and/or the most hours a session may
  /// stay open. Night shifts end at their real end (next morning); a clock-in after the shift
  /// ended (overtime) has no shift-end deadline. Replaces the 23:58 timers and the
  /// cached_end_time wall-clock poll (which also fired 5 s after an overtime clock-in).
  void _scheduleShiftEndClockOut() {
    if (!attendanceViewModel.isClockedIn.value) {
      _shiftEndClockOutTimer?.cancel();
      return;
    }
    unawaited(WfShiftClock.arm());   // stored for the native service too
    // prod test (19 Oct): started 3x at once — the poll reads the stored deadline on every tick,
    // so a running poll is kept (re-arming above is enough)
    if (_shiftEndClockOutTimer?.isActive ?? false) return;

    bool fired = false;
    _shiftEndClockOutTimer = Timer.periodic(const Duration(seconds: 15), (timer) async {
      if (!mounted) { timer.cancel(); return; }   // v10.10 (audit H12): the native alarm owns it when the card is gone
      if (fired) {
        timer.cancel();
        return;
      }
      final p = await SharedPreferences.getInstance();
      await p.reload();
      if (p.getBool(KEY_IS_TIMER_FROZEN) ?? false) {
        // the native service reached the deadline first: its critical event is the clock-out
        fired = true;
        timer.cancel();
        if (mounted) _checkAndProcessCriticalEvent();
        return;
      }
      if (!attendanceViewModel.isClockedIn.value) {
        timer.cancel();
        return;
      }
      final d = await WfShiftClock.stored();
      if (d == null || DateTime.now().isBefore(d.at)) return;

      fired = true;
      timer.cancel();
      final bool atShiftEnd = d.reason == WfShiftClock.shiftEndReason;
      final bool overtimeEnd = d.reason == WfOvertimeRules.overtimeReason;
      debugPrint('⏰ [AUTO CLOCK-OUT] deadline ${d.at} reached (${d.reason})');
      // the clock-out carries the deadline itself (a late tick never adds time)
      final DateTime eventTime = d.at;
      final double currentDist = await _getCurrentDistance();
      // 16 Oct (EMP-0009): the native service may have reached the same deadline while this tick
      // was running — then ITS event is the clock-out, never a second one from here
      await p.reload();
      if ((p.getBool(KEY_IS_TIMER_FROZEN) ?? false) || (p.getBool(KEY_HAS_CRITICAL_EVENT) ?? false)) {
        if (mounted) _checkAndProcessCriticalEvent();
        return;
      }
      await _saveCriticalEventData(
        eventTime: eventTime,
        reason: d.reason,
        distance: currentDist,
        latitude: locationViewModel.globalLatitude1.value,
        longitude: locationViewModel.globalLongitude1.value,
      );
      await _showShiftEndAlarmNotification(
        title: atShiftEnd ? 'Shift ended — clocked out automatically' : overtimeEnd ? 'Overtime ended' : 'Clocked out automatically',
        body: atShiftEnd
            ? 'You have been automatically clocked out at shift end (${DateFormat('hh:mm a').format(eventTime)})'
            : overtimeEnd
                ? 'Your overtime period has ended. Auto clock-out triggered.'
                : 'Your session reached the most hours allowed and was closed at ${DateFormat('hh:mm a').format(eventTime)}',
        payload: d.reason,
      );
      await _handleAutoClockOut(reason: d.reason, eventTime: eventTime);
    });
    debugPrint('⏰ [AUTO CLOCK-OUT] deadline poll started (every 15 s)');
  }

  /// §30.5 (owner 16 Oct): the clockout_selfie policy applies after EVERY clock-out — the
  /// employee's own, shift end, overtime end or SESSION_CLOSED. The window starts at [at]; the
  /// service shows nothing when the policy is off.
  Future<void> _openPostShiftSelfie(DateTime at) async {
    try {
      final sp = await SharedPreferences.getInstance();
      if (sp.getString(SelfieNotificationPolicyService.kPostShiftFrom) == at.toIso8601String()) return;
      await sp.setString(SelfieNotificationPolicyService.kPostShiftFrom, at.toIso8601String());
      _initializeSelfieServiceAfterShiftEnd();
    } catch (e) {
      debugPrint('⚠️ [POST-SHIFT SELFIE] $e');
    }
  }

  // ── Selfie service: shift end ke baad grace window aur notifications activate karo ──────────
  // Foreground (timer fire), background (app resume), aur app-killed (cold start) — teeno cases.
  void _initializeSelfieServiceAfterShiftEnd() {
    Future.microtask(() async {
      try {
        final prefs = await SharedPreferences.getInstance();

        // ✅ FIX: Match EXACTLY the same key resolution home_screen._loadUserData uses.
        // home_screen tries 'emp_id' first, then falls back to 'userId'.
        // home_screen tries 'company_code' for companyCode.
        String empId = (prefs.get('emp_id') ?? '').toString().trim();
        if (empId.isEmpty) {
          empId = (prefs.get('userId') ?? '').toString().trim();
          debugPrint(
              '📸 [SELFIE INIT] emp_id empty — fell back to userId="$empId"');
        }

        // ✅ FIX: Try multiple keys for companyCode (prefCompanyCode may differ from 'company_code')
        String companyCode = (prefs.get('company_code') ?? '')
            .toString()
            .trim();
        if (companyCode.isEmpty) {
          companyCode = (prefs.get(prefCompanyCode) ?? '').toString().trim();
          debugPrint(
              '📸 [SELFIE INIT] company_code empty — fell back to prefCompanyCode key="$prefCompanyCode" value="$companyCode"');
        }
        if (companyCode.isEmpty) {
          companyCode = (prefs.get('companyCode') ?? '').toString().trim();
        }

        debugPrint('');
        debugPrint('══════════════════════════════════════════════════════');
        debugPrint('📸 [SELFIE INIT] ===== START =====');
        debugPrint(
            '📸 [SELFIE INIT] empId="$empId"  companyCode="$companyCode"');

        if (empId.isEmpty || companyCode.isEmpty) {
          debugPrint('❌ [SELFIE INIT] empId or companyCode is EMPTY');
          debugPrint('══════════════════════════════════════════════════════');
          return;
        }

        final bool isRegistered = Get.isRegistered<
            SelfieNotificationPolicyService>();
        debugPrint(
            '📸 [SELFIE INIT] Service already registered = $isRegistered');

        if (!isRegistered) {
          debugPrint(
              '⚠️ [SELFIE INIT] NOT registered — registering now with Get.put...');
          Get.put(SelfieNotificationPolicyService(), permanent: true);
          await Future.delayed(const Duration(milliseconds: 200));
          debugPrint('✅ [SELFIE INIT] Service registered');
        }

        debugPrint(
            '📸 [SELFIE INIT] isButtonEnabled BEFORE = ${SelfieNotificationPolicyService
                .to.isButtonEnabled.value}');
        debugPrint(
            '📸 [SELFIE INIT] graceSecondsLeft BEFORE = ${SelfieNotificationPolicyService
                .to.graceSecondsLeft.value}');
        debugPrint(
            '📸 [SELFIE INIT] isFetching BEFORE = ${SelfieNotificationPolicyService
                .to.isFetching.value}');

        await SelfieNotificationPolicyService.to.initialize(empId, companyCode);

        debugPrint(
            '📸 [SELFIE INIT] isButtonEnabled AFTER  = ${SelfieNotificationPolicyService
                .to.isButtonEnabled.value}');
        debugPrint(
            '📸 [SELFIE INIT] graceSecondsLeft AFTER  = ${SelfieNotificationPolicyService
                .to.graceSecondsLeft.value}');

        // ── IntervalSelfieService — register & initialize ──────────────────
        debugPrint('');
        debugPrint(
            '📸 [INTERVAL SELFIE INIT] Registering IntervalSelfieService...');
        if (!Get.isRegistered<IntervalSelfieService>()) {
          Get.put(IntervalSelfieService(), permanent: true);
          debugPrint('📸 [INTERVAL SELFIE INIT] ✅ Get.put done');
        } else {
          debugPrint('📸 [INTERVAL SELFIE INIT] Already registered — reusing');
        }
        await IntervalSelfieService.to.initialize(empId, companyCode);
        await IntervalSelfieService.to.checkPendingOnResume();
        debugPrint('📸 [INTERVAL SELFIE INIT] ✅ initialize() done');

        debugPrint('✅ [SELFIE INIT] ===== DONE =====');
        debugPrint('══════════════════════════════════════════════════════');
        debugPrint('');
      } catch (e, stack) {
        debugPrint('❌ [SELFIE INIT] EXCEPTION: $e');
        debugPrint('❌ [SELFIE INIT] Stack: $stack');
      }
    });
  }

  // 16 Oct rules: a clock-in sent later was stored but refused (overtime not allowed) → close the
  // local session if it is still open and show the server's message.
  bool _refusalShowing = false;
  Future<void> _onClockInRefused() async {
    final v = WfOvertimeRules.refused.value;
    if (v == null || _refusalShowing || !mounted) return;
    _refusalShowing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final openId = prefs.getString('attendanceId') ?? '';
      if (attendanceViewModel.isClockedIn.value && (openId.isEmpty || openId == v['attendanceId'])) {
        await _handleAutoClockOut(reason: 'Clock-in refused by server');
      }
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AppDialog(
            icon: Icons.block_rounded,
            tone: ChipTone.danger,
            title: 'Clock-in not accepted',
            // owner (19 Oct, errors): the server's words only when plain
            message: WfErrors.safeText('${v['message'] ?? ''}') ? '${v['message']}' : 'The server did not accept this clock-in.',
            actions: [
              AppButton(label: 'OK', kind: AppButtonKind.secondary, height: 48,
                  onPressed: () => Navigator.of(ctx).pop()),
            ],
          ),
        );
      }
      await WfOvertimeRules.clearRefused();
    } finally {
      _refusalShowing = false;
    }
  }

  // 16 Oct (SESSION_CLOSED): the server closed the open session at shift end → stop tracking and
  // close it locally at the server's time; the local row is never sent (WfOvertimeRules).
  Future<void> _onServerClosed() async {
    final v = WfOvertimeRules.serverClosed.value;
    if (v == null || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    final mine = prefs.getString(WfApi.kSessionId) ?? '';
    final at = DateTime.tryParse(v['at'] ?? '')?.toLocal();
    if (attendanceViewModel.isClockedIn.value && at != null &&
        ((v['sessionId'] ?? '').isEmpty || mine.isEmpty || mine == v['sessionId'])) {
      await _handleAutoClockOut(reason: WfOvertimeRules.serverClosedReason, eventTime: at);
      if (mounted) {
        AppToast.getSnackbar('Clocked out by the server',
            'Your shift ended and the phone had not clocked out, so the server closed your session.',
            snackPosition: SnackPosition.TOP, duration: const Duration(seconds: 6));
      }
    }
    await WfOvertimeRules.clearServerClosed();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // AUTO CLOCKOUT HANDLER
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _handleAutoClockOut({
    required String reason,
    DateTime? eventTime,
  }) async {
    if (_autoClockOutInProgress || _criticalEventProcessing || !attendanceViewModel.isClockedIn.value) {
      return;
    }
    _autoClockOutInProgress = true;

    DateTime clockOutTime = eventTime ?? DateTime.now();
    double finalLat = locationViewModel.globalLatitude1.value;
    double finalLng = locationViewModel.globalLongitude1.value;

    debugPrint('⚡ [AUTO CLOCKOUT] Reason: $reason at $clockOutTime');

    try {
      _localBackupTimer?.cancel();
      _shiftEndClockOutTimer?.cancel(); // ✅ NEW: Shift end auto clock-out
      _permissionCheckTimer?.cancel();
      // ✅ Stop auto location POST tracker
  
      // ✅ Stop bulk GPS tracker and flush remaining buffered records
      // ✅ FIX: await kiya — pehle sab SQLite records server ko sync hon, phir aage
      await LocationBulkTracker.instance.stopAndFlush();

      // ✅ Stop battery monitoring
      _batteryTimer?.cancel();
      _batteryTimer = null;

      await _stopNativeMonitoringService();

      // v10.5 (audit 12): the session distance from the one tracker's points
      await locationViewModel.onClockOut();
      final double finalDistance = locationViewModel.totalDistance.value;

      SharedPreferences prefs = await SharedPreferences.getInstance();
      await _rememberTodaySession(prefs, _localClockInTime, clockOutTime);   // Run 1 (A10)
      await markClockedOut(prefs);   // v9.5: all flags + native service
      await prefs.setDouble('fastClockOutDistance', finalDistance);
      await prefs.setString('fastClockOutTime', clockOutTime.toIso8601String());
      await prefs.setBool('clockOutPending', true);
      await prefs.setBool('hasFastClockOutData', true);
      await prefs.setDouble('pendingLatOut', finalLat);
      await prefs.setDouble('pendingLngOut', finalLng);
      await prefs.setString(
          'pendingAddress', locationViewModel.shopAddress.value);

      if (mounted) {
        setState(() {
          _localElapsedTime = '00:00:00';
          _elapsedRx.value = '00:00:00';
          _currentDistance = 0.0;
          _localClockInTime = null;
        });
      }

      attendanceViewModel.isClockedIn.value = false;
      locationViewModel.isClockedIn.value = false;
      attendanceViewModel.stopElapsedTimer();

      final String empId = _safePrefsString(prefs, 'emp_id');

      await attendanceOutViewModel.fastSaveAttendanceOut(
        empId: empId,
        clockOutTime: clockOutTime,
        totalDistance: finalDistance,
        isAuto: true,
        reason: reason,
      );
      unawaited(_openPostShiftSelfie(clockOutTime));   // §30.5: after every clock-out

      await attendanceViewModel.clearClockInState();
      // ✅ BUG FIX: _saveCriticalEventData() sets hasCriticalEvent=true before
      // _handleAutoClockOut() runs (safety mechanism for mid-process app kill).
      // But _clearCriticalEventData() was never called here, so hasCriticalEvent
      // stayed true. On next app resume, _checkAndProcessCriticalEvent() would
      // find hasCriticalEvent=true and call fastSaveAttendanceOut() a SECOND time
      // → duplicate attendance record on server. Clearing it here prevents that.
      await _clearCriticalEventData();
      _triggerAutoSync();


      if (mounted) {
        AppToast.getSnackbar(
          'Auto Clock-Out',
          _getReasonMessage(reason),
          snackPosition: SnackPosition.TOP,
          backgroundColor: Colors.orange.shade700,
          colorText: Colors.white,
          duration: const Duration(seconds: 5),
        );
      }
    } catch (e) {
      debugPrint('❌ [AUTO CLOCKOUT] Error: $e');
    } finally {
      _autoClockOutInProgress = false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // DISTANCE TRACKING
  // ══════════════════════════════════════════════════════════════════════════

  void _startDistanceUpdater() {
    // v10.10 (audit H12): every 30 s (was 5 s) — the distance on the card does not need more
    _distanceUpdateTimer =
        Timer.periodic(const Duration(seconds: 30), (timer) async {
          if (!mounted) { timer.cancel(); return; }
          SharedPreferences prefs = await SharedPreferences.getInstance();
          bool isFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;
          if (isFrozen) {
            timer.cancel();
            return;
          }
          // ✅ BUG FIX: Timer was never cancelled when not clocked in (only on
          // isFrozen=true). It kept running every 5s forever, wasting battery.
          if (!attendanceViewModel.isClockedIn.value) {
            timer.cancel();
            return;
          }
          await _updateCurrentDistance();
        });
  }

  Future<void> _updateCurrentDistance() async {
    try {
      double distance = await locationViewModel.getImmediateDistance();
      if (mounted) {
        setState(() {
          _currentDistance = distance;
        });
      }
      attendanceViewModel.updateCachedDistance(distance);
    } catch (e) {
      debugPrint('❌ Distance update error: $e');
    }
  }

  Future<double> _getCurrentDistance() async {
    if (_currentDistance > 0) return _currentDistance;
    try {
      return await locationViewModel.getImmediateDistance();
    } catch (e) {
      return 0.0;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // AUTO SYNC
  // ══════════════════════════════════════════════════════════════════════════

  void _startAutoSyncMonitoring() {
    _connectivitySubscription = _connectivity.onConnectivityChanged
        .listen((List<ConnectivityResult> results) {
      bool wasOnline = _isOnline;
      _isOnline = results.isNotEmpty &&
          results.any((r) => r != ConnectivityResult.none);
      SyncController.maybeSetOnline(_isOnline);

      debugPrint('🌐 [CONNECTIVITY] ${_isOnline ? 'ONLINE' : 'OFFLINE'}');

      if (_isOnline && !wasOnline && !_isSyncing) {
        debugPrint('🔄 [AUTO-SYNC] Internet connected - syncing...');
        _triggerAutoSync();
        _refreshOvertimeFromApi();
        _refreshEmployeeDataFromApi();
        AutoTimeCheckService.syncPendingQueue(); // ✅ ADD
        TimezoneCheckService.syncPendingQueue();
        DeveloperOptionsCheckService.syncPendingQueue(); // ✅ ADD
      }
    });

    // v10.10 (audit week 3): the shared scheduler replaces this card's 2-min timer
    WfSyncScheduler.register('home-card', WfSyncOrder.homeCard, () async {
      if (!mounted) return;
      if (!_isSyncing) _checkConnectivityAndSync();
      // ✅ NEW: always attempt a bulk drain, even when already online.
      // _checkConnectivityAndSync only syncs on an offline→online EDGE; this
      // makes the SQLite bulk queue drain LEVEL-triggered so stuck rows never
      // wait for a connectivity transition (the old "reopen doesn't sync" bug).
      _drainBulkPendingNow('periodic-2min');
    });

    _checkConnectivityAndSync();
    _drainBulkPendingNow('auto-sync-start'); // ✅ NEW: drain on first mount too
  }

  // ✅ NEW: Level-triggered foreground bulk drain.
  // Unlike _triggerAutoSync (which only fires on an offline→online transition),
  // this ALWAYS attempts to drain the SQLite bulk queue. Independent of clock-in
  // and of _isSyncing (syncPendingRecords has its own internal guard). While the
  // app is in the FOREGROUND this owns the drain; when the app is background/
  // killed the native LocationMonitorService drains the same SQLite queue.
  void _drainBulkPendingNow(String reason) {
    unawaited(() async {
      try {
        final int n = await LocationBulkTracker.instance.syncPendingRecords();
        if (n > 0) debugPrint('📍 [BULK] drained $n pending records ($reason)');
      } catch (e) {
        debugPrint('⚠️ [BULK] drain error ($reason): $e');
      }
    }());
  }

  void _checkConnectivityAndSync() async {
    if (_isSyncing) return;
    try {
      var results = await _connectivity.checkConnectivity();
      bool wasOnline = _isOnline;
      _isOnline = results.isNotEmpty &&
          results.any((r) => r != ConnectivityResult.none);
      SyncController.maybeSetOnline(_isOnline);

      if (_isOnline && !wasOnline && !_isSyncing) {
        _triggerAutoSync();
      }
    } catch (e) {
      debugPrint('❌ [CONNECTIVITY] Error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // OVERTIME LIVE REFRESH
  // Called whenever device comes online. Hits the live API for this employee
  // and updates cached_overtime in SharedPreferences.
  // No other fields are changed — purely overtime-only, side-effect-free.
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _refreshOvertimeFromApi() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final userId = _safePrefsString(prefs, 'emp_id');
      final companyCode = prefs.getString(prefCompanyCode) ?? '';

      if (userId.isEmpty || companyCode.isEmpty) {
        debugPrint(
            '⚠️ [OVERTIME REFRESH] emp_id or companyCode missing — skip');
        return;
      }

      final loginRepo = Get.find<LoginRepository>();
      final newOvertime = await loginRepo.refreshOvertimeIfOnline(
          userId, companyCode);

      if (newOvertime != null) {
        debugPrint(
            '✅ [OVERTIME REFRESH] Timer card updated overtime: $newOvertime');
      }
    } catch (e) {
      debugPrint('⚠️ [OVERTIME REFRESH] Timer card error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // EMPLOYEE DATA LIVE REFRESH  (every 5 s)
  // Keeps end_time, overtime, shift, image_url, dep_id up to date from the
  // live API. If device is offline the API call fails silently and the last
  // cached values remain in SharedPreferences. When connectivity restores,
  // _startAutoSyncMonitoring also fires an immediate call via
  // _refreshEmployeeDataFromApi().
  // ══════════════════════════════════════════════════════════════════════════


  // ══════════════════════════════════════════════════════════════════════════
  // FCM REAL-TIME SYNC
  // FcmService already did the GET and overwrote SharedPreferences /
  // LoginViewModel. Here we only apply the consequences inside TimerCard:
  //   • end_time / entry_time changed while clocked in → cancel old shift-end
  //     timer, start a new one (single timer — _scheduleShiftEndClockOut()
  //     always cancels first) and push the new time to the native AlarmManager.
  //   • re-apply today's day-wise schedule (cached_shift_schedule was refreshed).
  //   • rebuild so overtime/shift/geofence-dependent UI reflects new values.
  // ══════════════════════════════════════════════════════════════════════════
  /// Owner (17 Oct): the card follows a changed / removed site; a removed picked site is said once.
  Future<void> _onSitesChanged() async {
    _refreshCardShiftInfo(force: true);
    final prefs = await SharedPreferences.getInstance();
    final gone = prefs.getString(WfRefresh.kSiteRemovedNotice);
    if (gone == null || !mounted) return;
    await prefs.remove(WfRefresh.kSiteRemovedNotice);
    AppToast.getSnackbar(
      'Your work site changed',
      gone.isEmpty ? 'Your company changed your work sites. Pick your site again.'
          : '“$gone” is no longer one of your sites. Pick your site again.',
      snackPosition: SnackPosition.TOP,
      backgroundColor: AppColors.tealLight,
      colorText: Colors.white,
      duration: const Duration(seconds: 6),
      icon: const Icon(Icons.location_on_outlined, color: Colors.white),
    );
  }

  void _listenForFcmRefresh() {
    if (!FcmService.isRegistered) return;
    _fcmRefreshWorker?.dispose();
    _fcmRefreshWorker = ever<FcmRefreshEvent?>(
      FcmService.instance.lastRefresh,
          (event) => unawaited(_onFcmRefresh(event)),
    );
    debugPrint('✅ [FCM→TIMER] listening for backend-data refreshes');
  }

  Future<void> _onFcmRefresh(FcmRefreshEvent? event) async {
    if (event == null || !mounted) return;
    try {
      // Day-wise schedule may override flat entry/end times for today.
      final prefs = await SharedPreferences.getInstance();
      final String beforeEnd = prefs.getString('cached_end_time') ?? '';
      await _applyTodayScheduleToCache();
      await prefs.reload();
      final String afterEnd = prefs.getString('cached_end_time') ?? '';

      final bool endChanged = event.endTimeChanged || afterEnd != beforeEnd
          || afterEnd != event.oldEndTime;

      if (attendanceViewModel.isClockedIn.value &&
          (endChanged || event.entryTimeChanged)) {
        debugPrint(
            '⏰ [FCM→TIMER] shift changed "${event.oldEndTime}" → "$afterEnd" '
                '— rescheduling auto clock-out (old timer cancelled)');
        _scheduleShiftEndClockOut(); // cancels the previous timer internally
        _startNativeMonitoringService(); // pushes new end_time to Kotlin AlarmManager
      }

      // Overtime auto clock-out may depend on cached_overtime; the existing
      // service reads it from prefs — a rebuild is enough for the UI.
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('⚠️ [FCM→TIMER] apply error: $e');
    }
  }

  Future<void> _refreshEmployeeDataFromApi() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // ✅ FIX: Snapshot old end_time BEFORE the API call so we can detect changes.
      // refreshEmployeeDataIfOnline() writes the new value into the same SharedPreferences
      // singleton, so comparing before/after gives us an exact change detection.
      final String oldEndTime = prefs.getString('cached_end_time') ?? '';

      final userId = _safePrefsString(prefs, 'emp_id');
      final companyCode = prefs.getString(prefCompanyCode) ?? '';

      if (userId.isEmpty || companyCode.isEmpty) {
        debugPrint('⚠️ [EMP REFRESH] emp_id or companyCode missing — skip');
        return;
      }

      final loginRepo = Get.find<LoginRepository>();
      await loginRepo.refreshEmployeeDataIfOnline(userId, companyCode);
      await loginRepo.checkServerLogout(userId, companyCode);
      // ✅ Shift/shift-schedule ab sirf LOGIN pe apply hoti hai — is periodic (duration-based)
      // refresh se _applyTodayScheduleToCache() ka call hata diya taake shift baar baar
      // overwrite na ho. cached_entry_time / cached_end_time / cached_shift_type login
      // ke waqt jo set hue wahi rehte hain.

      // ✅ FIX: If backend changed end_time while user is clocked in, we must:
      //   1. Restart _scheduleShiftEndClockOut() so the Flutter timer uses the new time
      //      (the old timer had the old time captured; Fix 1 makes it re-read each tick,
      //       but cancelling + restarting ensures shiftEndFired=false for the new time)
      //   2. Call _startNativeMonitoringService() which triggers scheduleShiftEndAlarm()
      //      in Kotlin with the fresh cached_end_time → updates the AlarmManager wakeup
      final String newEndTime = prefs.getString('cached_end_time') ?? '';
      if (newEndTime.isNotEmpty &&
          newEndTime != oldEndTime &&
          attendanceViewModel.isClockedIn.value) {
        debugPrint(
            '⏰ [END TIME CHANGED] "$oldEndTime" → "$newEndTime" — rescheduling shift-end timer + native alarm');
        _scheduleShiftEndClockOut(); // cancel old timer, start new one for new end_time
        _startNativeMonitoringService(); // triggers scheduleShiftEndAlarm() with new end_time
      }
    } catch (e) {
      debugPrint('⚠️ [EMP REFRESH] Timer card error: $e');
    }
  }

  void _triggerAutoSync() async {
    if (_isSyncing) return;
    _isSyncing = true;
    debugPrint('🔒 [AUTO-SYNC] Starting...');
    final syncSnapshot = await SyncReportService.captureSnapshot();

    try {
      SharedPreferences prefs = await SharedPreferences.getInstance();

      String? pendingGpxDate = prefs.getString('pendingGpxDate');

      if (pendingGpxDate != null && pendingGpxDate.isNotEmpty) {
        try {
          DateFormat('dd-MM-yyyy').parse(pendingGpxDate);
          debugPrint('📅 [AUTO-SYNC] Using pending GPX date: $pendingGpxDate');
        } catch (e) {
          debugPrint('⚠️ [AUTO-SYNC] Error parsing pendingGpxDate: $e');
        }
      }

      await attendanceViewModel.syncUnposted();
      await attendanceOutViewModel.syncUnposted();

      // ✅ NEW: Sync pending location tracking records from offline storage
      try {
        final int syncedCount = await LocationBulkTracker.instance
            .syncPendingRecords();
        if (syncedCount > 0) {
          debugPrint(
              '📍 [AUTO-SYNC] ✅ Synced $syncedCount location tracking records to server');
          if (mounted) {
            AppToast.getSnackbar(
              'Location sync',
              'Synced $syncedCount GPS records',
              snackPosition: SnackPosition.BOTTOM,
              backgroundColor: Colors.green,
              colorText: Colors.white,
              duration: const Duration(seconds: 2),
            );
          }
        }
      } catch (e) {
        debugPrint('⚠️ [AUTO-SYNC] Location tracking sync error: $e');
      }

      // ✅ FIX #5: Pehle yeh flags UNCONDITIONALLY clear hote the — chahe sync
      // fail hua ho, ya (unawaited) fastSaveAttendanceOut ne abhi DB row likhi
      // hi na ho. Race: clock-out → fastSave slow (geolocator+geocode) → beech
      // mein connectivity-edge par yeh block chala → flags clear → app kill →
      // DB row nahi, restore flags bhi nahi → clock-out PERMANENTLY LOST.
      // Ab flags SIRF tab clear hote hain jab:
      //   (a) attendance_out mein koi unposted row baqi nahi, AUR
      //   (b) agar fast clock-out pending tha to uski row DB mein maujood hai
      //       (yani fastSave apni SQLite write mukammal kar chuka hai).
      // Warna flags rakhe jate hain — restoreFastDataOnStartup / periodic sync
      // (FIX #7) unhe baad mein process kar lete hain. Yeh conservative hai:
      // worst case ek extra retry, kabhi data loss nahi.
      bool safeToClearClockOutFlags = true;
      try {
        final dbHelper = DBHelper();
        final outUnposted =
        await dbHelper.getUnposted(DBHelper.attendanceOutTable);
        if (outUnposted.isNotEmpty) {
          safeToClearClockOutFlags = false;
          debugPrint('⏸️ [AUTO-SYNC] ${outUnposted.length} OUT record(s) still '
              'unposted — clock-out flags KEPT');
        }

        if (safeToClearClockOutFlags &&
            (prefs.getBool('hasFastClockOutData') ?? false)) {
          final String pendingId = prefs.getString('attendanceId') ??
              prefs.getString('currentAttendanceId') ??
              prefs.getString('clockInAttendanceId') ??
              '';
          if (pendingId.isEmpty) {
            // ID resolve nahi hui — restore path ko handle karne do.
            safeToClearClockOutFlags = false;
            debugPrint('⏸️ [AUTO-SYNC] fast clock-out pending but no ID '
                'resolvable — flags KEPT for restore path');
          } else {
            final db = await dbHelper.database;
            final rows = await db.rawQuery(
              'SELECT COUNT(*) AS c FROM ${DBHelper.attendanceOutTable} '
                  'WHERE attendance_out_id = ?',
              [pendingId],
            );
            final int c = (rows.isNotEmpty ? rows.first['c'] as int? : 0) ?? 0;
            if (c == 0) {
              // fastSave ne abhi tak DB row nahi likhi — flags mat chherho.
              safeToClearClockOutFlags = false;
              debugPrint('⏸️ [AUTO-SYNC] fast clock-out row ($pendingId) not '
                  'yet in DB — flags KEPT');
            }
          }
        }
      } catch (e) {
        // Shak ho to flags rakhna hi safe hai.
        safeToClearClockOutFlags = false;
        debugPrint('⚠️ [AUTO-SYNC] flag-safety check error — flags KEPT: $e');
      }

      if (safeToClearClockOutFlags) {
        await prefs.setBool('hasPendingClockOutData', false);
        await prefs.setBool('clockOutPending', false);
        await prefs.setBool('hasFastClockOutData', false);
      }
      await prefs.setBool('hasPendingGpxData', false);
      await prefs.remove(KEY_PENDING_GPX_CLOSE);
      await prefs.remove('pendingGpxDate');

      debugPrint('✅ [AUTO-SYNC] Completed');

    } catch (e) {
      debugPrint('❌ [AUTO-SYNC] Error: $e');
    } finally {
      _isSyncing = false;
      debugPrint('🔓 [AUTO-SYNC] Unlocked');
      SyncController.maybeComplete();
      unawaited(SyncReportService.postReport(
        syncType: 'Auto',
        beforeCounts: syncSnapshot,
      ));
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // STATE RESTORATION
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _initializeFromPersistentState() async {
    // ✅ FIX: Run in background to avoid blocking initState
    SharedPreferences prefs = await SharedPreferences.getInstance();
    // ✅ FIX: Force a fresh read from disk on cold start. When the app is killed
    // and restarted, the Dart-side cache is empty, so getInstance() reads from
    // disk anyway — but an explicit reload() guarantees we get the latest values
    // that the Kotlin service wrote before the process was killed.
    await prefs.reload();
    bool isClockedIn = prefs.getBool(prefIsClockedIn) ?? false;
    bool isFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;

    debugPrint('🔄 [INIT] isClockedIn=$isClockedIn, isFrozen=$isFrozen');

    if (isFrozen) {
      _localElapsedTime = '00:00:00';
      _elapsedRx.value = '00:00:00';
      attendanceViewModel.elapsedTime.value = '00:00:00';
      locationViewModel.isClockedIn.value = false;
      attendanceViewModel.isClockedIn.value = false;
      if (mounted) setState(() {});
      // ✅ NEW: App restart after kill — shift end ho chuka, selfie grace activate karo
      _initializeSelfieServiceAfterShiftEnd();
      return;
    }

    locationViewModel.isClockedIn.value = isClockedIn;
    attendanceViewModel.isClockedIn.value = isClockedIn;

    if (isClockedIn) {
      // ✅ Run service start in microtask
      _startLocalBackupTimer();
        _scheduleShiftEndClockOut();
      _startPermissionMonitoring();
      debugPrint('✅ [INIT] Full clocked-in state restored');
    } else {
      // ✅ FIX: On cold start while not clocked in, guarantee the timer display
      // and all related local fields are zeroed — prevents stale state from a
      // previous session that did not clean up SharedPreferences correctly.
      _localElapsedTime = '00:00:00';
      _elapsedRx.value = '00:00:00';
      _localClockInTime = null;
      attendanceViewModel.elapsedTime.value = '00:00:00';
      debugPrint('✅ [INIT] Clean state — not clocked in');
    }

    if (mounted) setState(() {});
  }

  // ADD THIS NEW METHOD
  void _restoreEverything() {
    // ✅ FIX: Run in microtask to avoid blocking UI
    Future.microtask(() async {
      SharedPreferences prefs = await SharedPreferences.getInstance();
      // ✅ FIX: Same stale-cache issue as _checkAndProcessCriticalEvent. Without
      // reload(), Kotlin's background writes (isClockedIn=false, isTimerFrozen=true)
      // are invisible here, so the ViewModel stays isClockedIn=true, the backup
      // timer keeps counting, and the timer card stays stuck at trigger=1.
      await prefs.reload();
      bool isClockedIn = prefs.getBool(prefIsClockedIn) ?? false;
      bool isFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;

      if (isFrozen) {
        _localElapsedTime = '00:00:00';
        _elapsedRx.value = '00:00:00';
        attendanceViewModel.elapsedTime.value = '00:00:00';
        locationViewModel.isClockedIn.value = false;
        attendanceViewModel.isClockedIn.value = false;
        if (mounted) setState(() {});
        _initializeSelfieServiceAfterShiftEnd();
        return;
      }

      if (isClockedIn) {
        locationViewModel.isClockedIn.value = true;
        attendanceViewModel.isClockedIn.value = true;

        _startLocalBackupTimer();
            _scheduleShiftEndClockOut();
        _startPermissionMonitoring();

        if (mounted) setState(() {});
        debugPrint('✅ [RESTORE] Everything restored');
        unawaited(_reconcileClockState());   // F3: this phone's own clock-out row, if it has one
      } else {
        // ✅ FIX: Explicitly wipe any lingering timer/UI state when the app
        // resumes and the user is NOT clocked in (e.g. after clock-out + reopen).
        _localBackupTimer?.cancel();
        _localBackupTimer = null;
        _localClockInTime = null;
        _localElapsedTime = '00:00:00';
        _elapsedRx.value = '00:00:00';
        attendanceViewModel.elapsedTime.value = '00:00:00';
        attendanceViewModel.isClockedIn.value = false;
        locationViewModel.isClockedIn.value = false;
        if (mounted) setState(() {});
        debugPrint('✅ [RESTORE] Clean state confirmed — not clocked in');
      }
    });
  }

  // ══════════════════════════════════════════════════════════════════════════
  // LOCAL BACKUP TIMER
  // ══════════════════════════════════════════════════════════════════════════

  void _startLocalBackupTimer() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    bool isFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;
    if (isFrozen) return;

    String? clockInTimeString = prefs.getString(prefClockInTime);
    if (clockInTimeString == null) return;

    _localClockInTime = DateTime.parse(clockInTimeString);
    _localBackupTimer?.cancel();

    _localBackupTimer =
        Timer.periodic(const Duration(seconds: 1), (timer) async {
          // ✅ BUG FIX: Previously the isFrozen check was inside a .then() callback
          // which runs AFTER the timer body — so even when isFrozen=true the elapsed
          // time display got updated for one extra tick before cancelling.
          // Using async/await makes the frozen check happen FIRST, before any UI update.
          // v10.10 (audit H11): the disk is read every 10 s (was every second) — a native
          // clock-out freezes the timer; 10 s late on screen is fine, the clock-out time is not
          // taken from here
          if (timer.tick % 10 == 1) {
            final prefs = await SharedPreferences.getInstance();
            await prefs.reload();
            final isFrozen = prefs.getBool(KEY_IS_TIMER_FROZEN) ?? false;
            if (isFrozen) {
              // Run 2 retest: an automatic clock-out can be dated earlier (location off → the
              // moment it went off); the session's length in "Worked today" ends there too
              final ci = _localClockInTime;
              final end = DateTime.tryParse(prefs.getString('event_at_utc') ?? '')?.toLocal() ??
                  DateTime.tryParse(prefs.getString('fastClockOutTime') ?? '');
              if (ci != null && end != null && end.isAfter(ci)) await WfWorkedToday.record(prefs, ci, end);
              timer.cancel();
              return;
            }
            final ci = _localClockInTime;
            if (ci != null) {
              await WfWorkedToday.record(prefs, ci, DateTime.now());
              _earlierTodaySec = WfWorkedToday.earlierSeconds(prefs, ci);
              _sessionsToday = WfWorkedToday.sessions(prefs, ci);
              // Contract (15 Oct): the phone's pref only while the server's day is unknown
              if (_serverDay == null) {
                _autoOutLine = WfWorkedToday.autoOutLine(prefs.getString(WfWorkedToday.kLastAutoOut),
                    WfToday.lastCompanyToday ?? DateTime.now(), (d) => AppDateFmt.time(d));
              }
            }
          }

          if (_localClockInTime == null) return;

          final duration = DateTime.now().difference(_localClockInTime!);
          String twoDigits(int n) => n.toString().padLeft(2, '0');
          _localElapsedTime =
          '${twoDigits(duration.inHours)}:${twoDigits(
              duration.inMinutes.remainder(60))}:${twoDigits(
              duration.inSeconds.remainder(60))}';

          attendanceViewModel.elapsedTime.value = _localElapsedTime;
          // Owner (15 Oct): the big timer is THIS session; the day total (all sessions minus
          // short breaks, as the server counts) is the line under it — a day total in the big
          // timer read as "I just clocked in and worked 4 hours?"
          _elapsedRx.value = _localElapsedTime;
          final todaySec = _earlierTodaySec + duration.inSeconds -
              (Get.isRegistered<ShortBreakViewModel>() ? Get.find<ShortBreakViewModel>().breakSecondsToday : 0);
          // Contract (15 Oct): the server's day totals + the open session since they were fetched;
          // the phone's ledger only offline, marked "(estimated)"
          final sd = _serverDay, sdAt = _serverDayAt;
          // E2E 21 Nov (Pixel): "2 sessions" for four sessions while online — the server's copy of the
          // day was from before this clock-in. Only a copy fetched after it is used; the count is
          // never below the phone's own (this session included).
          if (sd != null && sdAt != null && !sdAt.isBefore(_localClockInTime!)) {
            final w = WfToday.workedFromDay(sd, sdAt, DateTime.now());
            _todayRx.value = WfWorkedToday.todayLine(w.seconds, w.sessions < _sessionsToday ? _sessionsToday : w.sessions);
          } else {
            _todayRx.value = WfWorkedToday.estimated(WfWorkedToday.todayLine(todaySec < 0 ? 0 : todaySec, _sessionsToday));
          }

          // v10.10 (audit H11): saved every 30 s (was a disk write every second)
          if (timer.tick % 30 == 0) {
            SharedPreferences.getInstance().then((prefs) {
              prefs.setString('elapsed_time', _localElapsedTime);
            });
          }

          // the rest of the card (shift ring, time left) changes by the minute
          if (mounted && duration.inSeconds % 60 == 0) setState(() {});
        });

    debugPrint('✅ [BACKUP TIMER] Started');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // LOCATION PERMISSION CHECK
  // ══════════════════════════════════════════════════════════════════════════

  Future<bool> _checkLocationPermission(BuildContext context) async {
    // ✅ FIX (iOS hang): checkPermission()/requestPermission() can occasionally
    // never resolve on iOS (CoreLocation callback not firing — known Geolocator
    // iOS issue). Without a timeout this stalls Future.wait(...) in
    // _handleClockIn forever, which is what kept the loading spinner stuck.
    LocationPermission permission;
    try {
      permission = await Geolocator.checkPermission()
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('⚠️ [PERMISSION] checkPermission timed out/failed: $e');
      return false;
    }

    if (permission == LocationPermission.denied) {
      try {
        permission = await Geolocator.requestPermission()
            .timeout(const Duration(seconds: 15));
      } catch (e) {
        debugPrint('⚠️ [PERMISSION] requestPermission timed out/failed: $e');
        return false;
      }
    }

    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      if (!context.mounted) return false;
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) =>
            AppDialog(
              icon: Icons.location_off_rounded,
              tone: ChipTone.danger,
              title: 'Location permission required',
              message: 'We need location access to continue.\nPlease enable location permission from app settings.',
              actions: [
                AppButton(
                  label: 'Cancel',
                  kind: AppButtonKind.secondary,
                  height: 48,
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
                AppButton(
                  label: 'Open Settings',
                  height: 48,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    await Geolocator.openAppSettings();
                  },
                ),
              ],
            ),
      );
      return false;
    }
    return true;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // GEOFENCE — GPS distance check against saved location
  // ══════════════════════════════════════════════════════════════════════════

  Future<bool> _isWithinGeofence({
    required double allowedLat,
    required double allowedLng,
    required double radiusMeters,
    String? shapeCoords, // NEW
    String? shapeType, // NEW
  }) async {
    try {
      // ✅ FIX (iOS hang): getCurrentPosition() had no timeLimit, so on iOS
      // (weak/no GPS signal, indoors, first fix after app launch) it can hang
      // for a very long time instead of failing — this is the main cause of
      // the "Clock In" spinner getting stuck for 30-40+ minutes on iOS.
      // We now cap the wait and fall back to the last known position.
      // v10.10 (audit S1, found on a Samsung A17): the same fresh fix as the GPS step — never the
      // last-known position (wrong place, and none at all offline, which failed the check)
      final Position? fresh = await WfFreshFix.get(wait: const Duration(seconds: 15));
      if (fresh == null) {
        debugPrint('❌ [GEOFENCE] no fresh GPS fix — cannot judge the place');
        return false;
      }
      final Position currentPosition = fresh;

      final double lat = currentPosition.latitude, lng = currentPosition.longitude;
      final double distanceInMeters = WfGeoFence.metres(lat, lng, allowedLat, allowedLng);

      debugPrint('📏 [GEOFENCE] User: $lat, $lng');
      debugPrint('   [GEOFENCE] Distance from location: ${distanceInMeters.toStringAsFixed(1)} m');

      // v10.10: the shared check (wf_geo_fence.dart). Same order as before: polygon, then
      // rectangle (strict corners, no buffer), then the radius; unreadable coords fall through.
      final coords = (shapeCoords != null && shapeCoords.isNotEmpty) ? WfGeoFence.decodeCoords(shapeCoords) : null;
      if (shapeType == 'polygon' && coords != null) {
        final polygon = WfGeoFence.points(coords['coordinates']);
        if (polygon != null && polygon.isNotEmpty) {
          final inside = WfGeoFence.rayCast(lat, lng, polygon);
          debugPrint('🔷 [GEOFENCE] Polygon check: inside=$inside');
          return inside;
        }
      }
      if (shapeType == 'rectangle' && coords != null) {
        final inside = WfGeoFence.inRectangle(lat, lng, coords, orderCorners: false);
        if (inside != null) {
          debugPrint('🟦 [GEOFENCE] Rectangle check: inside=$inside');
          return inside;
        }
      }

      // Fallback: radius check
      debugPrint('📏 [GEOFENCE] Allowed radius: $radiusMeters m');
      final inside = WfGeoFence.inCircle(lat, lng, allowedLat, allowedLng, radiusMeters);
      debugPrint('📏 [GEOFENCE] Within geofence: $inside');
      return inside;
    } catch (e) {
      debugPrint('❌ [GEOFENCE] Distance check error: $e');
      return false;
    }
  }


  // ══════════════════════════════════════════════════════════════════════════
  // CAMERA CAPTURE FOR CLOCK IN / CLOCK OUT
  // ── In-app oval face-guide selfie screen (like a phone's Face Unlock) ──
  // Used for BOTH clock-in (line ~3247) and clock-out (line ~3936) calls.
  // ══════════════════════════════════════════════════════════════════════════

  Future<Uint8List?> _captureClockInPhoto() async {
    try {
      final Uint8List? photoBytes = await Navigator.of(context).push<Uint8List?>(
        MaterialPageRoute(
          builder: (_) => const FaceCaptureScreen(title: 'Face Verification'),
          fullscreenDialog: true,
        ),
      );

      if (photoBytes == null) {
        debugPrint('📷 [CAMERA] User cancelled — no photo taken');
        return null;
      }

      debugPrint(
          '📸 [CAMERA] Captured size: ${photoBytes.length} bytes (${(photoBytes.length /
              1024 / 1024).toStringAsFixed(2)} MB)');

      // Compress if larger than 1 MB
      final Uint8List bytes = await _compressImageIfNeeded(photoBytes);

      if (bytes.isEmpty) {
        debugPrint('❌ [CAMERA] Bytes are 0');
        return null;
      }

      return bytes;
    } catch (e) {
      debugPrint('❌ [CAMERA] Error capturing / compressing photo: $e');
      return null;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // IMAGE COMPRESSION HELPER
  // Agar image 60 KB se zyada ho to bar bar compress karta hai
  // jab tak 60 KB ya us se neeche na aa jaye — guaranteed!
  // ══════════════════════════════════════════════════════════════════════════

  Future<Uint8List> _compressImageIfNeeded(Uint8List bytes) async {
    const int maxBytes = 2 * 1024 * 1024; // 2 MB

    if (bytes.length <= maxBytes) {
      debugPrint('📸 [COMPRESS] Image is within limit — no compression needed');
      return bytes;
    }

    debugPrint('📸 [COMPRESS] Image exceeds 60 KB (${(bytes.length / 1024)
        .toStringAsFixed(1)} KB) — compressing...');

    try {
      Uint8List current = bytes;
      int attempt = 0;

      while (current.length > maxBytes) {
        attempt++;

        final codec = await ui.instantiateImageCodec(current);
        final frame = await codec.getNextFrame();
        final image = frame.image;

        double scale = (maxBytes / current.length);
        scale = scale.clamp(0.1, 0.9);

        final int newWidth = (image.width * scale).toInt().clamp(
            1, image.width);
        final int newHeight = (image.height * scale).toInt().clamp(
            1, image.height);

        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          Rect.fromLTWH(0, 0, newWidth.toDouble(), newHeight.toDouble()),
          Paint(),
        );
        final picture = recorder.endRecording();
        final resized = await picture.toImage(newWidth, newHeight);
        final byteData = await resized.toByteData(
            format: ui.ImageByteFormat.png);

        if (byteData == null) break;

        current = byteData.buffer.asUint8List();
        debugPrint('📸 [COMPRESS] Attempt $attempt → ${(current.length / 1024)
            .toStringAsFixed(1)} KB (${newWidth}x$newHeight)');

        if (newWidth <= 50 || newHeight <= 50) {
          debugPrint(
              '⚠️ [COMPRESS] Image too small to reduce further — stopping');
          break;
        }
      }

      debugPrint(
          '📸 [COMPRESS] Final size: ${(current.length / 1024).toStringAsFixed(
              1)} KB after $attempt attempt(s)');
      return current;
    } catch (e) {
      debugPrint(
          '❌ [COMPRESS] Compression failed: $e — returning original bytes');
    }

    return bytes;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ BEFORE-SHIFT CLOCK-IN CHECK
  //
  // allow_check_in_before_shift (e.g. "60MIN") → user can clock in at most
  // 60 minutes BEFORE shift start.
  //   • > 60 MIN before start  → BLOCK with message
  //   • ≤ 60 MIN before start  → ALLOW
  //   • After shift start      → ALLOW (shift-end block handles the other end)
  //   • Field missing / 'no'   → ALLOW (fail-open)
  // ══════════════════════════════════════════════════════════════════════════

  // ── Helper: parse "60MIN" → 60  (returns 0 on failure = no restriction) ──
  int _parseAllowCheckInMinutes(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    final match = RegExp(r'(\d+)').firstMatch(raw.toUpperCase());
    if (match == null) return 0;
    return int.tryParse(match.group(1) ?? '0') ?? 0;
  }

  // 26 Oct (stale-data audit): refused only when fresh rules still refuse — online, a refusal on
  // the saved times is judged again once after one /config re-read; offline one pass, no delay.
  Future<bool> _isBeforeShiftBlocked() async {
    if (!_isOnline) return _isBeforeShiftBlockedOnce(toast: true);
    if (!await _isBeforeShiftBlockedOnce(toast: false)) return false;
    await _freshenConfigBeforeRefusal();
    return _isBeforeShiftBlockedOnce(toast: true);
  }

  Future<bool> _isBeforeShiftBlockedOnce({required bool toast}) async {
    try {
      // Work-Force (28 Oct): the clock-in buffer policy from /config — the day's own dayRules
      // (too early, and too late for the shift's first clock-in); the old fields only without it
      final cfg = await WfConfig.cached();
      final now0 = DateTime.now();
      // build 99 (iPhone 23 Nov): inside the ended shift's overtime window a clock-in is that shift's
      // overtime (the after-shift rules above already decided) — never "too early" for the next shift
      if (WfShiftClock.inOvertimeWindow(now0, (cfg?['shifts'] as List?) ?? const [])) return false;
      final shift0 = WfShiftClock.runningShift(now0, (cfg?['shifts'] as List?) ?? const []);
      if (shift0 != null && WfClockInWindow.rulesFor(cfg, shift0) != null) {
        final r = WfClockInWindow.check(now0, cfg, lastClockIn: await WfClockInWindow.lastClockIn());
        if (r == null) return false;
        if (mounted && toast) {
          AppToast.getSnackbar(
            r.code == WfClockInWindow.notOpen ? 'Too early to clock in' : 'Clock-in closed',
            WfClockInWindow.text(r),
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.orange.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 4),
            icon: const Icon(Icons.access_time_filled_rounded, color: Colors.white),
          );
        }
        debugPrint('🚫 [CLOCK-IN WINDOW] ${r.code} (${r.minutes} min, start ${r.start})');
        return true;
      }

      final prefs = await SharedPreferences.getInstance();


      // ── Read allow_check_in_before_shift ──────────────────────────────────
      final String? allowRaw = prefs.getString(
          'cached_allow_check_in_before_shift');
      if (allowRaw == null || allowRaw.isEmpty ||
          allowRaw.toLowerCase() == 'no') {
        debugPrint('⏰ [BEFORE SHIFT] No restriction set — clocking permitted');
        return false;
      }

      final int allowedMinutes = _parseAllowCheckInMinutes(allowRaw);
      if (allowedMinutes <= 0) {
        debugPrint('⏰ [BEFORE SHIFT] allowedMinutes=0 — clocking permitted');
        return false;
      }

      // ── Read shift start time ─────────────────────────────────────────────
      final String? startTimeStr = prefs.getString('cached_entry_time');
      if (startTimeStr == null || startTimeStr.isEmpty) {
        debugPrint(
            '⏰ [BEFORE SHIFT] No cached_entry_time — clocking permitted');
        return false;
      }

      final List<int>? parsed = _parseTimeTo24h(startTimeStr);
      if (parsed == null) {
        debugPrint(
            '⚠️ [BEFORE SHIFT] Cannot parse start_time "$startTimeStr" — clocking permitted');
        return false;
      }

      final DateTime now = DateTime.now();
      // Audit 23 Oct (F3-01): use the nearest real shift start (handles
      // night shifts that wrap midnight) instead of minutes-of-day.
      final int minutesBefore = minutesUntilNearestShiftStart(
          now, parsed[0], parsed[1]); // positive = before shift

      debugPrint('⏰ [BEFORE SHIFT] now=${now.hour}:${now.minute}  '
          'start=${parsed[0]}:${parsed[1]}  '
          'minutesBefore=$minutesBefore  allowedBefore=$allowedMinutes');

      // After shift start (minutesBefore ≤ 0) → always allow
      if (minutesBefore <= 0) return false;

      // Too early → block
      if (minutesBefore > allowedMinutes) {
        if (mounted && toast) {
          AppToast.getSnackbar(
            'Too early to clock in',
            'You can only clock in $allowedMinutes minutes before your shift starts. '
                'Please wait ${minutesBefore - allowedMinutes} more minute(s).',
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.orange.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 4),
            icon: const Icon(
                Icons.access_time_filled_rounded, color: Colors.white),
          );
        }
        debugPrint(
            '🚫 [BEFORE SHIFT] Clocking BLOCKED — $minutesBefore min before start, '
                'only $allowedMinutes min allowed');
        return true;
      }

      // Within the allowed window → allow
      return false;
    } catch (e) {
      debugPrint(
          '⚠️ [BEFORE SHIFT] Exception: $e — clocking permitted (fail-open)');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ SHIFT END BLOCK CHECK
  //
  // Returns true  → clocking is BLOCKED (current time is past END_TIME and
  //                 OVER_TIME is not "yes"). Caller must abort.
  // Returns false → clocking is ALLOWED.
  //
  // Rules:
  //   • OVER_TIME = "yes" / "y" / "true"  → always allow (return false).
  //   • OVER_TIME = anything else / null   → treat as "No".
  //   • END_TIME missing or unparseable    → allow (fail-open, return false).
  //   • Device current time > END_TIME     → block  (return true).
  //
  // Snackbar is shown here so the caller only needs a single `if` guard.
  // ══════════════════════════════════════════════════════════════════════════
  // 26 Oct (stale-data audit): refused only when fresh rules still refuse — online, a refusal on
  // the saved /config (no shift, no shift today, after the shift end) is judged again once after
  // one /config re-read (skipped when the overtime check just re-read it); offline one pass.
  Future<bool> _isShiftEndBlocked() async {
    if (!_isOnline) return _isShiftEndBlockedOnce(toast: true);
    _shiftRulesReloadTried = false;
    if (!await _isShiftEndBlockedOnce(toast: false)) return false;
    if (!_shiftRulesReloadTried) await _freshenConfigBeforeRefusal();
    return _isShiftEndBlockedOnce(toast: true, reload: false);
  }

  bool _shiftRulesReloadTried = false;

  Future<bool> _isShiftEndBlockedOnce({required bool toast, bool reload = true}) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // ── Read overtime flag ────────────────────────────────────────────────
      final String overtime =
      (prefs.getString('cached_overtime') ?? 'no').toLowerCase().trim();
      // ✅ FIX: Handle all possible backend values ("1", "YES", "Yes", "y", "true")
      final bool overtimeAllowed =
          overtime == 'yes' || overtime == 'y' || overtime == 'true' ||
              overtime == '1';

      // 16 Oct rules (works offline): /config.shifts[].clockIn.afterShiftEnd decides when sent
      var cfg0 = await WfConfig.cached();
      var shifts0 = (cfg0?['shifts'] as List?) ?? const [];
      // Owner (19 Oct): an overtime clock-in needs rules confirmed by the server TODAY — refresh
      // them first; still old (no internet) → "Connect to the internet to clock in for overtime".
      // A normal shift clock-in is never held back by this (it works fully offline).
      final today0 = WfToday.dayKey(await WfToday.companyToday());
      if (WfOvertimeRules.isOvertimeClockIn(await WfToday.companyNow(), shifts0, today0) &&
          WfOvertimeRules.rulesTooOld(await WfConfig.fetchedAt(), today0)) {
        if (reload) {
          _shiftRulesReloadTried = true;
          try { await WfConfig.load(force: true).timeout(const Duration(seconds: 8)); } catch (_) {}
        }
        if (WfOvertimeRules.rulesTooOld(await WfConfig.fetchedAt(), today0)) {
          debugPrint('🚫 [SHIFT BLOCK] overtime clock-in with rules not updated today');
          if (mounted && toast) {
            AppToast.getSnackbar(
              'Connect to the internet',
              WfOvertimeRules.staleRulesText,
              snackPosition: SnackPosition.TOP,
              backgroundColor: Colors.orange.shade800,
              colorText: Colors.white,
              duration: const Duration(seconds: 6),
              icon: const Icon(Icons.wifi_off_rounded, color: Colors.white),
            );
          }
          return true;
        }
        cfg0 = await WfConfig.cached();
        shifts0 = (cfg0?['shifts'] as List?) ?? const [];
      }
      if (shifts0.any((s) => s is Map && s.containsKey('hasShiftRule'))) {
        // Build 97 (§38): own clock-ins (scenario 1) and the 1.36 rules (waiting time accepted,
        // refused at the date's overtime end)
        // A16 23 Nov (offline): the minutes left by the phone's own count, as the tile and the
        // session's end use them (the ended shift's date, like WfShiftClock.arm)
        final nowCo = await WfToday.companyNow();
        final todayKey = WfToday.dayKey(await WfToday.companyToday());
        int? phoneLeft;
        try {
          final otDay = WfShiftClock.endedShiftDate(nowCo, shifts0) ?? todayKey;
          phoneLeft = WfOvertimeRules.leftInTile(WfOvertimeRules.tileWithUsed(
              WfOvertimeRules.overtimeTileText(cfg0, otDay, keptRemaining: await WfOvertimeRules.keptRemaining(),
                      ownClockIns: await WfOvertimeRules.ownClockIns()) ?? '',
              cfg0, await WfOvertimeRules.usedToday()));
        } catch (_) {}
        final refusal = WfOvertimeRules.clockInRefusal(
            nowCo, shifts0, todayKey,
            ownClockIns: await WfOvertimeRules.ownClockIns(), v136: WfOvertimeEnd.v136(cfg0), phoneLeft: phoneLeft);
        if (refusal == null) return false;
        debugPrint('🚫 [SHIFT BLOCK] ${refusal.why}');
        if (mounted && toast) {
          AppToast.getSnackbar(
            'Clock-in not allowed',
            refusal.message,
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.red.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 5),
            icon: const Icon(Icons.access_time_filled_rounded, color: Colors.white),
          );
        }
        return true;
      }

      if (overtimeAllowed) {
        debugPrint('✅ [SHIFT BLOCK] Overtime allowed — clocking permitted');
        return false;
      }

      // v10.10 (night shifts): with /config, blocked only when a shift ENDED (≤ 12 h ago) and none
      // is running now — judged on full instants, so 00:30 on a 22:00–06:00 shift is inside it.
      final cfg = await WfConfig.cached();
      final shifts = (cfg?['shifts'] as List?) ?? const [];
      if (shifts.isNotEmpty) {
        if (!WfShiftClock.afterShiftEnd(DateTime.now(), shifts)) return false;
        if (mounted && toast) {
          AppToast.getSnackbar(
            'Clock-in not allowed',
            'Clocking is not allowed after your shift end time',
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.red.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 4),
            icon: const Icon(Icons.access_time_filled_rounded, color: Colors.white),
          );
        }
        return true;
      }

      // ── Read and parse END_TIME ───────────────────────────────────────────
      final String? endTimeStr = prefs.getString('cached_end_time');
      if (endTimeStr == null || endTimeStr.isEmpty) {
        debugPrint('⏰ [SHIFT BLOCK] No cached_end_time — clocking permitted');
        return false;
      }

      final List<int>? parsed = _parseTimeTo24h(endTimeStr);
      if (parsed == null) {
        debugPrint(
            '⚠️ [SHIFT BLOCK] Cannot parse end_time "$endTimeStr" — clocking permitted');
        return false;
      }

      final int endHour = parsed[0];
      final int endMinute = parsed[1];

      final DateTime now = DateTime.now();
      final int endTotalMin = endHour * 60 + endMinute;
      final int nowTotalMin = now.hour * 60 + now.minute;

      // 🌙 NIGHT SHIFT FIX: Night shift workers ko evening side pe clock-in block mat karo.
      // e.g. shift 18:00–02:00: user 20:00 pe clock-in karna chahta hai.
      // nowTotalMin=1200 > endTotalMin=120 = true → galat block.
      // Fix: Night shift pe evening side (hour >= 12) mein shift-end block apply nahi hogi.
      final String shiftType = prefs.getString('cached_shift_type') ??
          'Day Shift';
      final bool isNightShift = shiftType == 'Night Shift';
      if (isNightShift && now.hour >= 12) {
        debugPrint(
            '🌙 [SHIFT BLOCK] Night shift — evening side — clock-in allowed');
        return false;
      }

      if (nowTotalMin > endTotalMin) {
        if (mounted && toast) {
          AppToast.getSnackbar(
            'Clock-in not allowed',
            'Clocking is not allowed after your shift end time',
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.red.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 4),
            icon: const Icon(
                Icons.access_time_filled_rounded, color: Colors.white),
          );
        }
        debugPrint(
            '🚫 [SHIFT BLOCK] Clocking BLOCKED — past shift end ($endTimeStr)');
        return true;
      }

      return false;
    } catch (e) {
      debugPrint(
          '⚠️ [SHIFT BLOCK] Exception: $e — clocking permitted (fail-open)');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════


  // ══════════════════════════════════════════════════════════════════════════
  // PRE-CLOCK-IN CHECKS — each step reuses the existing service / method.
  // Order = cheapest first. `mandatory:false` steps only warn.
  // ══════════════════════════════════════════════════════════════════════════
  List<PreCheck> _buildPreClockInChecks() {
    final gpsProgress = ValueNotifier<String>('');
    Position? fix; // shared between the GPS steps (single fetch)
    bool online = _isOnline;
    Future<TimeCheck>? timeCheck;   // v10.12 (P1 time check): shared by the two time rows

    return [
      PreCheck(
        id: 'session', title: 'Authentication / Session', icon: Icons.badge_rounded,
        timeout: const Duration(seconds: 5),
        run: () async {
          final prefs = await SharedPreferences.getInstance();
          final ok = (prefs.getBool(prefIsAuthenticated) ?? false) &&
              (prefs.get('emp_id') ?? prefs.getString(prefUserId) ?? '').toString().isNotEmpty &&
              (DBHelper.getCompanyCode() ?? prefs.getString(prefCompanyCode) ?? '').isNotEmpty;
          return ok ? const CheckOutcome.pass('Signed in')
              : const CheckOutcome.fail('Not signed in', 'Please log out and log in again.');
        },
      ),
      PreCheck(
        id: 'internet', title: 'Internet Connectivity', icon: Icons.wifi_rounded,
        mandatory: false, timeout: const Duration(seconds: 5),
        run: () async {
          try {
            final r = await Connectivity().checkConnectivity();
            online = r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);
          } catch (_) { online = true; }
          return online ? const CheckOutcome.pass('Online')
              : CheckOutcome.warn('${netOfflineLabel()} — attendance will sync later');
        },
      ),
      PreCheck(
        id: 'devopts', title: 'Developer Options', icon: Icons.developer_mode_rounded,
        actionLabel: 'Open settings', onAction: _openDeveloperSettings,
        run: () async {
          final r = await DeveloperOptionsCheckService.checkAndPost();
          await WfApi.noteCheck('devOptions', r.isDeveloperOptionsEnabled);   // v10.5: sent in `checks`
          if (r.isDeveloperOptionsEnabled && DeveloperOptionsCheckService.bypassForTesting) {
            return const CheckOutcome.warn('Enabled (allowed for testing)');   // TEMP: debug builds only
          }
          return r.isDeveloperOptionsEnabled
              ? const CheckOutcome.fail('Enabled', 'Turn OFF Developer Options in phone Settings.')
              : const CheckOutcome.pass('Disabled');
        },
      ),
      // v10.12 (P1 time check): ONE check (setting + rtt-compensated server offset) feeds both rows.
      // A setting that cannot be read is never shown as "manual"; offline = the offline policy.
      PreCheck(
        id: 'autotime', title: 'Automatic Date & Time', icon: Icons.schedule_rounded,
        actionLabel: 'Open settings', onAction: _openDateSettings,
        run: () async {
          final tc = await (timeCheck = WfTimeCheck.run(measure: online));
          final r = await AutoTimeCheckService.checkAndPost(check: tc);
          if (r.isAutoTimeEnabled != null) await WfApi.noteCheck('autoTime', r.isAutoTimeEnabled!);
          if (tc.autoTime == false) {
            final m = WfTimeCheck.message(tc);
            return CheckOutcome.fail(m.title, m.fix);
          }
          // iOS has no API for this setting (always automatic unless changed by hand, which the
          // server time-mismatch row below catches) — never a warning or a settings nag there.
          if (tc.autoTime == null && Platform.isIOS) return const CheckOutcome.pass('Set by iOS');
          if (tc.autoTime == null) return const CheckOutcome.warn('Could not read the setting');
          final by = tc.timeSource == TimeSource.gnss ? ' · set by GPS'
              : tc.timeSource == TimeSource.network ? ' · set by network' : '';
          return CheckOutcome.pass('Automatic$by');
        },
      ),
      PreCheck(
        id: 'timezone', title: 'Time Zone', icon: Icons.public_rounded,
        actionLabel: 'Open settings', onAction: _openDateSettings,
        timeout: const Duration(seconds: 3),
        run: () async {
          // v10.5 (audit 6): the company's allowed zones (/config), not a fixed Pakistan offset
          final r = await TimezoneCheckService.checkAndPost();
          await WfApi.noteCheck('timezoneAllowed', r.isAllowed);
          if (r.isAllowed) return CheckOutcome.pass('${r.deviceTzName} (${r.deviceOffset})');
          return CheckOutcome.fail('Phone is on ${r.deviceTzName} (${r.deviceOffset})',
              'Set the time zone to ${r.allowed.join(' or ')} in phone Settings → Date & time.');
        },
      ),
      PreCheck(
        id: 'timesync', title: 'Phone time', icon: Icons.sync_alt_rounded,
        run: () async {
          final tc = await (timeCheck ?? WfTimeCheck.run(measure: online));
          final m = WfTimeCheck.message(tc);
          switch (tc.verdict) {
            case TimeVerdict.clockMismatch:
              // Retry: the dialog runs the checks again when the action returns
              return CheckOutcome.fail(m.title, m.fix, actionLabel: 'Retry', onAction: () async {});
            case TimeVerdict.autoTimeOff:
              return const CheckOutcome.warn('Turn on automatic time first');
            case TimeVerdict.unverified:
              // 6 Nov (owner): a skipped comparison is not a mismatch — grey, plain words
              return CheckOutcome.skipped(online
                  ? 'Server time not available now; the server checks the time when the record is sent'
                  : 'No internet; the server checks the time when the record is sent');
            default:
              return CheckOutcome.pass('±${((tc.offsetMs ?? 0).abs() / 1000).round()} s');
          }
        },
      ),
      PreCheck(
        id: 'locsvc', title: 'GPS / Location Services', icon: Icons.location_on_rounded,
        actionLabel: 'Turn on location', onAction: _openLocationSettings,
        timeout: const Duration(seconds: 8),
        run: () async {
          final on = await Geolocator.isLocationServiceEnabled();
          return on ? const CheckOutcome.pass('On')
              : const CheckOutcome.fail('Off', 'Turn on Location in phone Settings.');
        },
      ),
      PreCheck(
        id: 'locperm', title: 'Location Permission', icon: Icons.gpp_good_rounded,
        actionLabel: 'Open settings', onAction: _openAppSettings,
        timeout: const Duration(seconds: 25),
        run: () async {
          final ok = await _checkLocationPermission(context);
          return ok ? const CheckOutcome.pass('Granted')
              : const CheckOutcome.fail('Denied', 'Allow Location permission (Always / While using) for this app.');
        },
      ),
      // v10.10 (audit A4–A6, spec §4): settings that silently break tracking on Android 12+.
      // Warnings only — the server, not the phone, decides whether a punch counts.
      PreCheck(
        id: 'precise', title: 'Precise Location', icon: Icons.my_location_rounded,
        actionLabel: 'Open settings', onAction: _openAppSettings,
        mandatory: false, timeout: const Duration(seconds: 5),
        run: () async {
          try {
            final a = await Geolocator.getLocationAccuracy();
            return a == LocationAccuracyStatus.reduced
                ? const CheckOutcome.warn('Approximate only — turn on "Use precise location" for this app')
                : const CheckOutcome.pass('Precise');
          } catch (_) {
            return const CheckOutcome.pass('');
          }
        },
      ),
      if (Platform.isAndroid)
        PreCheck(
          id: 'notif', title: 'Notifications', icon: Icons.notifications_active_rounded,
          actionLabel: 'Allow',
          onAction: () async {
            final st = await ph.Permission.notification.requestOnce();
            if (!st.isGranted) await _openAppSettings();
          },
          mandatory: false, timeout: const Duration(seconds: 5),
          run: () async {
            final st = await ph.Permission.notification.status;
            return st.isGranted
                ? const CheckOutcome.pass('Allowed')
                : const CheckOutcome.warn('Off — reminders and the tracking notice will not show');
          },
        ),
      if (Platform.isAndroid)
        PreCheck(
          id: 'alarms', title: 'Alarms & Reminders', icon: Icons.alarm_rounded,
          // Run 1 (A3): this warning had no fix button. The request opens the
          // system "Alarms & reminders" page for this app (Android 12+).
          actionLabel: 'Allow',
          onAction: () async {
            final st = await ph.Permission.scheduleExactAlarm.requestOnce();
            if (!(st.isGranted || st.isLimited)) await _openAppSettings();
          },
          // Phase 0 (17 Oct audit M1): required. Off by default on Android 14+ installs; without it
          // the automatic clock-out at shift end fires late (an inexact alarm) — or only when the
          // app is opened — and the hours are wrong. Android 11 and older have no such setting.
          mandatory: true, timeout: const Duration(seconds: 5),
          run: () async {
            final st = await ph.Permission.scheduleExactAlarm.status;
            return st.isGranted || st.isLimited
                ? const CheckOutcome.pass('Allowed')
                : const CheckOutcome.fail('Off', 'Allow "Alarms & reminders" — without it the automatic clock-out at the end of your shift can come late.');
          },
        ),
      PreCheck(
        id: 'gpsfix', title: 'GPS Fix & Accuracy', icon: Icons.gps_fixed_rounded,
        timeout: Duration(seconds: gpsWaitSec(offline: !netOnline(online)) + 5),
        progress: gpsProgress,
        run: () async {
          // Run 2 retest (F68): location off → fail at once (asking opened Google's prompt each time)
          if (!await Geolocator.isLocationServiceEnabled()) {
            return const CheckOutcome.fail('No GPS fix', 'Turn on Location first.');
          }
          // v10.10 (audit S1): a fresh fix only (≤10 s old, up to 30 s, asked again every 3 s) —
          // never the phone's last-known position, which could be from somewhere else
          // owner (30 Oct): offline the phone finds satellites with no internet help — 90 s, not 30
          final wait = gpsWaitSec(offline: !netOnline(online));
          final left = ValueNotifier<int>(wait);
          void show() => gpsProgress.value = 'Waiting for GPS · ${left.value} s';
          left.addListener(show);
          show();
          try {
            fix = await WfFreshFix.get(wait: Duration(seconds: wait), secondsLeft: left);
          } finally {
            left.removeListener(show);
            left.dispose();
          }
          if (fix == null) {
            // owner (30 Oct): a popup says what to do (offline indoors there is no signal at all)
            if (mounted) unawaited(NoGpsDialog.showForClockIn(context));
            return const CheckOutcome.fail('No GPS fix', 'Move to an open area / near a window and re-check.');
          }
          _preflightAccuracy = fix!.accuracy;
          final a = fix!.accuracy;
          // v10.10 (week 3): the company's GPS rule (/config.gpsRules.maxAccuracyM), else 150 m.
          // Still a warning here — the server rechecks the punch with the reported accuracy.
          final maxAcc = WfPolicy.intAt(WfPolicy.snapshot, const ['gpsRules', 'maxAccuracyM'], 150, min: 5, max: 5000);
          if (a > maxAcc) return CheckOutcome.warn('±${a.toStringAsFixed(0)} m — weak signal (limit $maxAcc m)');
          return CheckOutcome.pass('±${a.toStringAsFixed(0)} m');
        },
      ),
      PreCheck(
        id: 'mock', title: 'Mock / Fake Location', icon: Icons.shield_rounded,
        actionLabel: 'Open settings', onAction: _openDeveloperSettings,
        run: () async {
          if (fix?.isMocked == true) {
            // Same table as during tracking (FakeGpsLog → fake-GPS endpoint).
            unawaited(FakeGpsLog.checkAndReport(fix!));
            // v10.10 (week 3): the company's rule /config.gpsRules.mockLocation — refuse (no
            // clock-in) or flag (allowed; the punch carries the mock flag and the server flags it).
            // Phase 0 (17 Oct, owner's ruling): refused for every company.
            if (WfPolicy.kMockAlwaysRefused || WfPolicy.mockLocationOf(WfPolicy.snapshot) == 'refuse') {
              return const CheckOutcome.fail('Mock location detected',
                  'Disable "Mock location app" in Developer Options / uninstall the fake-GPS app.');
            }
            return const CheckOutcome.warn('Mock location detected — your company will see this clock-in flagged');
          }
          if (fix == null) return const CheckOutcome.warn('Not checked — no GPS fix');   // run 2 retest (F68)
          final r = await GpsFraudDetectionService.runChecks(accuracyMeters: _preflightAccuracy);
          if (r.fraudLevel == 'FAKE_GPS') {
            return CheckOutcome.fail('Fake GPS', r.reason.isEmpty ? 'Disable fake-GPS apps and re-check.' : r.reason);
          }
          if (r.fraudLevel == 'SUSPICIOUS') return CheckOutcome.warn(r.reason);
          // Run 1 (A8): "Passed · 5 satellites" read as if satellites were the mock result
          return const CheckOutcome.pass('No mock location');
        },
      ),
      PreCheck(
        id: 'geofence', title: 'Work Site (Geofence)', icon: Icons.fence_rounded,
        actionLabel: 'Select work site', onAction: _pickWorkSite,
        // 26 Oct (stale-data audit): room for one /config re-read (8 s) before a site refusal
        timeout: const Duration(seconds: 32),
        run: () async {
          // 26 Oct (stale-data audit): a refusal built on the saved sites (outside the site) is
          // judged again once on a fresh /config when online — HR may have moved / added the site
          final first = await _geofenceOutcome();
          if (first.status != CheckStatus.fail || !first.fromConfig) return first.outcome;
          if (!await _freshenConfigBeforeRefusal()) return first.outcome;
          return (await _geofenceOutcome()).outcome;
        },
      ),
    ];
  }

  /// The geofence row's verdict on the saved /config sites; [fromConfig] = a refusal the site data
  /// decided (not location off / weak GPS), worth one re-check on a fresh copy.
  Future<({CheckOutcome outcome, CheckStatus status, bool fromConfig})> _geofenceOutcome() async {
    ({CheckOutcome outcome, CheckStatus status, bool fromConfig}) r(CheckOutcome o, {bool cfg = false}) =>
        (outcome: o, status: o.status, fromConfig: cfg);
    final prefs = await SharedPreferences.getInstance();
    final flag = (prefs.getString('geoFencing') ?? 'yes').toLowerCase().trim();
    if (flag == 'no') return r(const CheckOutcome.pass('Not required'));
    final lat = prefs.getDouble('selected_lat');
    final lng = prefs.getDouble('selected_lng');
    final radius = prefs.getDouble('selected_radius');
    final name = prefs.getString('selected_location_name') ?? '';
    if (lat == null || lng == null || radius == null || name.isEmpty) {
      return r(const CheckOutcome.fail('No work site selected', 'Select your work site first.'));   // a re-read picks nothing
    }
    // Run 2 retest (F68): no position can be taken with location off — say so, ask nothing
    if (!await Geolocator.isLocationServiceEnabled()) {
      return r(const CheckOutcome.fail('Location is off', 'Turn on Location, then re-check.'));
    }
    // 17 Oct (Work-Force rule): the server's own check — weak GPS, inside, or within
    // min(edgeToleranceM, accuracy) of the edge — so the phone never blocks a clock-in the
    // server would accept (or passes one it would refuse)
    final sites = await WfSites.mine();
    final id = prefs.getString(WfConfig.kSelectedLocationId);
    final site = sites.where((x) => x.id == id).firstOrNull ?? sites.where((x) => x.name == name).firstOrNull;
    if (site != null) {
      final fix = await WfFreshFix.get(wait: const Duration(seconds: 15));
      final c = WfSites.check(site, fix?.latitude, fix?.longitude, accuracyM: fix?.accuracy);
      return r(switch (c.state) {
        SiteState.inside => CheckOutcome.pass('Inside "$name"'),
        SiteState.atEdge => CheckOutcome.pass('At the edge of "$name" — allowed'),
        SiteState.outside => CheckOutcome.fail('${distanceText(c.outsideM ?? 0)} outside "$name"',
            'Move closer and re-check — "View on map" on the Home screen shows the way.'),
        SiteState.notPrecise => CheckOutcome.fail('GPS too weak (±${(c.accuracyM ?? 0).round()} m)',
            'Step outside or wait a moment, then re-check.'),
        SiteState.unknown => const CheckOutcome.fail('No GPS position yet', 'Wait a moment, then re-check.'),
      }, cfg: c.state == SiteState.outside);
    }
    final ok = await _isWithinGeofence(
      allowedLat: lat, allowedLng: lng, radiusMeters: radius,
      shapeCoords: prefs.getString('selected_shape_coords'),
      shapeType: prefs.getString('selected_shape_type'),
    );
    return ok ? r(CheckOutcome.pass('Inside "$name"'))
        : r(CheckOutcome.fail('Outside "$name"', 'Reach the work site and re-check, or select the right work site.'),
            cfg: true);
  }

  /// Run 1 (A10): after clock-out the card went fully blank; today's in/out times
  /// are kept (display only) so the card can still show them until midnight.
  static const String _kCardLastIn = 'card_last_session_in';
  static const String _kCardLastOut = 'card_last_session_out';
  Future<void> _rememberTodaySession(SharedPreferences prefs, DateTime? inAt, DateTime outAt) async {
    try {
      if (inAt == null) {
        await prefs.remove(_kCardLastIn);
      } else {
        await prefs.setString(_kCardLastIn, inAt.toIso8601String());
      }
      await prefs.setString(_kCardLastOut, outAt.toIso8601String());
      _cardLastIn = inAt;
      _cardLastOut = outAt;
      // Phone test 23 Nov (DCODE): the card's refresh right after a clock-out ran before this session
      // was kept and showed the previous clock-out's day line ("2 sessions" for the 3rd) until the
      // next refresh ~15 s later — read again now that it is kept (the 30-s throttle skipped)
      _refreshCardShiftInfo(force: true);
    } catch (e) {
      debugPrint('⚠️ [CARD] could not keep today\'s session: $e');
    }
  }

  /// Opens the work-site picker (Home card and the pre-check's "Select work
  /// site" button). The picker saves the choice itself; this mirrors it and
  /// refreshes the card.
  Future<void> _pickWorkSite() async {
    final result = await Get.to<Map<String, dynamic>>(
      () => const LocationSelectionScreen(),
      transition: Transition.rightToLeft,
      duration: const Duration(milliseconds: 300),
    );
    if (result == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(WfConfig.kSelectedLocationId, '${result['location_id'] ?? ''}');   // v10.5: the uuid
    await prefs.setString('selected_location_name', result['location_name'] ?? '');
    await prefs.setDouble('selected_lat', (result['lat'] ?? 0.0).toDouble());
    await prefs.setDouble('selected_lng', (result['lng'] ?? 0.0).toDouble());
    await prefs.setDouble('selected_radius', (result['radius'] ?? 100).toDouble());
    final shapeC = result['shape_coords']?.toString();
    final shapeT = result['shape_type']?.toString();
    if (shapeC != null) {
      await prefs.setString('selected_shape_coords', shapeC);
    } else {
      await prefs.remove('selected_shape_coords');
    }
    if (shapeT != null) {
      await prefs.setString('selected_shape_type', shapeT);
    } else {
      await prefs.remove('selected_shape_type');
    }
    _refreshCardShiftInfo(force: true);
  }

  // Run 1 (A3): the pre-check's "Open settings" targets.
  static const _autoTimeChannel = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/auto_time_check');
  static const _locationChannel = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');
  Future<void> _openDateSettings() => openSettingsAndWaitForReturn(() async {
        try { await _autoTimeChannel.invokeMethod('openDateTimeSettings'); } catch (_) { await ph.openAppSettings(); }
      });
  Future<void> _openDeveloperSettings() => openSettingsAndWaitForReturn(() async {
        try { await _locationChannel.invokeMethod('openDeveloperSettings'); } catch (_) { await ph.openAppSettings(); }
      });
  Future<void> _openAppSettings() => openSettingsAndWaitForReturn(() async { await ph.openAppSettings(); });
  Future<void> _openLocationSettings() =>
      openSettingsAndWaitForReturn(() async { await Geolocator.openLocationSettings(); });

  // ── v10.6 (audit 4): ONE owner of the clock-in / clock-out loading dialog ──────────────────
  // Phase 0 (17 Oct audit, "UI stuck"): held from the moment it is shown and closed by its own
  // route. Before, close popped the TOP route of the dialog's context (a dialog opened on top of
  // the spinner), and a close before the first frame did nothing, so the spinner stayed.
  OwnedDialog<void>? _loading;
  void _showLoading(Color color) {
    _closeLoading();
    _loading = OwnedDialog.show<void>(context,
        builder: (_) => Center(
              child: SizedBox(
                width: 80,
                height: 80,
                child: CircularProgressIndicator(strokeWidth: 3, valueColor: AlwaysStoppedAnimation<Color>(color)),
              ),
            ));
  }

  /// Closes the loading dialog if it is open — never another route.
  void _closeLoading() {
    _loading?.close();
    _loading = null;
  }

  Future<void> _handleClockIn(BuildContext context) async {
    debugPrint('🎯 [TIMERCARD] ===== CLOCK-IN STARTED =====');
    final clockInStart = DateTime.now();

    // ══════════════════════════════════════════════════════════════════════
    // ✅ GPS INTERVAL — Har Clock In pe fresh value fetch karo (fire-and-forget).
    // Online ho to naya interval prefs mein update ho jayega aur agla bulk-tracker
    // tick usay turant pick kar lega (dynamic, restart ki zaroorat nahi).
    // Offline ho to yeh call fail ho jayegi aur EXISTING cached value
    // (jo pichle successful fetch — jaise login — se aayi thi) use hoti rahegi.
    // ══════════════════════════════════════════════════════════════════════
    unawaited(Get.find<LoginRepository>().refreshGpsIntervalForCurrentUser());

    // ══════════════════════════════════════════════════════════════════════
    // ✅ AUTO TIME CHECK — Sabse pehla gate (baaki sab checks se pehle)
    // Android "Automatic Date & Time" disabled ho to Clock In BLOCK karo
    // Saath hi EMP_AUTO_TIME_LOG table mein log bhi post hoga
    // ══════════════════════════════════════════════════════════════════════
    // final autoTimeResult = await AutoTimeCheckService.checkAndPost();


    debugPrint(
        '✅ [AUTOTIME] Automatic Date & Time ON — proceeding with Clock In');

    // ══════════════════════════════════════════════════════════════════════
    // ✅ SERVER TIME SYNC CHECK — Sirf ONLINE hone par check karo
    // Offline hai to seedha proceed karo, server time check skip karo
    // ══════════════════════════════════════════════════════════════════════
    // v10.12 (P1 time check): blocked only for a setting READ as off or a measured clock
    // mismatch; offline / unreadable = unverified → the offline policy (allowed).
    while (true) {
      final timeSyncResult = await TimeSyncService.validateDeviceTime(
          check: await WfTimeCheck.run(measure: _isOnline));
      if (timeSyncResult.isValid) {
        debugPrint('✅ [TIMESYNC] ${timeSyncResult.verdict} — proceeding with Clock In');
        break;
      }
      final mismatch = timeSyncResult.verdict == TimeVerdict.clockMismatch;
      String choice = 'close';
      if (context.mounted) {
        choice = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AppDialog(
            icon: Icons.sync_problem_rounded,
            tone: ChipTone.danger,
            title: mismatch ? 'Phone clock not synced yet' : 'Automatic time is off',
            message: timeSyncResult.message,
            actions: [
              AppButton(
                label: 'Close',
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () => Navigator.of(ctx).pop('close'),
              ),
              AppButton(
                label: 'Open settings',
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () => Navigator.of(ctx).pop('settings'),
              ),
              if (mismatch)
                AppButton(
                  label: 'Retry',
                  height: 48,
                  onPressed: () => Navigator.of(ctx).pop('retry'),
                ),
            ],
          ),
        ) ?? 'close';
      }
      if (choice == 'settings') {
        await _openDateSettings();
        continue;
      }
      if (choice == 'retry') continue;
      debugPrint('❌ [TIMESYNC] Clock-in BLOCKED — ${timeSyncResult.verdict}');
      return;
    }

    // ══════════════════════════════════════════════════════════════════════
    // ── 0. SHIFT END BLOCK CHECK ──────────────────────────────────────────
    // ══════════════════════════════════════════════════════════════════════
    // §30.4: after a sign-in, no clock-in until the server confirms the set-up
    // Owner (21 Oct, Pixel): every stop below names its reason in the log and tells the user —
    // the first tap after a fresh start ended here with nothing on screen.
    if (await WfSetup.required()) {
      debugPrint('📋 [CLOCK-IN] set-up not finished — opening the set-up screen');
      if (!context.mounted) {
        debugPrint('🚫 [CLOCK-IN] stopped: Home left before the set-up screen opened');
        return;
      }
      // E2E 21 Nov (TECNO, DS): the screen closed by itself because the server said "ready", yet
      // the clock-in stopped with "Connect to the internet" while online — the answer had already
      // cleared the gate. Only a gate that is still closed stops the clock-in.
      if (!await SetupScreen.open(context) && await WfSetup.required()) {
        final why = await WfSetup.firstFailedText();
        debugPrint('🚫 [CLOCK-IN] stopped: set-up not finished ($why)');
        bool online = false;
        try { online = (await WfNet.check()).any((c) => c != ConnectivityResult.none); } catch (_) {}
        AppToast.getSnackbar(
          'Finish set-up to clock in',
          why == null || why == 'not checked yet'
              ? (online
                  ? 'The server has not confirmed this phone yet. Tap Clock in again in a moment.'
                  : 'The phone is not ready yet. Connect to the internet and tap Clock in again.')
              : why,
          snackPosition: SnackPosition.TOP,
          backgroundColor: Colors.orange.shade800,
          colorText: Colors.white,
          duration: const Duration(seconds: 5),
          icon: const Icon(Icons.pending_actions_rounded, color: Colors.white),
        );
        return;
      }
      debugPrint('✅ [CLOCK-IN] set-up finished — continuing');
    }
    // v1.14.0 (§4.2b): the old-ID window ended (employee with an e-mail) — no new clock-in;
    // what is unsent is sent, then the e-mail sign-in
    if (await WfLoginEmailNotice.oldIdEnded()) {
      debugPrint('🚫 [CLOCK-IN] stopped: old-ID window ended');
      await WfWipe.signOutAndWipe(message: WfSessionEnd.message(reason: 'legacy_window_ended'),
          reason: 'legacy window ended at clock-in');
      return;
    }
    if (await _isShiftEndBlocked()) {
      debugPrint('🚫 [CLOCK-IN] stopped: shift-end rule');
      return;
    }

    // ── 0b. BEFORE SHIFT BLOCK CHECK ──────────────────────────────────────
    if (await _isBeforeShiftBlocked()) {
      debugPrint('🚫 [CLOCK-IN] stopped: before-shift rule');
      return;
    }

    // ── 0c. PLACE REQUIRED (MOBILE_API §6 employee.mustPickPlace, 28 Oct) — before the camera,
    // also offline (the server would refuse PLACE_REQUIRED)
    try {
      final prefs0 = await SharedPreferences.getInstance();
      if (WfConfig.placeMissing(await WfConfig.cached(), prefs0.getString(WfConfig.kSelectedLocationId))) {
        AppToast.getSnackbar('Choose your work place', AttendanceViewModel.clockInRefusalWords['PLACE_REQUIRED']!,
            snackPosition: SnackPosition.TOP);
        debugPrint('🚫 [CLOCK-IN] stopped: place required');
        return;
      }
    } catch (_) {}

    // ══════════════════════════════════════════════════════════════════════
    // ✅ PRE-CLOCK-IN VALIDATION — animated checklist, all existing gates in
    //    one place. Camera and record creation only after every mandatory
    //    check passes. (Shift-window checks above keep their own dialogs.)
    // ══════════════════════════════════════════════════════════════════════
    _preflightOk = false;
    _preflightAccuracy = 999.0;
    if (!context.mounted) {
      debugPrint('🚫 [CLOCK-IN] stopped: Home left before the device check');
      return;
    }
    // Run 2 (F15): each step's latest result, so a clock-in the app stopped is reported
    final failed = <String, String>{};
    final checks = [
      for (final c in _buildPreClockInChecks())
        PreCheck(
          id: c.id, title: c.title, icon: c.icon, mandatory: c.mandatory, timeout: c.timeout,
          progress: c.progress, actionLabel: c.actionLabel, onAction: c.onAction,
          run: () async {
            final o = await c.run();
            if (c.mandatory && o.status == CheckStatus.fail) {
              failed[c.id] = [o.detail, if ((o.fix ?? '').isNotEmpty) o.fix!].join(' — ');
            } else {
              failed.remove(c.id);
            }
            return o;
          },
        ),
    ];
    final bool preflightPassed = await PreClockInCheckDialog.run(context, checks);
    if (!preflightPassed) {
      debugPrint('🚫 [CLOCK-IN] Blocked by pre-clock-in validation');
      if (failed.isNotEmpty) unawaited(WfClockInBlocked.report(failed));
      return;
    }
    _preflightOk = true;
    if (!context.mounted) return;

    // ── 1. CAMERA CAPTURE ──────────────────────────────────────────────────
    // Only when the company's selfie policy asks for it (GET /config → selfie.clockIn).
    final bool clockInSelfie = await WfConfig.selfieRequired(clockIn: true);
    final Uint8List? clockInPhotoBytes = clockInSelfie ? await _captureClockInPhoto() : null;

    if (clockInSelfie && (clockInPhotoBytes == null || clockInPhotoBytes.isEmpty)) {
      AppToast.getSnackbar(
        'Photo required',
        'Please capture a photo to clock in',
        snackPosition: SnackPosition.TOP,
        backgroundColor: Colors.orange.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 3),
        icon: const Icon(Icons.camera_alt, color: Colors.white),
      );
      return;
    }

    debugPrint('📸 [TIMERCARD] clock-in selfie: ${clockInSelfie ? '${clockInPhotoBytes?.length} bytes' : 'not required by the policy'}');

    // ── 2. LOADING DIALOG ──────────────────────────────────────────────────
    _showLoading(Colors.green);   // v10.6: closed only by _closeLoading (never "whatever is on top")

    // v10.6 (audit): no watchdog — it popped whatever route was on top after 90 s; every step of
    // the clock-in has its own time limit and every exit closes the loading dialog itself.

    try {
      // ── 3. PARALLEL CHECKS (prefs + permission + location service) ────────
      // ✅ FIX (iOS hang): each future now has its own timeout so a single
      // stuck call (e.g. isLocationAvailable() waiting on a native iOS
      // callback that never fires) can't keep Future.wait — and therefore
      // the loading dialog — stuck indefinitely.
      if (!context.mounted) return;
      final results = await Future.wait([
        SharedPreferences.getInstance(),
        _preflightOk
            ? Future<bool>.value(true) // already verified by the checklist
            : _checkLocationPermission(context)
            .timeout(const Duration(seconds: 20), onTimeout: () {
          debugPrint('⏱️ [CLOCK-IN] _checkLocationPermission timed out');
          return false;
        }),
        _preflightOk
            ? Future<bool>.value(true)
            : attendanceViewModel.isLocationAvailable()
            .timeout(const Duration(seconds: 20), onTimeout: () {
          debugPrint('⏱️ [CLOCK-IN] isLocationAvailable timed out');
          return false;
        }),
      ]);

      final prefs = results[0] as SharedPreferences;
      final hasPermission = results[1] as bool;
      final locationAvailable = results[2] as bool;

      if (!hasPermission || !locationAvailable) {
        _closeLoading();
        AppToast.getSnackbar(
          'Location Required',
          'Please enable Location Services and Permissions',
          snackPosition: SnackPosition.TOP,
          backgroundColor: Colors.red.shade700,
          colorText: Colors.white,
        );
        return;
      }

      // v10.5: travel is WfTravel (D-100) — the old TravelViewModel flow is gone

      // ── 4. GEOFENCING CHECK ───────────────────────────────────────────────
      final String geoFencingFlag =
      (prefs.getString('geoFencing') ?? 'yes').toLowerCase().trim();
      final bool isGeoFencingRequired = geoFencingFlag != 'no';

      debugPrint('🔍 [GEOFENCE] geo_fencing flag = "$geoFencingFlag" '
          '| enforced = $isGeoFencingRequired');

      final double? savedLat = prefs.getDouble('selected_lat');
      final double? savedLng = prefs.getDouble('selected_lng');
      final double? savedRadius = prefs.getDouble('selected_radius');
      final String savedName = prefs.getString('selected_location_name') ?? '';
      final String? savedShapeCoords = prefs.getString('selected_shape_coords');
      final String? savedShapeType = prefs.getString('selected_shape_type');

      if (isGeoFencingRequired && !_preflightOk) { // checklist already verified it
        // ── 4a. No location selected ─────────────────────────────────────────
        if (savedLat == null || savedLng == null || savedRadius == null ||
            savedName.isEmpty) {
          _closeLoading();
          AppToast.getSnackbar(
            'Location required',
            'Please select a customer location first before clocking in.',
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.orange.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 4),
            icon: const Icon(Icons.location_off, color: Colors.white),
          );
          debugPrint('❌ [GEOFENCE] Clock-in BLOCKED — no location selected');
          return;
        }

        // ── 4b. GPS distance / polygon check ────────────────────────────────
        debugPrint('🔍 [GEOFENCE] Checking GPS distance from "$savedName" '
            '| shape_type=$savedShapeType');

        final bool withinGeofence = await _isWithinGeofence(
          allowedLat: savedLat,
          allowedLng: savedLng,
          radiusMeters: savedRadius,
          shapeCoords: savedShapeCoords,
          shapeType: savedShapeType,
        );

        if (!withinGeofence) {
          // v10.5 (audit 11): the phone's own geofence maths is only a warning — the server decides
          // (an online clock-in outside the fence comes back refused with the real distance).
          AppToast.getSnackbar(
            'Check your location',
            'You may be outside "$savedName". The server will check your position.',
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.orange.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 3),
            icon: const Icon(Icons.location_searching, color: Colors.white),
          );
        }
        debugPrint(
            '✅ [GEOFENCE] GPS check passed — user is within "$savedName"');
      } else {
        debugPrint(
            '✅ [GEOFENCE] Skipped — geo_fencing is NO for this employee');
      }

      // ══════════════════════════════════════════════════════════════════════
      // ── 4c. GPS FRAUD DETECTION — CHECK 1: Satellite Count ────────────────
      //
      // POSITION: After geofence check (a fresh GPS fix was just obtained),
      //           BEFORE the clock-in API call.
      //
      // We re-use the last known position for accuracy (avoids a second
      // getCurrentPosition call since the geofence check just fetched one).
      //
      // Rules (see GpsFraudDetectionService for full detail):
      //   FAKE_GPS    → satellites == 0 AND accuracy < 10 m (impossible combo)
      //   SUSPICIOUS  → satellites  < 4 outdoors
      //
      // The result is posted to /api/gps-fraud-log (fire-and-forget).
      // Clock-in is NOT blocked here — the log is informational only.
      // Change the `if (fraudResult.isSuspicious)` block below to `return`
      // if you want to hard-block fraudulent check-ins in the future.
      // ══════════════════════════════════════════════════════════════════════

      debugPrint('');
      debugPrint('🛰️  [CLOCK-IN] ── GPS Fraud Check (CHECK 1) ──');

      // Get accuracy from the most-recent fix (just obtained by geofence step)
      double gpsAccuracyForFraudCheck = _preflightOk ? _preflightAccuracy : 999.0;
      try {
        final Position? lastPos = _preflightOk ? null : await Geolocator.getLastKnownPosition();
        if (lastPos != null) {
          gpsAccuracyForFraudCheck = lastPos.accuracy;
          debugPrint('🛰️  [CLOCK-IN] Last known position accuracy: '
              '${gpsAccuracyForFraudCheck.toStringAsFixed(1)} m');
        } else {
          debugPrint('🛰️  [CLOCK-IN] getLastKnownPosition returned null — '
              'using fallback accuracy 999 m (rule A will not fire)');
        }
      } catch (e) {
        debugPrint(
            '⚠️  [CLOCK-IN] Could not read last known position for fraud check: $e '
                '— using fallback accuracy 999 m');
      }

      // Fraud check already ran (and was logged) inside the checklist.
      final GpsFraudResult fraudResult = _preflightOk
          ? const GpsFraudResult(isSuspicious: false, reason: '', satellitesUsed: -1,
          accuracyMeters: 0, fraudLevel: 'CLEAN')
          : await GpsFraudDetectionService.runChecks(
        accuracyMeters: gpsAccuracyForFraudCheck,
      );

      debugPrint('🛰️  [CLOCK-IN] GPS Fraud Result: ${fraudResult.fraudLevel}  '
          'satellites=${fraudResult.satellitesUsed}  '
          'accuracy=${fraudResult.accuracyMeters.toStringAsFixed(1)}m  '
          'suspicious=${fraudResult.isSuspicious}');

      if (fraudResult.fraudLevel == 'FAKE_GPS') {
        debugPrint(
            '🚨 [CLOCK-IN] FAKE_GPS detected — logged to server (clock-in proceeds)');
      } else if (fraudResult.fraudLevel == 'SUSPICIOUS') {
        debugPrint(
            '⚠️  [CLOCK-IN] SUSPICIOUS satellite count — logged to server (clock-in proceeds)');
      } else {
        debugPrint('✅  [CLOCK-IN] GPS fraud check CLEAN — no anomalies');
      }
      debugPrint('');

      // ── 5. CLEAR FROZEN STATE ─────────────────────────────────────────────
      await prefs.remove(KEY_IS_TIMER_FROZEN);
      await prefs.remove(KEY_FROZEN_DISPLAY_TIME);

      // ── 6. READ EMPLOYEE DATA ─────────────────────────────────────────────
      final String empId = _safePrefsString(prefs, 'emp_id');
      final String empName = _safePrefsStringFallback(prefs, [
        'emp_name', 'empName', 'employee_name', 'name', 'userName', 'user_name',
      ]);
      final String job = _safePrefsStringFallback(prefs, [
        'job', 'designation', 'role', 'emp_job', 'position', 'jobTitle',
      ]);
      final String city = _safePrefsStringFallback(prefs, [
        'city', 'emp_city', 'location',
      ]);

      debugPrint(
          '👤 [CLOCK-IN] empId=$empId | empName=$empName | job=$job | city=$city');

      // v10.5 (audit 12): no GPX trail file any more (it was written to Downloads)
      const filePath = '';

      // ── 8. ATTENDANCE CLOCK-IN ─────────────────────────────────────────────
      // ✅ FIX (iOS hang): this is the API call (with photo upload) most
      // likely to stall on a slow/unstable iOS network connection with no
      // built-in timeout. Capping it turns an indefinite hang into a clear
      // error the user can retry, instead of a frozen spinner.
      // clockIn() now returns as soon as the local row is durable (< 1 s);
      // GPS/geocode/POST run in the background inside the VM. The old 40 s
      // timeout fired while the VM was already clocked-in, which showed
      // "Failed" and skipped every step below (no tracking, no timers).
      // v10.5 (audit 3): online, the server decides first; a refusal changes nothing on the phone
      final String? refused = await attendanceViewModel.clockIn(
        empId: empId,
        empName: empName,
        job: job,
        city: city,
        photoBytes: clockInPhotoBytes,
      );
      if (refused != null) {
        _closeLoading();
        if (context.mounted) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              icon: const Icon(Icons.block_rounded, color: Colors.red, size: 34),
              title: const Text('Clock-in not accepted'),
              content: Text(refused),
              actions: [
                // 28 Oct (§7): a time zone the company does not allow — straight to the phone's setting
                if (Platform.isAndroid && attendanceViewModel.lastClockInRefusalCode == 'TIMEZONE_NOT_ALLOWED')
                  TextButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      unawaited(runHealthFix(context, HealthFix.dateSettings));
                    },
                    child: const Text('Open date & time settings'),
                  ),
                TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK')),
              ],
            ),
          );
        }
        // Phase 0 (17 Oct audit A1): the server has another open session — offer it (continue on
        // this phone, or close it), as after a reinstall, instead of pretending this one counted
        if (attendanceViewModel.lastClockInRefusalCode == 'ALREADY_CLOCKED_IN' && context.mounted) {
          unawaited(SessionRecoveryDialog.checkAndShow(context, force: true,
              known: ServerSession.fromRefusal(attendanceViewModel.lastOpenSession)));
        }
        return;
      }

      // 28 Oct (§7.1): the server's notes about this phone (root, fake GPS, weak GPS …) — shown,
      // never blocking; exempt tests give none
      final warn = attendanceViewModel.lastClockInWarnings;
      if (warn.isNotEmpty) {
        AppToast.getSnackbar('Clocked in — note about this phone', warn.join('\n'),
            snackPosition: SnackPosition.BOTTOM, duration: const Duration(seconds: 6));
      }

      // Show the compatibility warning only after a successful clock-in.
      // 27 Oct (prod ERR-2UQ228): the channel exists only on Android
      if (Platform.isAndroid) {
        unawaited(const MethodChannel(
          'com.metaxperts.GPS_Workforce_Monitor/compatibility_warning',
        ).invokeMethod('showLegacyAndroidWarning').then((_) {}, onError: (_) {}));
      }

      // ── 9. START GPS TRACKING ──────────────────────────────────────────────
      await locationViewModel.onClockIn()
          .timeout(const Duration(seconds: 20), onTimeout: () {
        debugPrint(
            '⏱️ [CLOCK-IN] locationViewModel.onClockIn timed out — continuing anyway');
      });
      debugPrint(
          '✅ [CLOCK-IN] GPS tracking started via locationViewModel.onClockIn()');

      // ── 10. UI UPDATE ──────────────────────────────────────────────────────
      setState(() {
        _localElapsedTime = '00:00:00';
        _elapsedRx.value = '00:00:00';
        locationViewModel.isClockedIn.value = true;
        attendanceViewModel.isClockedIn.value = true;
      });

      // ── 11. START TIMERS ───────────────────────────────────────────────────
      _startLocalBackupTimer();
        _scheduleShiftEndClockOut();
      _startPermissionMonitoring();

      // An overtime session (a clock-in after the shift ended) is closed by the same deadline as
      // every other session: WfShiftClock.deadline gives it 'Overtime End - Auto Clockout' at
      // clock-in + the allowed overtime minutes; the native LocationMonitorService alarm reads the
      // same deadline when the app is closed.

      // ── Auto location POST — clock-in ke baad har 5 min mein ──────────────

      // ── Bulk GPS tracker ───────────────────────────────────────────────────
      LocationBulkTracker.instance.start();

      // ── Battery monitoring ─────────────────────────────────────────────────
      _startBatteryMonitoring();
      unawaited(BatteryConsumptionService.saveClockInBattery());

      // ── 12. CLOSE LOADING DIALOG ───────────────────────────────────────────
      _closeLoading();

      startShiftForegroundTask(); // "Shift Active" notification for this shift only
      AppFeedback.play(FeedbackKind.success);   // v10.10 (feel)
      AppToast.getSnackbar(
        'Clocked in',
        isGeoFencingRequired
            ? 'GPS tracking started at "$savedName"'
            : 'GPS tracking started',
        snackPosition: SnackPosition.TOP,
        backgroundColor: const Color(0xFF1C43A8),
        colorText: Colors.white,
        duration: const Duration(seconds: 2),
      );
      // Build 97 (D-186 full, 1.36): an overtime clock-in the server has not answered in 30 s
      // (offline / slow) gets its note from the day's rules
      unawaited(WfOvertimeRules.localNoteLater(DateTime.now()));

      // v10.5 (audit 12): no on-phone geofence-exit poll — the server judges exits from the points

      // ── Background service (v7: no MQTT; positions go only to our server) ──
      final serviceOk = await _bgTracker.clockIn(
        deviceId: empId,
        companyCode: prefs.getString(prefCompanyCode) ?? '',
        empName: empName,
      );
      // iOS: only "While Using" location → tracking while the app is open; a quiet note, no error
      if (Platform.isIOS && serviceOk &&
          (BackgroundTracker.iosLocationAccess == 'whenInUse' || BackgroundTracker.iosLocationAccess == 'denied')) {
        AppToast.getSnackbar(
          'Tracking while the app is open',
          'To keep recording your shift in the background, set Location to "Always" in Settings.',
          snackPosition: SnackPosition.TOP,
          backgroundColor: const Color(0xFF1C43A8),
          colorText: Colors.white,
          duration: const Duration(seconds: 4),
        );
      } else if (Platform.isIOS && serviceOk) {
        // owner (22 Oct): iOS stops tracking a swiped-away app until the phone moves — a reminder
        // after the clock-in toast
        unawaited(Future.delayed(const Duration(milliseconds: 2500), () => AppToast.getSnackbar(
          'Keep the app open in the background',
          'Please don\'t swipe the app away during your shift. iPhone pauses tracking until you move.',
          snackPosition: SnackPosition.TOP,
          backgroundColor: const Color(0xFF1C43A8),
          colorText: Colors.white,
          duration: const Duration(seconds: 5),
        )));
      }
      if (!serviceOk) {
        debugPrint('⚠️ Background service not started — locations are queued on the phone');
        AppToast.getSnackbar(
          'Offline mode',
          'GPS data will sync when connected',
          snackPosition: SnackPosition.TOP,
          backgroundColor: Colors.orange.shade700,
          colorText: Colors.white,
          duration: const Duration(seconds: 3),
        );
      } else {
        debugPrint('✅ Background tracking service started (positions go only to our server)');
      }

      debugPrint('✅ [CLOCK-IN] UI completed in '
          '${DateTime
          .now()
          .difference(clockInStart)
          .inMilliseconds}ms');

      // ── 13. BACKGROUND TASKS ───────────────────────────────────────────────
      _runPostClockInTasks(filePath);

      // owner (20 Oct): battery guide after the clock-in is done (never blocks it; weekly at most)
      Future.delayed(const Duration(seconds: 4), () {
        if (!mounted) return;
        unawaited(BatteryGuide.maybeShow(context, busy: () => !mounted || !(ModalRoute.of(context)?.isCurrent ?? false)));
      });
    } catch (e) {
      debugPrint('❌ [CLOCK-IN] Error: $e');
      _closeLoading();
      // v10.6 (audit 4): the clock-in itself may already be stored — then the shift is started
      // completely (tracking, services) instead of being left half-started
      if (attendanceViewModel.isClockedIn.value) {
        _runPostClockInTasks('');
        AppToast.getSnackbar('Clocked in', 'Some steps were slow; tracking has started.',
            backgroundColor: Colors.orange.shade700, colorText: Colors.white);
        return;
      }
      AppToast.getSnackbar(
        'Error',
        'Failed to clock in. ${AppErrors.friendly(e)}',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      _closeLoading();   // v10.6: never left open
    }
  }


  void _runPostClockInTasks(String filePath) {
    Future.microtask(() async {
      try {
        _startNativeMonitoringService();
        _updateCurrentDistance();

        // ✅ FIX: Har nayi shift pe selfie_done flag reset karo —
        // warna pichhle shift ki "done" flag aaj ka button block kar deti hai.
        if (Get.isRegistered<SelfieNotificationPolicyService>()) {
          await SelfieNotificationPolicyService.to.resetSelfieDoneFlag();
          debugPrint('✅ [CLOCK-IN] selfie_done flag reset for new shift');
        }

        debugPrint('✅ [CLOCK-IN] Background tasks completed');
      } catch (e) {
        debugPrint('⚠️ [CLOCK-IN] Background task error: $e');
      }
    });
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ CLOCK OUT + MQTT
  // ══════════════════════════════════════════════════════════════════════════

  // ══════════════════════════════════════════════════════════════════════════
  // FETCH END TIME FROM API
  // ══════════════════════════════════════════════════════════════════════════

  Future<DateTime?> _fetchEmployeeEndTime() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // Read cached end_time from login
      final cachedEndTime = prefs.getString('cached_end_time');
      final cachedOvertime = prefs.getString('cached_overtime');
      final cachedShift = prefs.getString('cached_shift');

      debugPrint(
          '📦 [END TIME] Cached from login: end_time=$cachedEndTime, over_time=$cachedOvertime, shift=$cachedShift');

      if (cachedEndTime == null || cachedEndTime.isEmpty) {
        debugPrint('❌ [END TIME] No end time available from login data');
        return null;
      }

      // Parse the end time
      final endTime = _endTimeStringToDateTime(cachedEndTime);

      if (endTime != null) {
        debugPrint(
            '✅ [END TIME] Using cached end time: $cachedEndTime (shift: ${cachedShift ??
                'Day'})');
        debugPrint(
            '   [END TIME] Overtime allowed: ${cachedOvertime?.toLowerCase() ==
                'yes'}');
      }

      return endTime;
    } catch (e) {
      debugPrint('❌ [END TIME] Error reading cached data: $e');
      return null;
    }
  }

  /// Get shift info for display
  Future<Map<String, dynamic>> _getEmployeeShiftInfo() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      'end_time': prefs.getString('cached_end_time') ?? '',
      'over_time': prefs.getString('cached_overtime') ?? 'No',
      'shift': prefs.getString('cached_shift') ?? 'Day',
    };
  }



  /// Converts "HH:mm:ss" (or "HH:mm") string to a DateTime for today.
  /// Converts time string to a DateTime for today.
  /// ✅ FIX: Uses _parseTimeTo24h so both 12-hour (e.g. "10:16 PM") and
  /// 24-hour (e.g. "22:16") formats from backend are handled correctly.
  DateTime? _endTimeStringToDateTime(String timeStr) {
    final parsed = _parseTimeTo24h(timeStr);
    if (parsed == null) return null;
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day, parsed[0], parsed[1], 0);
  }

  // ══════════════════════════════════════════════════════════════════════════
  // EARLY CLOCK-OUT CONFIRMATION DIALOG
  // ══════════════════════════════════════════════════════════════════════════

  Future<bool> _showEarlyClockOutDialog(BuildContext context,
      DateTime endTime) async {
    final shiftInfo = await _getEmployeeShiftInfo();
    final endStr = DateFormat('hh:mm a').format(endTime);
    final shift = shiftInfo['shift'];
    final overtime = shiftInfo['over_time'].toLowerCase() == 'yes'
        ? ' · overtime allowed'   // v10.10: was " (Overtime allowed)" inside the shift's own brackets
        : '';

    if (!context.mounted) return false;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) =>
          AppDialog(
            icon: Icons.access_time_rounded,
            tone: ChipTone.warning,
            title: 'Clock out early?',
            message: 'Your shift ends at $endStr ($shift shift$overtime).\n'
                'You are clocking out before the end of your workday.\n'
                'Do you want to proceed?',
            actions: [
              AppButton(
                label: 'No',
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () => Navigator.of(ctx).pop(false),
              ),
              AppButton(
                label: 'Clock Out',
                kind: AppButtonKind.danger,
                height: 48,
                onPressed: () => Navigator.of(ctx).pop(true),
              ),
            ],
          ),
    );

    return result ?? false;
  }

  /// v10.5 (audit 11): one clock action at a time — a double tap made two clock-ins / clock-outs
  /// with different client refs (offline both were kept).
  /// Phase 0 (17 Oct audit, "UI stuck"): the button shows it is working from the first tap. The
  /// time check alone can take 12–27 s before any dialog appears; with no sign of life people
  /// tapped again and again and reported the app as frozen.
  final ValueNotifier<bool> _clockBusy = ValueNotifier(false);
  Future<void> _guardClockAction(Future<void> Function() action) async {
    if (_clockBusy.value) return;
    _clockBusy.value = true;
    clockActionRunning = true;   // E2E 21 Nov
    try {
      await action();
    } finally {
      _clockBusy.value = false;
      clockActionRunning = false;
    }
  }

  Future<void> _handleClockOut(BuildContext context) async {
    debugPrint('🎯 [TIMERCARD] ===== CLOCK-OUT STARTED =====');
    // Phase 0 (17 Oct, owner's ruling): no clock-out by hand while a fake location app is on. If it
    // is seen during a shift, the shift service clocks out at once (owner 5 Nov: no grace).
    if (await WfPolicy.fakeLocationOn()) {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AppDialog(
          icon: Icons.gps_off_rounded,
          tone: ChipTone.danger,
          title: 'Fake location is on',
          message: 'Turn off the fake location app to clock out '
              '(Developer options → Select mock location app → None).\n\n'
              'While it is on you are clocked out automatically from the moment it was '
              'detected, and your company is told.',
          actions: [AppButton(label: 'OK', height: 48, onPressed: () => closeOwnRoute<void>(ctx))],
        ),
      );
      return;
    }
    // v10.5 (audit 11): clock-out is always allowed (§7.2) — the clock-in "after shift end" rule
    // used to run here too and blocked it.

    // ── Check if clocking out early ───────────────────────────────────────
    // §7 earlyOut (D-107 C): the shift end of THIS session from /config (WfShiftClock), else the
    // cached end time. With reasons in /config the sheet asks why (sent as earlyOut); without
    // any, the old confirmation stays. Automatic clock-outs never come here.
    Map<String, dynamic>? earlyOut;
    final cfg = await WfConfig.cached();
    final ciAt = DateTime.tryParse((await SharedPreferences.getInstance()).getString('clockInTime') ?? '') ?? _localClockInTime;
    final DateTime? endTime = (ciAt == null ? null : WfShiftClock.shiftEndFor(ciAt, (cfg?['shifts'] as List?) ?? const []))?.toLocal() ??
        await _fetchEmployeeEndTime();
    // Owner (21 Nov): before the shift starts a clock-out asks no early-leave reason
    final DateTime? startTime = ciAt == null ? null : WfShiftClock.shiftStartFor(ciAt, (cfg?['shifts'] as List?) ?? const [])?.toLocal();
    final int minutesEarly = WfEarlyOut.minutesEarly(endTime, DateTime.now(), shiftStart: startTime);
    final earlyReasons = WfEarlyOut.reasons(cfg);
    if (minutesEarly > 0 && earlyReasons.isNotEmpty) {
      if (!context.mounted) return;
      earlyOut = await EarlyOutSheet.show(context,
          minutesEarly: minutesEarly, reasons: earlyReasons, approvalMinutes: WfEarlyOut.approvalMinutes(cfg));
      if (earlyOut == null) {
        debugPrint('🚫 [CLOCK-OUT] User cancelled early clockout');
        return;
      }
    } else if (endTime != null && minutesEarly > 0) {
      debugPrint('⏰ [CLOCK-OUT] Early clockout detected — showing dialog');
      if (!context.mounted) return;
      final proceed = await _showEarlyClockOutDialog(context, endTime);
      if (!proceed) {
        debugPrint('🚫 [CLOCK-OUT] User cancelled early clockout');
        return;
      }
      debugPrint('✅ [CLOCK-OUT] User confirmed early clockout — proceeding');
    }

    // ── SYNC GATE: pending / unverified records must be sent first ────────
    // Shows the list, syncs + verifies; on failure waits 30 s and retries
    // once; then explains the data is safe locally and lets the user proceed.
    if (!context.mounted) return;
    final bool proceed = await AttendanceSyncDialog.runBeforeClockOut(context);   // v10.6: the one sync dialog
    if (!proceed) {
      debugPrint('🚫 [CLOCK-OUT] Cancelled at sync gate');
      return;
    }
    if (!context.mounted) return;

    // owner (30 Oct, Infinix offline test): no GPS fix → guide to an open area before the
    // clock-out is saved without a location (it was saved at 0,0 without a word)
    if (!await _clockOutLocationOk(context)) {
      debugPrint('🚫 [CLOCK-OUT] Cancelled at the GPS step');
      return;
    }
    if (!context.mounted) return;

    // ── CAMERA CAPTURE FOR CLOCK-OUT ─────────────────────────────────────
    // Only when the company's selfie policy asks for it (GET /config → selfie.clockOut).
    final bool clockOutSelfie = await WfConfig.selfieRequired(clockIn: false);
    Uint8List? clockOutPhotoBytes = clockOutSelfie ? await _captureClockInPhoto() : null;
    bool clockOutWithoutPhoto = false;

    // v10.5 (audit MEDIUM): clock-out is always allowed (§7.2) — without the photo the employee
    // is asked, and the server records the clock-out without a selfie (SELFIE_MISSING).
    // Run 1 (A1): the choice is explicit — "Take photo" really opens the camera again (it used
    // to cancel the clock-out), "Clock out without photo" says what the company will see, and
    // the choice is kept with the clock-out row (its reason) and in prefs.
    while (clockOutSelfie && (clockOutPhotoBytes == null || clockOutPhotoBytes.isEmpty)) {
      if (!context.mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (c) => AppDialog(
          icon: Icons.no_photography_outlined,
          tone: ChipTone.warning,
          title: 'No photo taken',
          message: 'Your company asks for a photo at clock-out.\n\n'
              'You can still clock out without it — your manager will see that '
              'this clock-out has no photo.',
          // stacked full width: three choices do not fit side by side
          actions: [
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AppButton(label: 'Take photo', icon: Icons.photo_camera_rounded, height: 48,
                  onPressed: () => Navigator.pop(c, 'retake')),
              const SizedBox(height: 10),
              AppButton(label: 'Clock out without photo', kind: AppButtonKind.danger, height: 48,
                  onPressed: () => Navigator.pop(c, 'skip')),
              const SizedBox(height: 10),
              AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 48,
                  onPressed: () => Navigator.pop(c, 'cancel')),
            ]),
          ],
        ),
      );
      if (choice == 'retake') {
        clockOutPhotoBytes = await _captureClockInPhoto();
        continue;
      }
      if (choice != 'skip') {
        debugPrint('🚫 [CLOCK-OUT] Cancelled at the photo step');
        return;
      }
      clockOutWithoutPhoto = true;
      break;
    }

    debugPrint('📸 [TIMERCARD] clock-out selfie: ${clockOutSelfie ? '${clockOutPhotoBytes?.length} bytes' : 'not required by the policy'}');

    // ✅ Show loading dialog immediately so user sees feedback right away
    // (moved before stopAndFlush which can be slow on iOS)
    // v10.10 (audit W5): each step is shown live (was a bare spinner)
    if (!context.mounted) return;
    final progress = ClockOutProgress.show(context);
    progress.start(ClockOutStep.stopTracking);

    // ✅ Stop bulk GPS tracker and flush remaining buffered records
    // ✅ FIX: await kiya — pehle sab SQLite records server ko sync hon, phir aage
    // Phase 0 (17 Oct audit, "UI stuck"): at most 25 s here. Every point is already saved on the
    // phone (posted = 0); a slow upload (up to 45 s per batch) goes on in the background and the
    // next sync sends the rest. An error here used to leave "Clocking out" on screen for ever.
    try {
      await LocationBulkTracker.instance.stopAndFlush().timeout(const Duration(seconds: 25));
    } catch (e) {
      debugPrint('⚠️ [CLOCK-OUT] point upload not finished ($e) — the points stay on the phone and are sent later');
    }
    progress.done(ClockOutStep.stopTracking);
    progress.start(ClockOutStep.save);

    // ── STEP A: make the clock-out DURABLE before any teardown ────────────
    // Previously every service/timer was torn down and isClockedIn=false set
    // first; if onClockOut() then threw, no row was ever written while the
    // snackbar still said "Data saved locally".
    final DateTime clockOutTime = DateTime.now();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String empId = _safePrefsString(prefs, 'emp_id');
    final String? clockInTimeStr = prefs.getString('clockInTime');
    final String outId = prefs.getString('currentAttendanceId') ?? prefs.getString('clockInAttendanceId') ??
        prefs.getString('attendanceId') ?? '';

    double finalDistance;
    try {
      // a running Start Travel ends with the clock-out (markClockedOut → WfTravel.endLocally)
      await locationViewModel.onClockOut();
      finalDistance = locationViewModel.totalDistance.value;
    } catch (e) {
      debugPrint('⚠️ [CLOCK-OUT] onClockOut failed — using cached distance: $e');
      finalDistance = _currentDistance > 0
          ? _currentDistance
          : (prefs.getDouble('cachedDistance') ?? 0.0);
    }
    debugPrint('📏 [CLOCK-OUT] Final distance: ${finalDistance.toStringAsFixed(3)} km');

    bool rowSaved = false;
    try {
      // Phase 1 inside is < 1 s: SQLite row + fast-restore blob + all fast_*
      // prefs (single owner of those keys now).
      await attendanceOutViewModel.fastSaveAttendanceOut(
        empId: empId,
        clockOutTime: clockOutTime,
        totalDistance: finalDistance,
        isAuto: false,
        // Run 1 (A1): the no-photo choice is kept with the row (mapReason still sends 'user')
        reason: clockOutWithoutPhoto ? kClockOutReasonNoPhoto : 'User - Clockout',
        photoBytes: clockOutPhotoBytes,
        clockInTimeStr: clockInTimeStr,
        earlyOut: earlyOut,   // §7 (D-107 C)
      );
      // Owner (10 Nov, Pixel): the employee's own clock-out is now the latest; the earlier
      // "Clocked out automatically" note no longer describes the day
      await prefs.remove(WfWorkedToday.kLastAutoOut);
      if (mounted) setState(() => _autoOutLine = null);
      // §30.5: a clock-out that carries its own selfie needs no post-shift one (no alert either)
      if (clockOutPhotoBytes == null || clockOutPhotoBytes.isEmpty) {
        unawaited(_openPostShiftSelfie(clockOutTime));
      }
      rowSaved = true;
    } catch (e) {
      debugPrint('❌ [CLOCK-OUT] fastSaveAttendanceOut failed: $e');
    }

    if (!rowSaved) {
      // Nothing durable written — keep the shift open and say so.
      progress.fail(ClockOutStep.save);
      await progress.finish('Could not save the clock-out. You are still clocked in — please try again.',
          ok: false, hold: const Duration(seconds: 3));
      return;
    }
    progress.done(ClockOutStep.save);
    try {
      await _rememberTodaySession(prefs, DateTime.tryParse(clockInTimeStr ?? '') ?? _localClockInTime, clockOutTime);   // Run 1 (A10)
    } catch (e) {
      debugPrint('⚠️ [CLOCK-OUT] today\'s session not remembered: $e');
    }

    // Phase 0: the card can be gone by now (the employee left Home) — setState would throw and
    // the progress dialog was never closed
    if (mounted) {
      setState(() {
        _localElapsedTime = '00:00:00';
        _elapsedRx.value = '00:00:00';
        _currentDistance = 0.0;
      });
    } else {
      _localElapsedTime = '00:00:00';
      _elapsedRx.value = '00:00:00';
      _currentDistance = 0.0;
    }

    // ✅ Stop battery monitoring on clock-out
    _batteryTimer?.cancel();
    _batteryTimer = null;

    _localBackupTimer?.cancel();
    _localBackupTimer = null; // ✅ FIX: nullify so next clock-in starts fresh
    _shiftEndClockOutTimer
        ?.cancel(); // ✅ FIX: was missing — prevents ghost auto-clockout in next session
    _permissionCheckTimer?.cancel();
    _localClockInTime = null;

    attendanceViewModel.stopElapsedTimer();
    attendanceViewModel.elapsedTime.value =
    '00:00:00'; // ✅ FIX: reset ViewModel elapsed so UI shows 00:00:00
    attendanceViewModel.isClockedIn.value = false;
    locationViewModel.isClockedIn.value = false;

    try {
      // ── Clear SharedPreferences ────────────────────────────────────────────
      // fastClockOut* / hasFastClockOutData / clockOutPending are written only
      // by fastSaveAttendanceOut() (Phase 1, already done above).
      await Future.wait([
        prefs.remove(KEY_IS_TIMER_FROZEN),
        prefs.remove(KEY_FROZEN_DISPLAY_TIME),
        prefs.remove(KEY_PENDING_GPX_CLOSE),
        prefs.remove('hasPendingGpxData'),
        markClockedOut(prefs),   // v9.5: all flags + native service
      ]);

      // ✅ FIX: Clear clock-in keyed state (prefClockInTime, etc.) so the next
      // app launch cannot accidentally restore this session's clock-in time.
      await attendanceViewModel.clearClockInState();

      // ── Background service off ─────────────────────────────────────────────
      unawaited(_bgTracker.clockOut());

      // ── Post clock-out background tasks (stops native monitoring, starts the sync) ──
      _runPostClockOutTasks(clockOutTime, finalDistance);

      // ── v10.10 (W5): send + confirm, then check nothing is still tracking ──
      final confirmed = await _waitForClockOutPosted(progress, outId);
      progress.start(ClockOutStep.finalCheck);
      final stillTracking = (await FlutterForegroundTask.isRunningService) || (prefs.getBool('isClockedIn') ?? false);
      stillTracking ? progress.fail(ClockOutStep.finalCheck) : progress.done(ClockOutStep.finalCheck);
      AppFeedback.play(confirmed ? FeedbackKind.success : FeedbackKind.warning);   // v10.10 (feel)
      // D-127 (17 Oct): the server's official distance for this session, when it answered
      String dist = '';
      try {
        final raw = prefs.getString(WfApi.kServerDistancePrefix + outId);
        final sd = raw == null ? null : ServerDistance.fromJson(jsonDecode(raw));
        if (sd != null) dist = '\nDistance: ${sd.line()}';
      } catch (_) {}
      await progress.finish(confirmed
          ? 'Clocked out — confirmed by the server$dist'
          : 'Clocked out — saved on this phone. It will be sent by itself.',
          hold: Duration(milliseconds: dist.isEmpty ? 1600 : 3200));

      // ✅ Manual clock-out pe bhi selfie grace window activate karo
      debugPrint('📸 [CLOCK-OUT] Triggering selfie init after manual clock-out');
      _initializeSelfieServiceAfterShiftEnd();
    } catch (e) {
      debugPrint('❌ [CLOCK-OUT] Error: $e');
      progress.close();

      AppToast.getSnackbar(
        'Clock-out issue',
        'Data saved locally, sync pending',
        snackPosition: SnackPosition.TOP,
        backgroundColor: Colors.orange,
        colorText: Colors.white,
      );
    }
  }

  /// v10.10 (W5): waits (≤12 s, online only) for the clock-out row to be posted.
  /// A fix for the clock-out, or the employee's choice to go on without one. true = go on.
  /// Location off keeps the old path (the clock-out is never blocked, §7.2).
  Future<bool> _clockOutLocationOk(BuildContext context) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return true;
    } catch (_) {
      return true;
    }
    while (true) {
      if (WfFreshFix.checkFix() != null) return true;
      if (!context.mounted) return false;
      final fix = await WfWait.run(context, () => WfFreshFix.get(wait: const Duration(seconds: 10)),   // owner (30 Oct): 10 s
          what: const WfWaitText('Finding your location…', 'Still looking for a GPS signal…'));
      if (fix != null) return true;
      if (!context.mounted) return false;
      final choice = await NoGpsDialog.askForClockOut(context);
      if (choice == 'retry') continue;
      return choice == 'without';
    }
  }

  Future<bool> _waitForClockOutPosted(ClockOutProgress progress, String outId) async {
    progress.start(ClockOutStep.send);
    if (!_isOnline || outId.isEmpty) {
      progress.skip(ClockOutStep.send);
      progress.skip(ClockOutStep.confirm);
      return false;
    }
    final repo = AttendanceOutRepository();
    for (var i = 0; i < 24; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      try {
        final row = await repo.getById(outId);
        if (row != null && row.posted == 1) {
          progress.done(ClockOutStep.send);
          progress.start(ClockOutStep.confirm);
          progress.done(ClockOutStep.confirm);
          return true;
        }
      } catch (_) {}
    }
    progress.skip(ClockOutStep.send);
    progress.skip(ClockOutStep.confirm);
    return false;
  }

  void _runPostClockOutTasks(DateTime clockOutTime, double distance) {
    Future.microtask(() async {
      try {
        debugPrint('🏁 [CLOCK-OUT] Background: stopping services...');

        await _stopNativeMonitoringService();
        // v10.6: the "Shift Active" service stops in markClockedOut (one owner, also for automatic clock-outs)

        _triggerAutoSync();

        debugPrint('✅ [CLOCK-OUT] All background tasks completed');
      } catch (e) {
        debugPrint('❌ [CLOCK-OUT] Background error: $e');
      }
    });
  }

  // ══════════════════════════════════════════════════════════════════════════
  // BREAK CLOCKOUT SUPPORT
  // ══════════════════════════════════════════════════════════════════════════


  // ══════════════════════════════════════════════════════════════════════════
  // HELPER METHODS
  // ══════════════════════════════════════════════════════════════════════════

  String _getReasonMessage(String reason) {
    // Phase 0 (17 Oct): sent as location_off until the server has a fake-GPS reason
    if (reason.toLowerCase().contains('fake gps')) {
      return 'Clocked out automatically: a fake location app was on';
    }
    // v10.5: by the reason sent to the server (WfApi.mapReason); breaks never clock out (§7.3)
    switch (WfApi.mapReason(reason)) {
      case 'shift_end':
        return 'Clocked out automatically at the end of your shift';
      case 'stale_session':
        return 'Clocked out automatically: the session reached the most hours allowed';
      case 'overtime_end':
        return 'Clocked out automatically: overtime limit reached';
      case 'location_off':
        return 'You were clocked out because location was turned off. Clock in again.';   // owner 5 Nov
      case 'permission_revoked':
        return 'Auto clockout because location permission was revoked';
      case 'auto_time_off':
        return 'Auto clockout because Automatic Date & Time was turned off';
      default:
        return 'Auto clockout completed successfully';
    }
  }


  String _safePrefsString(SharedPreferences prefs, String key) {
    try {
      final dynamic raw = prefs.get(key);
      if (raw == null) return '';
      return raw.toString();
    } catch (_) {
      return '';
    }
  }

  String _safePrefsStringFallback(SharedPreferences prefs, List<String> keys) {
    for (final key in keys) {
      try {
        final dynamic raw = prefs.get(key);
        if (raw != null) {
          final String val = raw.toString().trim();
          if (val.isNotEmpty) {
            debugPrint('   ✅ [PREFS] Found "$key" = "$val"');
            return val;
          }
        }
      } catch (_) {}
    }
    debugPrint('   ⚠️ [PREFS] None of the fallback keys found: $keys');
    return '';
  }

  // ══════════════════════════════════════════════════════════════════════════
  // BATTERY MONITORING
  // ══════════════════════════════════════════════════════════════════════════

  void _startBatteryMonitoring() async {
    // Pehla read abhi turant
    await _updateBattery();


    debugPrint('🔋 [BATTERY] Monitoring started — snackbar every 10 sec');
  }

  Future<void> _updateBattery() async {
    try {
      final int level = await _battery.batteryLevel;
      final BatteryState state = await _battery.batteryState;
      if (mounted) {
        setState(() {
          _isCharging = state == BatteryState.charging ||
              state == BatteryState.full;
        });
      }
      debugPrint('🔋 [BATTERY] Level: $level% | Charging: $_isCharging');
    } catch (e) {
      debugPrint('❌ [BATTERY] Error reading battery: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
// AUTO LOGOUT POLLING — Auto logout API check (every 30 seconds, clocked-in ya na ho)
// ══════════════════════════════════════════════════════════════════════════

  void _startAutoLogoutPolling() {
    _autoLogoutTimer?.cancel();

    _autoLogoutTimer =
        Timer.periodic(const Duration(seconds: 30), (timer) async {
          try {
            final prefs = await SharedPreferences.getInstance();
            final String userId = _safePrefsString(prefs, 'emp_id');
            final String companyCode = prefs.getString(prefCompanyCode) ?? '';

            if (userId.isEmpty || companyCode.isEmpty) {
              return;
            }

            final loginRepo = Get.find<LoginRepository>();
            await loginRepo.checkServerLogout(userId, companyCode);
          } catch (e) {
            debugPrint('⚠️ [AUTO LOGOUT] Error: $e');
          }
        });

    debugPrint('✅ [AUTO LOGOUT] Polling started (every 30 seconds)');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // BUILD
  // ══════════════════════════════════════════════════════════════════════════

  // ── Clock card (redesign) — shift info read from the existing cache ─────────
  // Display only: start/end come from cached_entry_time / cached_end_time (the same
  // values the shift-end logic uses); refreshed at most once a minute.
  String _cardShiftStart = '';
  String _cardShiftEnd = '';
  String _cardOvertime = '';   // WfOvertimeRules.overtimeTileText, '' = unknown
  DateTime? _cardOtEnd;
  DateTime? _cardOtFrom;   // build 97: when the open overtime session starts counting
  DateTime? _cardOtDayEnd;   // build 97: the overtime end of the shift that ended last (1.36)
  DateTime? _cardShiftLoadedAt;

  static const Color _ccGreen = Color(0xFF3DAF93);  // live green (GPS indicator tone)

  /// v10.10 (audit week 3): geofencing flag and the chosen site's name, read here instead of
  /// two FutureBuilder(SharedPreferences) in build() (a new future on every rebuild).
  bool _cardGeoFencing = true;
  String _cardSiteName = '';
  DateTime? _cardLastIn;
  DateTime? _cardLastOut;
  String? _cardDayLine;   // 21 Oct: "Today 42 m · 5 sessions" while clocked out (server sessions)

  /// Reads the card's display values from prefs (never from build()): at start, on the card's
  /// 20-s tick and after a site is picked. [force] skips the 30-s throttle.
  void _refreshCardShiftInfo({bool force = false}) {
    final last = _cardShiftLoadedAt;
    if (!force && last != null && DateTime.now().difference(last).inSeconds < 30) return;
    _cardShiftLoadedAt = DateTime.now();
    SharedPreferences.getInstance().then((p) async {
      final s = (p.getString('cached_entry_time') ?? '').trim();
      final e = (p.getString('cached_end_time') ?? '').trim();
      // 16 Oct: the Overtime tile from the server's truth for today (/config shifts[] today's
      // overtimeAllowed / clockIn.afterShiftEnd, overtimeNow.remainingTodayMinutes), not the
      // legacy cached_overtime flag; '' = unknown (the tile shows "—")
      Map<String, dynamic>? cfg;
      try { cfg = await WfConfig.cached(); } catch (_) {}
      // 26 Oct (stale-data audit): the company day; the kept heartbeat minutes win unless /config
      // was fetched today and after them
      final otDay = WfToday.dayKey(await WfToday.companyToday());
      final otRaw = WfOvertimeRules.overtimeTileText(cfg, otDay,
              keptRemaining: await WfOvertimeRules.keptRemaining(),   // Audit 23 Oct (F9-01): not yesterday's
              cfgNowFresh: WfOvertimeRules.cfgOvertimeNowFresh(
                  await WfConfig.fetchedAt(), await WfOvertimeRules.keptRemainingAt(), otDay),
              ownClockIns: await WfOvertimeRules.ownClockIns()) ?? '';   // build 97: scenario 1
      // E2E 21 Nov (Pixel): "9 min left" while the server already refused for the limit — the
      // minutes left never more than the cap minus the overtime worked today on this phone
      final ot = WfOvertimeRules.tileWithUsed(otRaw, cfg, await WfOvertimeRules.usedToday());
      // the overtime session's end = the stored deadline when its reason is the overtime end
      final otMs = p.getInt(WfShiftClock.kAt);
      final otEnd = (otMs != null && otMs > 0 && p.getString(WfShiftClock.kReason) == WfOvertimeRules.overtimeReason)
          ? DateTime.fromMillisecondsSinceEpoch(otMs) : null;
      // build 97: when it starts counting (afterShift.overtimeStartsAt for a waiting-time clock-in)
      final otFrom = otEnd == null ? null : DateTime.tryParse(p.getString(WfShiftClock.kOtStart) ?? '');
      // build 97 (A16 23 Nov): the overtime end of the shift that ended last (1.36), for "Ended 01:37 PM"
      DateTime? otDayEnd;
      try {
        if (WfOvertimeEnd.v136(cfg)) {
          final entry = WfOvertimeEnd.entryFor(DateTime.now(), (cfg?['shifts'] as List?) ?? const [], otDay);
          if (WfOvertimeEnd.rulesOf(entry) != null) otDayEnd = DateTime.tryParse('${entry!['overtimeEndAt'] ?? ''}')?.toLocal();
        }
      } catch (_) {}
      final geo = (p.getString('geoFencing') ?? 'yes').toLowerCase().trim() != 'no';
      final site = p.getString('selected_location_name') ?? '';
      final db = await DBHelper().latestClockOutSession();
      final latest = latestCardSession(DateTime.tryParse(p.getString(_kCardLastIn) ?? ''),
          DateTime.tryParse(p.getString(_kCardLastOut) ?? ''), db.inAt, db.outAt);
      // 21 Oct (iPhone, re-sign-in): the phone's tables were empty → no "Today …" line although
      // the server had five sessions. Server sessions + the phone's own (unsent), no duplicates.
      final spans = mergeDaySpans(DaySpan.fromServerDay(_summaryDay), [
        if (latest.inAt != null) DaySpan(inAt: latest.inAt!, outAt: latest.outAt),
      ]);
      final day = todayFromSpans(spans, DateTime.now());
      final lastIn = day?.lastOut != null ? day!.lastIn : latest.inAt;
      final lastOut = day?.lastOut ?? latest.outAt;
      // DS-BD3 test (30 Oct): right after a clock-out the kept server day still had the session
      // open with its old minutes (29 + 30 = "Today 59 m") until the phone's own clock-out was read —
      // while clocked out, an open session keeps the line as it was
      final halfDone = !(p.getBool('isClockedIn') ?? false) && spans.any((x) => x.outAt == null);
      // Owner 10 Nov: the phone's own clock-out closes that open session at once (count + minutes)
      final closed = halfDone ? closeOpenWithLocalOut(spans, latest.outAt) : null;
      final dayNow = closed != null ? todayFromSpans(closed, DateTime.now()) : day;
      final dayLine = (halfDone && closed == null)
          ? _cardDayLine
          : (dayNow == null || _summaryDay == null) ? null : WfWorkedToday.todayLine(dayNow.minutes * 60, dayNow.count);
      if (!mounted ||
          (s == _cardShiftStart && e == _cardShiftEnd && ot == _cardOvertime && otEnd == _cardOtEnd &&
              otFrom == _cardOtFrom && otDayEnd == _cardOtDayEnd && geo == _cardGeoFencing && site == _cardSiteName &&
              lastIn == _cardLastIn && lastOut == _cardLastOut && dayLine == _cardDayLine)) {
        return;
      }
      // Owner (21 Nov): overtime stopped during an overtime session → WfShiftClock.arm() clocks out
      // at once (re-armed on every /config reload); the notification says why
      if (ot != _cardOvertime && (p.getBool('isClockedIn') ?? false)) unawaited(WfShiftClock.arm());
      setState(() {
        _cardShiftStart = s;
        _cardShiftEnd = e;
        _cardOvertime = ot;
        _cardOtEnd = otEnd;
        _cardOtFrom = otFrom;
        _cardOtDayEnd = otDayEnd;
        _cardGeoFencing = geo;
        _cardSiteName = site;
        _cardLastIn = lastIn;
        _cardLastOut = lastOut;
        _cardDayLine = dayLine;
      });
    });
  }

  /// Today's shift start / end as DateTimes (end on the next day for a night shift).
  ({DateTime? start, DateTime? end}) _cardShiftTimes() {
    // Contract (15 Oct): today's entry of GET /me/shift (company day); the old cache only offline
    final ts = _todayShift;
    if (ts != null) {
      final t = WfToday.entryTimes(ts);
      return (start: t?.start, end: t?.end);
    }
    final ps = _cardShiftStart.isEmpty ? null : _parseTimeTo24h(_cardShiftStart);
    final pe = _cardShiftEnd.isEmpty ? null : _parseTimeTo24h(_cardShiftEnd);
    final now = DateTime.now();
    DateTime? start = ps == null ? null : DateTime(now.year, now.month, now.day, ps[0], ps[1]);
    DateTime? end = pe == null ? null : DateTime(now.year, now.month, now.day, pe[0], pe[1]);
    if (start != null && end != null && !end.isAfter(start)) {
      if (now.isBefore(end)) {
        start = start.subtract(const Duration(days: 1));
      } else {
        end = end.add(const Duration(days: 1));
      }
    }
    return (start: start, end: end);
  }

  String _cardDuration(Duration d) => cardDurationLabel(d);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final isClockedIn = attendanceViewModel.isClockedIn.value;

      // ── Elapsed display time: read only inside the small Obx around the clock text (H11) ──

      // ── Shift progress (display only) ────────────────────────────────────
      final now = DateTime.now();
      final shift = _cardShiftTimes();
      double? shiftGone;
      if (shift.start != null && shift.end != null) {
        final total = shift.end!.difference(shift.start!).inSeconds;
        if (total > 0) {
          shiftGone = (now.difference(shift.start!).inSeconds / total).clamp(0.0, 1.0);
        }
      }
      final String shiftEndLabel = shift.end != null ? AppDateFmt.time(shift.end!) : '— : —';
      // Run 1 (A10): today's finished session, shown while not clocked in
      final String? todaySummary = isClockedIn ? null : todaySessionSummary(_cardLastIn, _cardLastOut, now);
      final bool showLastIn = !isClockedIn && todaySummary != null && _cardLastIn != null;
      // Third tile: overtime left (active overtime session), else time left in the
      // shift, else overtime worked past the shift end.
      final bool otAllowed = _cardOvertime.startsWith('Allowed');
      String thirdLabel = 'Shift left';
      String thirdValue = '—';
      IconData thirdIcon = Icons.more_time_rounded;
      if (isClockedIn && _cardOtEnd != null && now.isBefore(_cardOtEnd!)) {
        // build 97: in the waiting time "Overtime from 01:27 PM", then the minutes left
        final t = overtimeTileFor(now, _cardOtEnd!, _cardOtFrom);
        thirdLabel = t.label;
        thirdValue = t.value;
      } else if (shift.start != null && now.isBefore(shift.start!)) {
        // v10.10: before the shift starts, "Shift left 20 h 40" read as if it were running
        thirdLabel = 'Starts in';
        // E2E 21 Nov: "Starts in 0 min" at 5:05 — a countdown rounds UP (never 0 before it starts)
        thirdValue = _cardDuration(shift.start!.difference(now) + const Duration(seconds: 59));
      } else if (shift.end != null && now.isBefore(shift.end!)) {
        thirdValue = _cardDuration(shift.end!.difference(now) + const Duration(seconds: 59));
      } else if (shift.end != null) {
        thirdLabel = 'Overtime';
        // E2E 21 Nov: "3 min" 21 s after an overtime clock-in — it counted from the shift end, not
        // from when this session started (whichever is later)
        final otFrom = (_localClockInTime != null && _localClockInTime!.isAfter(shift.end!)) ? _localClockInTime! : shift.end!;
        // build 97 (A16 23 Nov): "Allowed · 5 min left" beside "Clock-in not allowed" after the
        // overtime end → "Ended 01:37 PM"
        final ended = isClockedIn ? null : overtimeEndedValue(now, _cardOtDayEnd);
        // build 99 (iPhone 23 Nov): never more minutes than are left until the overtime window ends
        thirdValue = ended ??
            ((isClockedIn && otAllowed)
                ? _cardDuration(now.difference(otFrom))
                : _cardOvertime.isEmpty ? '—' : WfOvertimeRules.capToWindow(_cardOvertime, now, _cardOtDayEnd));
      }

      return Container(
        decoration: BoxDecoration(
          gradient: AppColors.brandGradient,            // same shade as the top banner (navbar)
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: AppColors.bannerEnd.withOpacity(0.45),
              blurRadius: 30,
              spreadRadius: -12,
              offset: const Offset(0, 16),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: Stack(
            children: [
              // soft mint glow — top right (as on the top banner)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(1.0, -1.0),
                        radius: 1.2,
                        colors: [AppColors.bannerGlow.withOpacity(0.34), AppColors.bannerGlow.withOpacity(0.0)],
                        stops: const [0.0, 0.55],
                      ),
                    ),
                  ),
                ),
              ),
              // decorative arcs (bottom-right)
              Positioned(
                right: -120,
                bottom: -150,
                child: IgnorePointer(
                  child: Container(
                    width: 300,
                    height: 300,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white.withOpacity(0.07), width: 1.5),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: -60,
                bottom: -200,
                child: IgnorePointer(
                  child: Container(
                    width: 300,
                    height: 300,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: _ccGreen.withOpacity(0.18), width: 1.5),
                    ),
                  ),
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ══ HEADER — date + status ══════════════════════════
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 16, 0),
                    child: Row(
                      children: [
                        Text(
                          DateFormat('EEE dd MMM').format(now).toUpperCase(),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.white.withOpacity(0.85),
                            letterSpacing: 0.8,
                          ),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isClockedIn ? (_onBreak ? const Color(0xFFFBBF24) : _ccGreen) : Colors.white.withOpacity(0.55),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                isClockedIn ? (_onBreak ? 'On break' : 'Clocked in') : 'Not clocked in',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ══ BIG TIME + SHIFT RING ═══════════════════════════
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 16, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isClockedIn ? 'This session' : 'Current time',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.white.withOpacity(0.8),
                                ),
                              ),
                              const SizedBox(height: 2),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Obx(() {
                                  var displayTime = _elapsedRx.value;
                                  if (displayTime == '00:00:00') displayTime = attendanceViewModel.elapsedTime.value;
                                  return Text(
                                  isClockedIn ? displayTime : DateFormat('hh:mm a').format(now),
                                  style: const TextStyle(
                                    fontSize: 46,
                                    fontWeight: FontWeight.w300,
                                    color: Colors.white,
                                    letterSpacing: -0.5,
                                    height: 1.1,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                  ),
                                );
                                }),
                              ),
                              // v10.12 (P2 distance): live distance, only while clocked in
                              if (isClockedIn && _liveKm != null) ...[
                                const SizedBox(height: 4),
                                Text(_liveKm!, maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
                                if (_liveKmNote != null)
                                  Text(_liveKmNote!, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 11.5, color: Colors.white.withOpacity(0.7))),
                              ],
                              if (isClockedIn)
                                Obx(() => _todayRx.value.isEmpty
                                    ? const SizedBox.shrink()
                                    : Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(_todayRx.value, maxLines: 2, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
                                      )),
                              // Contract (15 Oct): phone and server disagree about clock-in — a notice, never a change
                              ValueListenableBuilder<String?>(
                                valueListenable: WfRecovery.stateMismatch,
                                builder: (_, msg, __) => msg == null
                                    ? const SizedBox.shrink()
                                    : Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(msg, maxLines: 3, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFFDE68A))),
                                      ),
                              ),
                              if (!isClockedIn && _autoOutLine != null) ...[
                                const SizedBox(height: 4),
                                Text(_autoOutLine!, maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFFFDE68A))),
                              ],
                              if (!isClockedIn && _cardDayLine != null) ...[
                                const SizedBox(height: 4),
                                Text(_cardDayLine!, maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
                              ],
                              if (todaySummary != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  todaySummary,
                                  maxLines: 3,   // owner (17 Oct): never "34 min …" beside the ring on a narrow phone
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white.withOpacity(0.85),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 84,
                          height: 84,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              SizedBox(
                                width: 84,
                                height: 84,
                                // Run 1 (A6): the indicator's own value made TalkBack read a
                                // stray "33, " before the date; the % text below says it
                                child: ExcludeSemantics(child: CircularProgressIndicator(
                                  value: shiftGone ?? 0,
                                  strokeWidth: 6,
                                  strokeCap: StrokeCap.round,
                                  backgroundColor: Colors.white.withOpacity(0.14),
                                  valueColor: const AlwaysStoppedAnimation<Color>(_ccGreen),
                                )),
                              ),
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    shiftGone == null ? '—' : shiftGone >= 1 ? 'Done' : '${(shiftGone * 100).round()}%',
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    // E2E 21 Nov: "shift over" read as finished while still working overtime
                                    (shiftGone ?? 0) >= 1 ? (isClockedIn ? 'in overtime' : 'shift over') : 'shift gone',   // v10.10: was "100% shift gone" in overtime
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      color: Colors.white.withOpacity(0.75),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // ══ INFO TILES ══════════════════════════════════════
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        _clockTile(
                          icon: Icons.login_rounded,
                          label: 'Clock in',
                          value: _localClockInTime != null
                              ? AppDateFmt.time(_localClockInTime!)
                              : showLastIn ? AppDateFmt.time(_cardLastIn!)
                              : '— : —',
                        ),
                        const SizedBox(width: 8),
                        _clockTile(
                          icon: Icons.schedule_rounded,
                          label: 'Shift ends',
                          value: shiftEndLabel,
                        ),
                        const SizedBox(width: 8),
                        _clockTile(icon: thirdIcon, label: thirdLabel, value: thirdValue),
                      ],
                    ),
                  ),

                  // ── Live GPS Accuracy Indicator (visible only when clocked in) ──
                  if (isClockedIn) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: LocationAccuracyIndicator(isClockedIn: isClockedIn),
                    ),
                  ],

                  const SizedBox(height: 10),

                  // ══ LOCATION SELECTOR (geofencing only) ═════════════
                  Builder(
                    builder: (context) {
                      if (!_cardGeoFencing) return const SizedBox.shrink();

                      return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                        child: GestureDetector(
                          onTap: isClockedIn ? null : _pickWorkSite,
                          child: Builder(
                            builder: (context) {
                              final name = _cardSiteName;
                              final hasLocation = name.isNotEmpty;
                              return Container(
                                width: double.infinity,
                                height: 54,
                                padding: const EdgeInsets.symmetric(horizontal: 14),
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.10),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: !isClockedIn && !hasLocation
                                        ? Colors.white.withOpacity(0.45)
                                        : Colors.white.withOpacity(0.12),
                                    width: 1,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      hasLocation
                                          ? Icons.location_on_rounded
                                          : Icons.location_off_rounded,
                                      size: 20,
                                      color: Colors.white,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        hasLocation ? name : 'Tap to select work site',
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: hasLocation
                                              ? Colors.white
                                              : Colors.white.withOpacity(0.8),
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    // Owner (17 Oct): the work sites on a map — also during the shift
                                    if (hasLocation)
                                      IconButton(
                                        tooltip: 'View on map',
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(Icons.map_outlined, size: 20, color: Colors.white),
                                        onPressed: () async {
                                          final sites = await WfSites.mine();
                                          if (sites.isNotEmpty) NavGuard.to(() => SiteMapScreen(sites: sites));
                                        },
                                      ),
                                    if (isClockedIn)
                                      Icon(Icons.lock_outline_rounded, size: 16,
                                          color: Colors.white.withOpacity(0.6))
                                    else ...[
                                      const SizedBox(width: 8),
                                      // owner (17 Oct): on a narrow phone only the arrow — the site name needs the room
                                      if (MediaQuery.sizeOf(context).width >= 360)
                                      Text(
                                        hasLocation ? 'Change' : 'Select',
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: _ccGreen,
                                        ),
                                      ),
                                      const Icon(Icons.chevron_right_rounded,
                                          size: 18, color: _ccGreen),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),

                  // Owner (17 Oct): inside / how far outside the work site, before clocking in
                  if (_cardGeoFencing && !isClockedIn) SiteStatusChip(selectedName: _cardSiteName),

                  const SizedBox(height: 10),

                  // ── Interval Selfie Button (auto-hides) ───────────────
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: IntervalSelfieButton(),
                  ),

                  // ══ CLOCK IN / CLOCK OUT BUTTON ═════════════════════
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: GestureDetector(
                      onTap: isClockedIn
                          ? () => _guardClockAction(() => _handleClockOut(context))   // v10.9: double-tap guard
                          : () => _guardClockAction(() => _handleClockIn(context)),
                      // Button in the bottom-navbar style: the selected-tab pill
                      // (mint) with dark-teal icon and label.
                      // Phase 0: while a clock action runs it shows a spinner and "Please wait…"
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _clockBusy,
                        builder: (_, busy, __) {
                          final fg = isClockedIn ? const Color(0xFFB42318) : const Color(0xFF0B4F42);
                          return Semantics(
                            button: true,
                            enabled: !busy,
                            label: busy ? 'Please wait' : (isClockedIn ? 'Clock out' : 'Clock in'),
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 150),
                              opacity: busy ? 0.75 : 1,
                              child: Container(
                                height: 56,
                                decoration: BoxDecoration(
                                  color: isClockedIn ? const Color(0xFFFDECEA) : const Color(0xFFDDF0E9),
                                  borderRadius: BorderRadius.circular(28),
                                  border: Border.all(
                                    color: isClockedIn
                                        ? const Color(0xFFB42318).withOpacity(0.18)
                                        : const Color(0xFF0B4F42).withOpacity(0.12),
                                  ),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    if (busy)
                                      SizedBox(width: 20, height: 20,
                                          child: CircularProgressIndicator(strokeWidth: 2.4, color: fg))
                                    else
                                      Icon(isClockedIn ? Icons.logout_rounded : Icons.login_rounded, size: 20, color: fg),
                                    const SizedBox(width: 8),
                                    Text(
                                      busy ? 'Please wait…' : (isClockedIn ? 'Clock out' : 'Clock in'),
                                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: fg, letterSpacing: 0.2),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),
                ],
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _clockTile({required IconData icon, required String label, required String value}) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.10),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: Colors.white.withOpacity(0.9)),
            const SizedBox(height: 8),
            // owner (17 Oct): never "Shift en…" on a narrow phone — shrink instead of cutting
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.8)),
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
