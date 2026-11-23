
///firebase
// ═══════════════════════════════════════════════════════════════════════════════
// FILE: lib/Services/interval_selfie_service.dart
//
// INTERVAL SELFIE VERIFICATION SERVICE
//
// Flow:
//      every 10 sec to get NOTIF_COUNT and NOTIF_TIME for this employee.
//   2. Detects clock-in via SharedPreferences (isClockedIn flag — no existing
//      logic touched).
//   3. Schedules NOTIF_COUNT notifications at 2-hour intervals after clock-in.
//   4. When notification fires → shows [IntervalSelfieButton] on HomeScreen
//      for NOTIF_TIME minutes (e.g. "5MIN" = 5 minutes).
//   5. User taps button → front camera opens → photo taken → button hides.
//   6. After NOTIF_TIME minutes (grace) → button auto-hides.
//
// ADD TO home_screen.dart (two lines only — no other changes):
//   import '../Services/interval_selfie_service.dart';
//   // In _HomeScreenState.initState(), after Get.put(SelfieNotificationPolicyService()):
//   Get.put(IntervalSelfieService());
//   // In build() SliverList, after const SelfieGraceButton():
//   const IntervalSelfieButton(),
//
// ADD TO android/app/src/main/AndroidManifest.xml:
//   <receiver android:name=".IntervalSelfieAlarmReceiver"
//             android:exported="false" />
// ═══════════════════════════════════════════════════════════════════════════════

import '../ui/notification_tap.dart';
import 'wf_queue_lock.dart';
import 'wf_api.dart';
import 'live_distance.dart' show lastMovementAtMs;
import 'wf_refused.dart';
import 'wf_vault.dart';
import 'wf_shift_clock.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'wf_refresh.dart';   // push audit (20 Oct)

import 'wf_location_settings.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

// NOTE: adjust this path to match your project structure
// e.g. '../Database/util.dart'  or  '../Helpers/db_helper.dart'
import 'package:flutter_image_compress/flutter_image_compress.dart';

import '../Database/db_helper.dart';
import '../Services/remote_config_service.dart';

import '../ui/app_toast.dart';
import '../ui/online_gate.dart' show WfBusyGuard;   // Phase 1 (17 Oct audit)
// ─── SharedPreferences key constants ─────────────────────────────────────────
const String _kNotifCount    = 'interval_selfie_notif_count';
const String _kNotifTimeMin  = 'interval_selfie_notif_time_min';
const String _kClockInTime   = 'interval_selfie_clock_in_time';
const String _kNotifsFired   = 'interval_selfie_notifs_fired';
const String _kPending       = 'interval_selfie_notif_pending';
const String _kGraceExpiry   = 'interval_selfie_grace_expiry';
const String _kScheduledAt   = 'interval_selfie_scheduled_at';   // v10.5: when the open check was asked
// Build 97 (A16 23 Nov): the presenceCheck schedule this app uses, for the native alarms too
// ("index:epochMs,…"; empty = no checks) — see IntervalSelfieAlarmReceiver.scheduleAll
const String _kFireTimes     = 'interval_selfie_fire_times';

/// Pure (build 97): the plan text for the native alarms — check i+1 at [times][i].
String presencePlanText(List<DateTime> times) =>
    [for (var i = 0; i < times.length; i++) '${i + 1}:${times[i].millisecondsSinceEpoch}'].join(',');

/// Pure (build 97): the notification ids the native alarms post (9300 + n, n = 1…), at least 24.
List<int> nativeCheckIds(int base, int count) => [for (var n = 1; n <= (count > 24 ? count : 24); n++) base + n];
const String _kMissedQueue   = 'wf_presence_missed_queue';        // v10.5: [scheduledAt] not answered
const String _kSelfieDone    = 'interval_selfie_done_flag';

// Existing SharedPrefs keys (read-only — no modification)
const String _kIsClockedIn   = 'isClockedIn';         // flutter.isClockedIn via boolean
const String _kClockInAt     = 'clockInTime';          // flutter.clockInTime

// ─── Notification channel ─────────────────────────────────────────────────────
const String _channelId      = 'interval_selfie_channel';
const String _channelName    = 'Interval Selfie Verification';
const String _channelDesc    = 'Periodic selfie verification during shift';
const String _actionOpenCamera = 'open_camera';

// ═══════════════════════════════════════════════════════════════════════════════
// SERVICE
// ═══════════════════════════════════════════════════════════════════════════════

class IntervalSelfieService extends GetxController with WidgetsBindingObserver {
  static IntervalSelfieService get to => Get.find<IntervalSelfieService>();

  // ── Reactive state (consumed by IntervalSelfieButton widget) ───────────────
  final RxBool isButtonVisible    = false.obs;
  final RxInt  graceSecondsLeft   = 0.obs;
  final RxBool isFetching         = false.obs;
  // Phase 1 (17 Oct audit): one presence selfie at a time (button and notification action)
  final WfBusyGuard _selfieGuard  = WfBusyGuard();

  // ── Policy ─────────────────────────────────────────────────────────────────
  int _notifCount       = 0;   // NOTIF_COUNT from backend (e.g. 3)
  int _notifTimeMinutes = 0;   // NOTIF_TIME parsed to minutes (e.g. "5MIN" → 5)

  // ── Identity ───────────────────────────────────────────────────────────────
  String _empId       = '';
  String _empName     = '';   // populated from API in _fetchPolicyFromApi
  String _companyCode = '';

  // ── Internal clock-in tracking ─────────────────────────────────────────────
  bool      _wasClockedIn   = false;
  DateTime? _clockInTime;
  int       _notifsFired    = 0;

  // ── Timers ─────────────────────────────────────────────────────────────────
  Timer?       _pollTimer;
  Timer?       _buttonHideTimer;
  Timer?       _graceCountdownTimer;
  Timer? _foregroundCheckTimer;
  int _scheduleGen = 0; // v10.10 (audit M9a): bumps on every _scheduleNotifications call
  final List<Timer> _notifTimers = [];

  // ── Notifications plugin ───────────────────────────────────────────────────
  late FlutterLocalNotificationsPlugin _notifPlugin;
  final int _notifIdBase = 9300;

  // ── MethodChannel — same channel used by timer_card.dart ──────────────────
  static const _platform = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor');

  // ═══════════════════════════════════════════════════════════════════════════
  // LIFECYCLE
  // ═══════════════════════════════════════════════════════════════════════════

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this); // ✅ FIX: Register lifecycle observer
    _initNotificationsPlugin();
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📸 [INTERVAL SELFIE] ✅ Service created');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this); // ✅ FIX: Unregister lifecycle observer
    _cancelAll();
    super.onClose();
  }

  // ✅ FIX: Directly observe app lifecycle — independent of TimerCard or HomeScreen.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint('📸 [INTERVAL SELFIE] App resumed — checking pending notification');
      _checkPendingOnResume();
      _checkActiveNotification(); // ✅ FIX: pending=false hone par bhi active notif check karo
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // PUBLIC API (called from HomeScreen)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Initialize with employee credentials.
  /// Call from HomeScreen._loadUserData() after reading empId/companyCode.
  Future<void> initialize(String empId, String companyCode) async {
    if (empId.isEmpty || companyCode.isEmpty) {
      debugPrint('❌ [INTERVAL SELFIE] initialize: empId or companyCode empty — skipping');
      return;
    }

    _empId       = empId;
    _companyCode = companyCode;

    // ✅ FIX: Cold start par _wasClockedIn ko SharedPrefs se initialize karo.
    final initPrefs = await SharedPreferences.getInstance();
    await initPrefs.reload();
    _wasClockedIn = initPrefs.getBool(_kIsClockedIn) ?? false;

    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📸 [INTERVAL SELFIE] initialize');
    debugPrint('📸 [INTERVAL SELFIE]   empId         = "$_empId"');
    debugPrint('📸 [INTERVAL SELFIE]   companyCode   = "$_companyCode"');
    debugPrint('📸 [INTERVAL SELFIE]   _wasClockedIn = $_wasClockedIn (SharedPrefs se loaded)');

    await _fetchPolicyFromApi();
    await _resumeChecksAfterRestart();
    _startPolling();
    _startForegroundCheck();
    // push audit (20 Oct): a policy change (push / heartbeat / resume) applies at once, not at the next 1-min poll
    _configSub ??= WfRefresh.changes.listen((t) {
      if (WfRefresh.matches(t, WfRefresh.configTopics)) unawaited(_fetchPolicyFromApi());
    });

    // ✅ FIX: Check for pending notification immediately on initialize
    await _checkPendingOnResume();

    debugPrint('📸 [INTERVAL SELFIE] initialize DONE');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');
  }


  /// Call when user taps the IntervalSelfieButton.
  Future<void> onSelfieButtonTapped([BuildContext? context]) async {
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📸 [INTERVAL SELFIE] Button tapped — launching camera');
    debugPrint('══════════════════════════════════════════════════════');

    // Phase 1 (17 Oct audit): busy BEFORE the camera — the button hid only after compressing, so a
    // second tap (or the notification action) took a second photo and sent a second PRESENCE_CHECK.
    if (!_selfieGuard.enter()) {
      debugPrint('📸 [INTERVAL SELFIE] Already taking a selfie — tap ignored');
      return;
    }
    try {
      final Uint8List? photo = await _captureAndCompressPhoto();

      if (photo != null && photo.isNotEmpty) {
        debugPrint('📸 [INTERVAL SELFIE] ✅ Photo captured (${photo.length} bytes) — hiding button');

        // Hide button immediately
        _hideButton();

        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_kSelfieDone, true);
        await prefs.remove(_kPending);
        await prefs.remove(_kGraceExpiry);

        debugPrint('📸 [INTERVAL SELFIE] Pending flag cleared in SharedPrefs');

        // ── NEW: upload selfie to API (offline-safe, fire-and-forget) ──────────
        _uploadSelfie(photo); // intentionally not awaited — UI stays responsive

        if (context != null && context.mounted) {
          AppToast.getSnackbar(
            '✅ Selfie Captured',
            'Interval verification complete',
            snackPosition: SnackPosition.TOP,
            backgroundColor: Colors.green.shade700,
            colorText: Colors.white,
            duration: const Duration(seconds: 2),
            icon: const Icon(Icons.check_circle_outline_rounded, color: Colors.white),
          );
        }
      } else {
        debugPrint('📸 [INTERVAL SELFIE] Camera cancelled — button stays visible');
      }
    } catch (e, st) {
      debugPrint('❌ [INTERVAL SELFIE] onSelfieButtonTapped error: $e');
      debugPrint('❌ [INTERVAL SELFIE] Stack: $st');
    } finally {
      _selfieGuard.exit();   // Phase 1 (17 Oct audit)
    }
  }

  /// Public method to force check pending notification (called from HomeScreen on resume)
  Future<void> checkPendingOnResume() async {
    await _checkPendingOnResume();
    await _checkActiveNotification(); // ✅ FIX: active notification bhi check karo
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // NOTIFICATION PLUGIN INIT
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _initNotificationsPlugin() async {
    _notifPlugin = FlutterLocalNotificationsPlugin();

    if (await _notifPlugin
        .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>()
        ?.areNotificationsEnabled() ==
        false) {
      debugPrint('⚠️ [INTERVAL SELFIE] Notifications not enabled — permission may be needed');
    }

    const AndroidNotificationChannel channel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDesc,
      importance: Importance.high,
      enableVibration: true,
      playSound: true,
    );

    const AndroidInitializationSettings androidSettings =
    AndroidInitializationSettings('@mipmap/ic_launcher');
    const DarwinInitializationSettings iosSettings =
    DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const InitializationSettings initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _notifPlugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) async {
        debugPrint('📸 [INTERVAL SELFIE] Notification tapped actionId=${response.actionId} payload=${response.payload}');
        if (await openFromNotificationPayload(response.payload)) return;   // audit (15 Oct)

        if (response.actionId == _actionOpenCamera) {
          // Open camera directly from the notification button.
          await onSelfieButtonTapped(Get.context);
          return;
        }

        if (response.payload == 'interval_selfie') {
          // ✅ FIX: pending flag pe depend mat karo — directly button show karo.
          await _showButtonFromNotificationTap();
        }
      },
    );

    await _notifPlugin
        .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);

    debugPrint('✅ [INTERVAL SELFIE] Notification plugin initialized (channel=$_channelId)');
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // POLLING — every 10 seconds
  // ═══════════════════════════════════════════════════════════════════════════

  StreamSubscription<Set<String>>? _configSub;   // push audit (20 Oct)

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(minutes: 1), (_) async {
      debugPrint('🔄 [INTERVAL SELFIE] Poll tick');
      await _fetchPolicyFromApi();
      await _checkClockInStateChange();
      await _checkPendingOnResume();
      await _syncPendingSelfies(); // ── NEW: retry any offline-saved selfies
    });
    debugPrint('✅ [INTERVAL SELFIE] Polling started (interval = 10s)');
  }

  void _startForegroundCheck() {
    _foregroundCheckTimer?.cancel();
    // v10.10 (audit M10): resume is handled by didChangeAppLifecycleState; this is only a 30 s
    // fallback (was every 3 s: prefs.reload + getActiveNotifications on a loop).
    _foregroundCheckTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      await _checkPendingOnResume();
      await _checkActiveNotification(); // ✅ FIX: active notification bhi check karo
    });
    debugPrint('✅ [INTERVAL SELFIE] Foreground check started (every 30s)');
  }


  // ═══════════════════════════════════════════════════════════════════════════
  // API FETCH  — uses RemoteConfigService for URL
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _fetchPolicyFromApi() async {
    if (_empId.isEmpty || _companyCode.isEmpty) return;
    if (isFetching.value) {
      debugPrint('⏳ [INTERVAL SELFIE] Already fetching — skip');
      return;
    }

    isFetching.value = true;

    try {
      final url = RemoteConfigService.getPresenceCheckGetUrl(_empId, _companyCode);

      debugPrint('📦 [INTERVAL SELFIE] policy from the saved /config (fetched at most every 5 min)');   // 20 Oct: was a misleading 'GET <old url>' log

      final response = await WfApi.legacyGet('presence', Uri.parse(url), headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 8));

      debugPrint('🌐 [INTERVAL SELFIE] HTTP ${response.statusCode}');
      debugPrint('🌐 [INTERVAL SELFIE] Body (first 300): ${response.body.substring(0, response.body.length.clamp(0, 300))}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);

        // ORDS can return: {"items":[{...}]} or [{...}] or {...}
        Map<String, dynamic>? item;
        if (decoded is Map<String, dynamic>) {
          final items = decoded['items'];
          if (items is List && items.isNotEmpty) {
            item = items.first as Map<String, dynamic>;
          } else {
            // Flat map (direct row)
            if (decoded.containsKey('NOTIF_COUNT') || decoded.containsKey('notif_count')) {
              item = decoded;
            }
          }
        } else if (decoded is List && decoded.isNotEmpty) {
          item = decoded.first as Map<String, dynamic>;
        }

        if (item != null) {
          final rawCount   = item['NOTIF_COUNT']   ?? item['notif_count']   ?? 0;
          final rawTimeStr = (item['NOTIF_TIME']   ?? item['notif_time']    ?? '').toString();
          final empName    = item['EMP_NAME']       ?? item['emp_name']      ?? '';
          final empId      = item['EMP_ID']         ?? item['emp_id']        ?? '';

          final newCount   = int.tryParse(rawCount.toString()) ?? 0;
          final newTimeMin = _parseNotifTime(rawTimeStr);

          debugPrint('📦 [INTERVAL SELFIE] API response:');
          debugPrint('📦 [INTERVAL SELFIE]   EMP_ID       = $empId');
          debugPrint('📦 [INTERVAL SELFIE]   EMP_NAME     = $empName');
          debugPrint('📦 [INTERVAL SELFIE]   NOTIF_COUNT  = $newCount  (raw=$rawCount)');
          debugPrint('📦 [INTERVAL SELFIE]   NOTIF_TIME   = $rawTimeStr → ${newTimeMin}min');

          final bool policyChanged =
              newCount != _notifCount || newTimeMin != _notifTimeMinutes;
          final int oldCount = _notifCount;

          _notifCount       = newCount;
          _notifTimeMinutes = newTimeMin;
          if (empName.toString().isNotEmpty) _empName = empName.toString();

          debugPrint('📦 [INTERVAL SELFIE]   policyChanged = $policyChanged');

          // Persist for Kotlin background service
          final prefs = await SharedPreferences.getInstance();
          await prefs.setInt(_kNotifCount,   _notifCount);
          await prefs.setInt(_kNotifTimeMin, _notifTimeMinutes);

          debugPrint('💾 [INTERVAL SELFIE] Policy saved to SharedPrefs');
          // E2E 21 Nov: checks switched on (or changed) while clocked in were never scheduled —
          // only a clock-in did that. Not on the first read after app start (that is not a change).
          if (_policyLoaded && policyChanged && _wasClockedIn) {
            unawaited(_rescheduleForPolicyChange(newlyOn: oldCount <= 0 && _notifCount > 0));
          }
          _policyLoaded = true;
        } else {
          debugPrint('⚠️ [INTERVAL SELFIE] API: item is null — no policy data found');
        }
      } else {
        debugPrint('⚠️ [INTERVAL SELFIE] API HTTP error: ${response.statusCode}');
      }
    } on TimeoutException {
      debugPrint('⏱️ [INTERVAL SELFIE] API timeout after 8s');
    } catch (e) {
      debugPrint('❌ [INTERVAL SELFIE] API fetch error: $e');
    } finally {
      isFetching.value = false;
    }
  }

  bool _policyLoaded = false;

  /// E2E 21 Nov: the presence-check policy changed during the shift. Newly switched on → the checks
  /// count from now (from the clock-in they could all be in the past already); changed → from the
  /// clock-in as before, past ones skipped. The native alarms follow.
  Future<void> _rescheduleForPolicyChange({required bool newlyOn}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // E2E 21 Nov (Pixel): checks switched off → a reminder already showing goes too
      if (_notifCount <= 0) {
        _cancelNotifTimers();
        _hideButton();
        await prefs.remove(_kPending);
        await prefs.remove(_kGraceExpiry);
        // Build 97 (A16 23 Nov): the native alarms go too, and every prompt still in the shade
        await _savePlan(const []);
        await _scheduleNative();
        await _cancelActiveNotification();
        return;
      }
      if (newlyOn) {
        _clockInTime = DateTime.now();
        _notifsFired = 0;
        await prefs.setString(_kClockInTime, _clockInTime!.toIso8601String().substring(0, 19));
        await prefs.setInt(_kNotifsFired, 0);
      } else {
        _clockInTime ??= DateTime.tryParse(prefs.getString(_kClockInTime) ?? '') ??
            DateTime.tryParse(prefs.getString(_kClockInAt) ?? '');
      }
      debugPrint('📸 [INTERVAL SELFIE] policy changed while clocked in (newlyOn=$newlyOn) — rescheduling');
      await _scheduleNotifications();
      try { await _platform.invokeMethod('scheduleIntervalSelfieAlarms'); } catch (_) {}
    } catch (e) {
      debugPrint('⚠️ [INTERVAL SELFIE] reschedule after policy change: $e');
    }
  }

  /// Audit 23 Oct (SA-10): after an app restart while clocked in there is no "just clocked in"
  /// transition, so the remaining checks of this shift are scheduled here. Idempotent: nothing
  /// happens when timers already exist (the generation counter drops overlapping runs).
  Future<void> _resumeChecksAfterRestart() async {
    try {
      if (!_wasClockedIn || _notifTimers.isNotEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final at = DateTime.tryParse(prefs.getString(_kClockInTime) ?? '') ??
          DateTime.tryParse(prefs.getString(_kClockInAt) ?? '');
      if (at == null) return;
      _clockInTime ??= at;
      _notifsFired = prefs.getInt(_kNotifsFired) ?? _notifsFired;
      // Build 97: this shift's plan is already saved — the native alarms re-arm that same plan (a
      // random plan is not drawn again at every app start); without a plan, plan it now
      if ((prefs.getString(_kFireTimes) ?? '').isNotEmpty && await _scheduleNative()) return;
      await _scheduleNotifications();   // past check times are skipped there
    } catch (_) {}
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CLOCK-IN STATE DETECTION
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _checkClockInStateChange() async {
    final prefs      = await SharedPreferences.getInstance();
    final nowClocked = prefs.getBool(_kIsClockedIn) ?? false;

    debugPrint('🔍 [INTERVAL SELFIE] isClockedIn=$nowClocked  _wasClockedIn=$_wasClockedIn');

    if (nowClocked && !_wasClockedIn) {
      // ── Just clocked IN ────────────────────────────────────────────────────
      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('📸 [INTERVAL SELFIE] ✅ CLOCK-IN DETECTED');

      final clockInStr = prefs.getString(_kClockInAt) ?? '';
      DateTime clockInTime;
      try {
        clockInTime = clockInStr.isNotEmpty
            ? DateTime.parse(clockInStr)
            : DateTime.now();
      } catch (_) {
        clockInTime = DateTime.now();
      }

      _clockInTime = clockInTime;
      _notifsFired = 0;

      final clockInIso = clockInTime.toIso8601String().substring(0, 19);
      await prefs.setString(_kClockInTime, clockInIso);
      await prefs.setInt(_kNotifsFired, 0);
      await prefs.remove(_kSelfieDone);
      await prefs.remove(_kGraceExpiry);
      await prefs.remove(_kPending);

      debugPrint('📸 [INTERVAL SELFIE]   clockInTime  = $_clockInTime');
      debugPrint('📸 [INTERVAL SELFIE]   clockInIso   = $clockInIso  (saved for Kotlin)');
      debugPrint('📸 [INTERVAL SELFIE]   notifCount   = $_notifCount  (before fresh fetch)');
      debugPrint('📸 [INTERVAL SELFIE]   notifTimeMin = $_notifTimeMinutes  (before fresh fetch)');

      debugPrint('📸 [INTERVAL SELFIE]   → Fetching fresh policy from API...');
      await _fetchPolicyFromApi();
      debugPrint('📸 [INTERVAL SELFIE]   → After fetch: notifCount=$_notifCount  notifTimeMin=$_notifTimeMinutes');

      // Build 97 (A16 23 Nov): the plan is saved and the native alarms follow it inside (the native
      // side started before the plan existed and spread its own checks every 2 min)
      await _scheduleNotifications();

      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
    } else if (!nowClocked && _wasClockedIn) {
      // ── Just clocked OUT ───────────────────────────────────────────────────
      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('📸 [INTERVAL SELFIE] 🛑 CLOCK-OUT DETECTED — cancelling all timers');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');

      _scheduleGen++;   // v10.10 (audit M9a): drop any _scheduleNotifications run still awaiting config
      _cancelNotifTimers();
      _hideButton();   // also removes the shown reminder (v10.5: no reminder left after clock-out)
      unawaited(_recordMissed());   // a check open at clock-out counts as missed
      _clockInTime   = null;
      _notifsFired   = 0;

      final prefs2 = await SharedPreferences.getInstance();
      await prefs2.remove(_kPending);
      await prefs2.remove(_kGraceExpiry);
      await prefs2.remove(_kClockInTime);
      await prefs2.setInt(_kNotifsFired, 0);
      // Build 97 (A16 23 Nov): the native alarms and every prompt in the shade go with the shift
      await _savePlan(const []);
      await _scheduleNative();
      await _cancelActiveNotification();
    }

    _wasClockedIn = nowClocked;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // SCHEDULE NOTIFICATIONS — RANDOM INTERVALS
  // ═══════════════════════════════════════════════════════════════════════════

  /// v10.5 (audit 17): the checks follow /config.presenceCheck — `trigger` random (one at a random
  /// time in each equal part of the shift), interval (every `intervalMinutes` from clock-in) or
  /// no_movement (when the tracker saw no movement for `noMovementMinutes`); `checksPerShift` at
  /// most. Before: always one in each fixed 2-hour slot.
  Future<void> _scheduleNotifications() async {
    // v10.10 (audit M9a): generation counter — a newer call supersedes one still awaiting config,
    // so two overlapping calls can no longer both add timers (duplicate prompts).
    final gen = ++_scheduleGen;
    _cancelNotifTimers();
    if (_notifCount <= 0 || _clockInTime == null) return _clearPlan();
    final cfg = await WfConfig.cached();
    if (gen != _scheduleGen) return;
    _cancelNotifTimers();
    if (_clockInTime == null) return _clearPlan();
    final pc = cfg?['presenceCheck'] is Map ? cfg!['presenceCheck'] as Map : const {};
    if (pc['enabled'] == false) return _clearPlan();
    final trigger = '${pc['trigger'] ?? 'random'}';
    final now = DateTime.now();

    if (trigger == 'no_movement') {
      await _clearPlan();   // build 97: no native alarms — the app's own timer watches movement
      final still = Duration(minutes: (pc['noMovementMinutes'] as num?)?.toInt() ?? 30);
      _notifTimers.add(Timer.periodic(const Duration(minutes: 1), (_) async {
        if (_notifsFired >= _notifCount || isButtonVisible.value) return;
        // v10.10 (audit M9b): clocked out (clock-in time cleared) — no-op instead of `_clockInTime!` crash.
        if (_clockInTime == null) return;
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        if (prefs.getBool('isOnBreak') ?? false) return;
        final clockIn = _clockInTime;
        if (clockIn == null) return;
        int? movedMs;
        // Phase 0 (17 Oct audit B4): the last movement is the distance anchor's time (`anchor.atMs`);
        // the top-level `atMs` read before no longer exists, so this always counted from clock-in
        try {
          movedMs = lastMovementAtMs(jsonDecode(prefs.getString('wf_session_distance') ?? '{}') as Map,
              clockIn: prefs.getString('clockInTime') ?? '');
        } catch (_) {}
        final lastMove = movedMs == null ? clockIn : DateTime.fromMillisecondsSinceEpoch(movedMs);
        final lastCheck = DateTime.tryParse(prefs.getString(_kScheduledAt) ?? '') ?? clockIn;
        final since = lastMove.isAfter(lastCheck) ? lastMove : lastCheck;
        if (DateTime.now().difference(since) >= still) _onNotificationFired(_notifsFired + 1);
      }));
      return;
    }

    final times = <DateTime>[];
    if (trigger == 'interval') {
      final every = Duration(minutes: (pc['intervalMinutes'] as num?)?.toInt() ?? 120);
      for (var i = 1; i <= _notifCount; i++) {
        times.add(_clockInTime!.add(every * i));
      }
    } else {
      final stored = await WfShiftClock.stored();
      if (gen != _scheduleGen || _clockInTime == null) return; // v10.10 (audit M9a): superseded/clocked out during await
      final end = stored?.at ?? _clockInTime!.add(const Duration(hours: 8));
      final span = end.difference(_clockInTime!).inMinutes;
      if (span <= 0) return;
      final part = span ~/ _notifCount;
      final rng = Random();
      for (var i = 0; i < _notifCount; i++) {
        times.add(_clockInTime!.add(Duration(minutes: part * i + (part > 1 ? rng.nextInt(part) : 0))));
      }
    }
    // Build 97 (A16 23 Nov): the native alarms run this same plan and are the one source of
    // prompts (they fire with the app closed; the app shows its button when one is open). Before,
    // they spread the checks evenly by themselves (every 2 min in a 35-min shift) while these
    // timers fired at other times too. The timers below stay only when the native side is missing.
    await _savePlan(times);
    if (gen != _scheduleGen) return;
    if (await _scheduleNative()) {
      debugPrint('📸 [INTERVAL SELFIE] $trigger: ${times.where((t) => t.isAfter(now)).length} / $_notifCount check(s) — native alarms');
      return;
    }
    var scheduled = 0;
    for (var i = 0; i < times.length; i++) {
      final delay = times[i].difference(now);
      if (delay.isNegative) continue;   // already past
      final index = i + 1;
      _notifTimers.add(Timer(delay, () => _onNotificationFired(index)));
      scheduled++;
    }
    debugPrint('📸 [INTERVAL SELFIE] $trigger: $scheduled / $_notifCount check(s) scheduled');
  }

  void _onNotificationFired(int index) {
    _notifsFired++;
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📸 [INTERVAL SELFIE] 🔔 NOTIFICATION #$index FIRED');
    debugPrint('📸 [INTERVAL SELFIE]   total fired so far = $_notifsFired');
    debugPrint('📸 [INTERVAL SELFIE]   notifTimeMinutes   = $_notifTimeMinutes');
    debugPrint('📸 [INTERVAL SELFIE]   ⏱️ NOTIFICATION WILL LAST FOR: $_notifTimeMinutes minute(s)');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');

    SharedPreferences.getInstance().then((prefs) async {
      await prefs.setBool(_kPending, true);
      await prefs.setInt(_kNotifsFired, _notifsFired);
      // v10.5 (audit 17): when the check was asked — sent as scheduledAt (with the selfie or missed)
      await prefs.setString(_kScheduledAt, DateTime.now().toUtc().toIso8601String());
      final expiry = DateTime.now().add(Duration(minutes: _notifTimeMinutes));
      await prefs.setString(_kGraceExpiry, expiry.toIso8601String());

      debugPrint('💾 [INTERVAL SELFIE]   ⏱️ Grace period expires at: $expiry (in $_notifTimeMinutes minutes)');
      debugPrint('💾 [INTERVAL SELFIE] Pending=true  expiry=$expiry saved to SharedPrefs');
    });

    _sendLocalNotification(index);
    _showButtonForGracePeriod();
  }

  Future<void> _sendLocalNotification(int index) async {
    final int notifId = _notifIdBase;

    const AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDesc,
      importance: Importance.max,
      priority: Priority.max,
      enableVibration: true,
      playSound: true,
      autoCancel: false,
      ongoing: false,
      color: Color(0xFF00BCD4),
      category: AndroidNotificationCategory.reminder,
      fullScreenIntent: true,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          _actionOpenCamera,
          'Open Camera',
          showsUserInterface: true,
          cancelNotification: true,
          inputs: [],
        ),
      ],
    );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );

    const NotificationDetails details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    // Prod (31 Oct, ERR-6R4ALM): notifications turned off → iOS refuses; the in-app button still shows.
    try {
      await _notifPlugin.show(
        notifId,
        '📸 Interval Selfie Verification',
        'Please take your verification selfie now ($index of $_notifCount)',
        details,
        payload: 'interval_selfie',
      );
    } catch (e) {
      debugPrint('🔔 [INTERVAL SELFIE] Notification not shown (notifications off?): $e');
      return;
    }

    debugPrint('🔔 [INTERVAL SELFIE] Local notification #$index sent (id=$notifId)');
  }

  Future<void> _cancelActiveNotification() async {
    try {
      await _notifPlugin.cancel(_notifIdBase);
      // Build 97 (A16 23 Nov): the native alarm posts check n as id 9300 + n — an answered
      // "(1 of 12)" and an unanswered "(2 of 12)" stayed in the shade after the policy went off
      for (final id in nativeCheckIds(_notifIdBase, _notifCount)) {
        await _notifPlugin.cancel(id);
      }
      debugPrint('🔔 [INTERVAL SELFIE] Notification cancelled (id=$_notifIdBase)');
    } catch (e) {
      debugPrint('⚠️ [INTERVAL SELFIE] Failed to cancel notification: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // BUTTON SHOW / HIDE
  // ═══════════════════════════════════════════════════════════════════════════

  void _showButtonForGracePeriod() {
    if (_notifTimeMinutes <= 0) {
      debugPrint('⚠️ [INTERVAL SELFIE] notifTimeMinutes=0 — button will not show');
      return;
    }

    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📸 [INTERVAL SELFIE] ▶ SHOWING BUTTON');
    debugPrint('📸 [INTERVAL SELFIE]   duration = $_notifTimeMinutes minutes');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');

    isButtonVisible.value   = true;
    graceSecondsLeft.value  = _notifTimeMinutes * 60;

    _buttonHideTimer?.cancel();
    _graceCountdownTimer?.cancel();

    _buttonHideTimer = Timer(Duration(minutes: _notifTimeMinutes), () {
      debugPrint('⏱️ [INTERVAL SELFIE] Grace period expired — auto-hiding button');
      _hideButton();
      unawaited(_recordMissed());

      SharedPreferences.getInstance().then((prefs) {
        prefs.remove(_kPending);
        prefs.remove(_kGraceExpiry);
      });
    });

    _graceCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (graceSecondsLeft.value > 0) {
        graceSecondsLeft.value--;
        if (graceSecondsLeft.value % 30 == 0) {
          debugPrint('⏱️ [INTERVAL SELFIE] Grace countdown: ${graceSecondsLeft.value}s left');
        }
      } else {
        t.cancel();
      }
    });
  }

  void _hideButton() {
    isButtonVisible.value  = false;
    graceSecondsLeft.value = 0;
    _buttonHideTimer?.cancel();
    _graceCountdownTimer?.cancel();
    _cancelActiveNotification();
    debugPrint('📸 [INTERVAL SELFIE] Button hidden');
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // RESUME CHECK
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _showButtonFromNotificationTap() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    final isClockedIn = prefs.getBool(_kIsClockedIn) ?? false;
    if (!isClockedIn) {
      debugPrint('📸 [INTERVAL SELFIE] _showButtonFromNotificationTap: not clocked in — skip');
      return;
    }

    if (isButtonVisible.value) {
      debugPrint('📸 [INTERVAL SELFIE] _showButtonFromNotificationTap: button already visible');
      return;
    }

    int graceMin = _notifTimeMinutes;
    if (graceMin <= 0) {
      graceMin = prefs.getInt(_kNotifTimeMin) ?? 0;
    }
    if (graceMin <= 0) graceMin = 5;

    debugPrint('📸 [INTERVAL SELFIE] _showButtonFromNotificationTap: showing button graceMin=$graceMin');

    final expiry = DateTime.now().add(Duration(minutes: graceMin));
    await prefs.setBool(_kPending, true);
    await prefs.setString(_kGraceExpiry, expiry.toIso8601String());

    _notifTimeMinutes = graceMin;
    _showButtonForGracePeriod();
  }

  Future<void> _checkActiveNotification() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final isClockedIn = prefs.getBool(_kIsClockedIn) ?? false;
      if (!isClockedIn || isButtonVisible.value) return;

      final List<ActiveNotification>? active = await _notifPlugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.getActiveNotifications();

      if (active == null) return;

      final bool hasInterval = active.any((n) =>
      n.id == _notifIdBase ||
          (n.channelId == _channelId));

      debugPrint('📸 [INTERVAL SELFIE] _checkActiveNotification: hasInterval=$hasInterval activeCount=${active.length}');

      if (hasInterval) {
        await _showButtonFromNotificationTap();
      }
    } catch (e) {
      debugPrint('⚠️ [INTERVAL SELFIE] _checkActiveNotification error: $e');
    }
  }

  Future<void> _checkPendingOnResume() async {
    final prefs   = await SharedPreferences.getInstance();
    await prefs.reload();

    final isClockedIn = prefs.getBool(_kIsClockedIn) ?? false;
    if (!isClockedIn) {
      debugPrint('🔍 [INTERVAL SELFIE] _checkPendingOnResume: not clocked in — skipping, clearing pending');
      await prefs.remove(_kPending);
      await prefs.remove(_kGraceExpiry);
      _hideButton();
      return;
    }

    final pending = prefs.getBool(_kPending) ?? false;

    debugPrint('🔍 [INTERVAL SELFIE] _checkPendingOnResume: pending=$pending');

    if (!pending) return;

    final expiryStr = prefs.getString(_kGraceExpiry);
    if (expiryStr == null || expiryStr.isEmpty) {
      debugPrint('⚠️ [INTERVAL SELFIE] pending=true but no grace expiry — clearing');
      await prefs.remove(_kPending);
      return;
    }

    DateTime expiry;
    try {
      expiry = DateTime.parse(expiryStr);
    } catch (e) {
      debugPrint('⚠️ [INTERVAL SELFIE] Invalid expiry string: $expiryStr');
      await prefs.remove(_kPending);
      await prefs.remove(_kGraceExpiry);
      return;
    }

    final now       = DateTime.now();
    final remaining = expiry.difference(now);

    if (remaining.isNegative || remaining.inSeconds <= 0) {
      debugPrint('⏱️ [INTERVAL SELFIE] Grace period already expired at $expiry — clearing');
      await _recordMissed();
      await prefs.remove(_kPending);
      await prefs.remove(_kGraceExpiry);
      _hideButton();
      return;
    }

    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📸 [INTERVAL SELFIE] RESUMING GRACE PERIOD');
    debugPrint('📸 [INTERVAL SELFIE]   expiry    = $expiry');
    debugPrint('📸 [INTERVAL SELFIE]   remaining = ${remaining.inSeconds}s');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');

    isButtonVisible.value  = true;
    graceSecondsLeft.value = remaining.inSeconds;

    _buttonHideTimer?.cancel();
    _graceCountdownTimer?.cancel();

    _buttonHideTimer = Timer(remaining, () {
      debugPrint('⏱️ [INTERVAL SELFIE] Resumed grace period expired — hiding button');
      _hideButton();
      unawaited(_recordMissed());
      prefs.remove(_kPending);
      prefs.remove(_kGraceExpiry);
    });

    _graceCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (graceSecondsLeft.value > 0) {
        graceSecondsLeft.value--;
      } else {
        t.cancel();
      }
    });
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CAMERA
  // ═══════════════════════════════════════════════════════════════════════════

  Future<Uint8List?> _captureAndCompressPhoto() async {
    try {
      debugPrint('📷 [INTERVAL SELFIE] Opening front camera...');

      final ImagePicker picker = ImagePicker();
      final XFile? photo = await picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        imageQuality: 75,
      );

      if (photo == null) {
        debugPrint('📷 [INTERVAL SELFIE] Camera cancelled by user');
        return null;
      }

      Uint8List bytes = await photo.readAsBytes();
      debugPrint('📷 [INTERVAL SELFIE] Raw photo: ${bytes.length} bytes (${(bytes.length / 1024).toStringAsFixed(1)} KB)');

      bytes = await _compressBytes(bytes);
      debugPrint('📷 [INTERVAL SELFIE] After compression: ${bytes.length} bytes (${(bytes.length / 1024).toStringAsFixed(1)} KB)');

      return bytes.isEmpty ? null : bytes;
    } catch (e) {
      debugPrint('❌ [INTERVAL SELFIE] Camera error: $e');
      return null;
    }
  }

  /// v10.5 (audit 4): the server accepts JPEG only (≤ 2 MB). The old code re-encoded the photo as
  /// PNG (refused by the server, so every presence selfie was lost). JPEG, about 800 px, quality
  /// lowered until it fits.
  Future<Uint8List> _compressBytes(Uint8List bytes) async {
    const int maxBytes = 2 * 1024 * 1024;
    try {
      for (final q in const [75, 60, 45, 30]) {
        final out = await FlutterImageCompress.compressWithList(bytes, minWidth: 800, minHeight: 800, quality: q,
            format: CompressFormat.jpeg, autoCorrectionAngle: true);
        if (out.isNotEmpty && out.length <= maxBytes) return out;
      }
    } catch (e) {
      debugPrint('❌ [INTERVAL SELFIE COMPRESS] $e');
    }
    // the camera already gives a JPEG (imageQuality 75); use it when it fits
    return bytes.length <= maxBytes ? bytes : Uint8List(0);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // HELPERS
  // ═══════════════════════════════════════════════════════════════════════════

  int _parseNotifTime(String raw) {
    if (raw.isEmpty) return 0;
    try {
      final upper = raw.trim().toUpperCase();
      debugPrint('🔍 [INTERVAL SELFIE] _parseNotifTime raw="$raw" upper="$upper"');

      if (upper.contains('HR') || upper.contains('HOUR')) {
        final digits = upper.replaceAll(RegExp(r'[^0-9]'), '');
        final minutes = (int.tryParse(digits) ?? 0) * 60;
        debugPrint('🔍 [INTERVAL SELFIE] _parseNotifTime → ${minutes}min (hours)');
        return minutes;
      }
      if (upper.contains('MIN')) {
        final digits  = upper.replaceAll(RegExp(r'[^0-9]'), '');
        final minutes = int.tryParse(digits) ?? 0;
        debugPrint('🔍 [INTERVAL SELFIE] _parseNotifTime → ${minutes}min (minutes)');
        return minutes;
      }
      final digits  = upper.replaceAll(RegExp(r'[^0-9]'), '');
      final minutes = int.tryParse(digits) ?? 0;
      debugPrint('🔍 [INTERVAL SELFIE] _parseNotifTime → ${minutes}min (plain number)');
      return minutes;
    } catch (e) {
      debugPrint('⚠️ [INTERVAL SELFIE] _parseNotifTime error: $e  raw="$raw"');
      return 0;
    }
  }

  /// v10.5 (audit 17): a check not answered in time is sent as PRESENCE_CHECK
  /// { scheduledAt, missed: true } (§11 events) — queued, also offline.
  Future<void> _recordMissed() async {
    final prefs = await SharedPreferences.getInstance();
    final at = prefs.getString(_kScheduledAt);
    if (at == null) return;
    await prefs.remove(_kScheduledAt);
    await WfQueueLock.append(_kMissedQueue, at);   // sync audit (20 Oct, risk 1): shared lock
    unawaited(_syncMissed());
  }

  Future<void> _syncMissed() async {
    try {
      while (true) {
        final l = await WfQueueLock.read(_kMissedQueue);
        if (l.isEmpty) return;
        final at = DateTime.tryParse(l.first) ?? DateTime.now();
        final r = await WfApi.sendEvents([{
          'type': 'PRESENCE_CHECK', 'at': at, 'seed': 'presence-missed|${l.first}',
          'data': {'scheduledAt': WfApi.utcIso(at), 'missed': true},
        }]);
        if (WfApi.isHold(r.statusCode, WfApi.codeOf(r.body))) return;
        if (r.statusCode >= 400) {
          await WfRefused.add(stream: 'Presence checks', what: 'Missed presence check', status: r.statusCode,
              code: WfApi.codeOf(r.body), message: WfApi.messageOf(r.body), at: at);
        }
        // audit (20 Oct): only the item just sent leaves (two runs at once removed an unsent one)
        await WfQueueLock.edit(_kMissedQueue, (now) => WfApi.afterSent(now, l.first));
      }
    } catch (_) {
      // offline: stays queued
    }
  }

  /// Build 97: no checks — an empty plan, and the native alarms already set are cancelled.
  Future<void> _clearPlan() async {
    await _savePlan(const []);
    await _scheduleNative();
  }

  /// Build 97: the plan the native alarms follow (empty = no checks; see [presencePlanText]).
  Future<void> _savePlan(List<DateTime> times) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kFireTimes, presencePlanText(times));
    } catch (_) {}
  }

  /// Build 97: the native alarms follow the saved plan; false = no native side (tests, failure).
  /// iPhone (merge of build 97): there are no native alarms — the iOS channel only acknowledges
  /// this call — so the Dart timers keep running the plan, as they did before build 97.
  Future<bool> _scheduleNative() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) return false;
    try {
      await _platform.invokeMethod('scheduleIntervalSelfieAlarms');
      return true;
    } catch (_) {
      return false;
    }
  }

  void _cancelNotifTimers() {
    final count = _notifTimers.length;
    for (final t in _notifTimers) {
      t.cancel();
    }
    _notifTimers.clear();
    if (count > 0) debugPrint('🛑 [INTERVAL SELFIE] Cancelled $count notification timer(s)');
  }

  void _cancelAll() {
    _pollTimer?.cancel();
    _buttonHideTimer?.cancel();
    _graceCountdownTimer?.cancel();
    _cancelNotifTimers();
    _foregroundCheckTimer?.cancel();   // v10.5: this one kept running after onClose
    debugPrint('🛑 [INTERVAL SELFIE] All timers cancelled');
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // SELFIE UPLOAD — API POST + OFFLINE QUEUE
  //
  // Endpoint (via RemoteConfigService.getPresenceCheckPostSelfieUrl):
  //   POST <api_base_url>/presencecheckpost/selfie/
  //   Content-Type: image/jpeg
  //   Body: raw image bytes  (ORDS :body → SELFIE_IMAGE BLOB)
  //   Query: emp_id, emp_name, company_code, image_mime_type,
  //          latitude, longitude, captured_at
  //
  // Offline behaviour:
  //   • If POST fails → row saved to selfie_log (posted=0).
  //   • Every poll tick (_syncPendingSelfies) retries unposted rows.
  //   • On success → row marked posted=1 (never deleted, kept for audit).
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _uploadSelfie(Uint8List photo) async {
    final capturedAt   = DateTime.now().toIso8601String().substring(0, 19);
    // v10.5 (audit 17): the check this selfie answers (its scheduledAt), kept per capture
    try {
      final prefs = await SharedPreferences.getInstance();
      final sched = prefs.getString(_kScheduledAt);
      if (sched != null) {
        final m = Map<String, dynamic>.from(jsonDecode(prefs.getString(WfApi.kPresenceScheduled) ?? '{}') as Map);
        m[capturedAt] = sched;
        await prefs.setString(WfApi.kPresenceScheduled, jsonEncode(m));
        await prefs.remove(_kScheduledAt);   // answered: not "missed"
      }
    } catch (_) {}
    final loc          = await _getCurrentLocation();

    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📤 [SELFIE UPLOAD] Starting upload');
    debugPrint('📤 [SELFIE UPLOAD]   empId       = $_empId');
    debugPrint('📤 [SELFIE UPLOAD]   empName     = $_empName');
    debugPrint('📤 [SELFIE UPLOAD]   companyCode = $_companyCode');
    debugPrint('📤 [SELFIE UPLOAD]   capturedAt  = $capturedAt');
    debugPrint('📤 [SELFIE UPLOAD]   lat/lng     = ${loc.lat} / ${loc.lng}');
    debugPrint('📤 [SELFIE UPLOAD]   imageSize   = ${(photo.length / 1024).toStringAsFixed(1)} KB (raw bytes)');
    debugPrint('══════════════════════════════════════════════════════');

    final success = await _postSelfieToApi(
      empId:      _empId,
      empName:    _empName,
      companyCode: _companyCode,
      imageBytes: photo,
      lat:        loc.lat,
      lng:        loc.lng,
      capturedAt: capturedAt,
    );

    if (success) {
      debugPrint('✅ [SELFIE UPLOAD] Posted to API successfully');
    } else {
      debugPrint('📴 [SELFIE UPLOAD] API failed — saving offline for later sync');
      await _saveSelfieOffline(
        empId:       _empId,
        empName:     _empName,
        companyCode: _companyCode,
        base64Image: base64Encode(photo),
        lat:         loc.lat,
        lng:         loc.lng,
        capturedAt:  capturedAt,
      );
    }
  }

  /// HTTP POST via RemoteConfigService URL (no hardcoded base URL).
  Future<bool> _postSelfieToApi({
    required String    empId,
    required String    empName,
    required String    companyCode,
    required Uint8List imageBytes,
    required double    lat,
    required double    lng,
    required String    capturedAt,
    String?            atUtc,
  }) async {
    // Build URL via RemoteConfigService
    final uri = Uri.parse(RemoteConfigService.getPresenceCheckPostSelfieUrl(
      empId:        empId,
      empName:      empName,
      companyCode:  companyCode,
      imageMimeType: 'image/jpeg',
      lat:          lat,
      lng:          lng,
      capturedAt:   capturedAt,
    ));

    try {
      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('📤 [SELFIE POST] ➜ REQUEST');
      debugPrint('📤 [SELFIE POST]   URL          : $uri');
      debugPrint('📤 [SELFIE POST]   Method       : POST');
      debugPrint('📤 [SELFIE POST]   Content-Type : image/jpeg');
      debugPrint('📤 [SELFIE POST]   ── Query Params ──');
      debugPrint('📤 [SELFIE POST]   emp_id         = $empId');
      debugPrint('📤 [SELFIE POST]   emp_name       = $empName');
      debugPrint('📤 [SELFIE POST]   company_code   = $companyCode');
      debugPrint('📤 [SELFIE POST]   image_mime_type= image/jpeg');
      debugPrint('📤 [SELFIE POST]   latitude       = $lat');
      debugPrint('📤 [SELFIE POST]   longitude      = $lng');
      debugPrint('📤 [SELFIE POST]   captured_at    = $capturedAt');
      debugPrint('📤 [SELFIE POST]   ── Body ──');
      debugPrint('📤 [SELFIE POST]   raw image bytes= ${imageBytes.length} bytes (${(imageBytes.length / 1024).toStringAsFixed(1)} KB)');
      debugPrint('📤 [SELFIE POST]   (ORDS :body binds this to SELFIE_IMAGE BLOB)');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('📤 [SELFIE POST]   Sending request — waiting for server...');

      final response = await WfApi.postPresenceSelfie(imageBytes, lat, lng, capturedAt, atUtc: atUtc)
          .timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          debugPrint('');
          debugPrint('══════════════════════════════════════════════════════');
          debugPrint('⏱️ [SELFIE POST] TIMEOUT — no response after 20s');
          debugPrint('⏱️ [SELFIE POST]   Server: ${RemoteConfigService.getApiBaseUrl()}');
          debugPrint('⏱️ [SELFIE POST]   Selfie will be saved offline and retried');
          debugPrint('══════════════════════════════════════════════════════');
          debugPrint('');
          throw TimeoutException('Selfie POST timed out after 20s', const Duration(seconds: 20));
        },
      );

      // v10.5 (audit 4): a 4xx other than auth / frozen / update / rate-limit is a permanent refusal —
      // counted as done so it never blocks the queue (it is logged), not retried for ever.
      final int sc = response.statusCode;
      // Phase 1 (17 Oct audit E5): one rule for every queue (WfApi.outcomeOf). Consent not yet
      // accepted and the other hold codes wait; a real refusal is LISTED as not accepted (it was
      // only logged, so an answered presence check looked missed with no trace why).
      final outcome = WfApi.outcomeOf(sc, response.body);
      final bool permanent = outcome == 'refused';
      if (permanent) {
        debugPrint('🛑 [SELFIE POST] refused for good ($sc) — listed, dropped from the queue');
        await WfRefused.add(stream: 'Presence checks', what: 'Presence selfie', status: sc,
            code: WfApi.codeOf(response.body), message: WfApi.messageOf(response.body));
      }
      final bool isSuccess = outcome == 'sent' || permanent;
      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('📥 [SELFIE POST] ← RESPONSE');
      debugPrint('📥 [SELFIE POST]   Status Code  : ${response.statusCode}');
      debugPrint('📥 [SELFIE POST]   Status Text  : ${isSuccess ? "✅ SUCCESS" : "❌ FAILED"}');
      debugPrint('📥 [SELFIE POST]   Content-Type : ${response.headers['content-type'] ?? 'N/A'}');
      debugPrint('📥 [SELFIE POST]   Body Length  : ${response.body.length} chars');
      debugPrint('📥 [SELFIE POST]   Body         : ${response.body.substring(0, response.body.length.clamp(0, 500))}');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');

      return isSuccess;
    } catch (e) {
      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('❌ [SELFIE POST] EXCEPTION');
      debugPrint('❌ [SELFIE POST]   Error: $e');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return false;
    }
  }

  Future<void> _saveSelfieOffline({
    required String empId,
    required String empName,
    required String companyCode,
    required String base64Image,
    required double lat,
    required double lng,
    required String capturedAt,
  }) async {
    try {
      final db = DBHelper();
      await db.insert(DBHelper.selfieLogTable, {
        'emp_id'         : empId,
        'emp_name'       : empName,
        'company_code'   : companyCode,
        'selfie_image'   : await WfVault.sealText(base64Image),   // v10.6 (audit 3): encrypted while waiting
        'at_utc'         : WfApi.atUtcNow(),                      // v10.6 (audit 2)
        'image_mime_type': 'image/jpeg',
        'latitude'       : lat,
        'longitude'      : lng,
        'captured_at'    : capturedAt,
        'posted'         : 0,
      });
      debugPrint('💾 [SELFIE UPLOAD] Offline row saved — will retry on next poll');
    } catch (e) {
      debugPrint('❌ [SELFIE UPLOAD] _saveSelfieOffline error: $e');
    }
  }

  /// v9.4: the sign-out sync and the unsent-records capture run this too.
  Future<void> syncPendingNow() async {
    await _syncPendingSelfies();
    await _syncMissed();   // v10.5
  }

  Future<void> _syncPendingSelfies() async {
    try {
      final db       = DBHelper();
      final unposted = await db.getUnposted(DBHelper.selfieLogTable);

      if (unposted.isEmpty) return;

      debugPrint('');
      debugPrint('🔄 [SELFIE SYNC] Found ${unposted.length} unsynced selfie(s) — retrying...');

      for (final row in unposted) {
        final rowId = row['id']?.toString() ?? '';
        if (rowId.isEmpty) continue;

        final success = await _postSelfieToApi(
          empId:       row['emp_id']?.toString()       ?? '',
          empName:     row['emp_name']?.toString()     ?? '',
          companyCode: row['company_code']?.toString() ?? '',
          imageBytes:  base64Decode(await WfVault.openText(row['selfie_image']?.toString()) ?? ''),
          lat:         (row['latitude']  as num?)?.toDouble() ?? 0.0,
          lng:         (row['longitude'] as num?)?.toDouble() ?? 0.0,
          capturedAt:  row['captured_at']?.toString()  ?? '',
          atUtc:       row['at_utc']?.toString(),
        );

        if (success) {
          await db.markAsPosted(DBHelper.selfieLogTable, 'id', rowId);
          debugPrint('✅ [SELFIE SYNC] Synced selfie id=$rowId (captured ${row['captured_at']})');
        } else {
          debugPrint('📴 [SELFIE SYNC] Still offline — selfie id=$rowId will retry next poll');
          break;
        }
      }
    } catch (e) {
      debugPrint('❌ [SELFIE SYNC] _syncPendingSelfies error: $e');
    }
  }

  Future<({double lat, double lng})> _getCurrentLocation() async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        debugPrint('⚠️ [SELFIE UPLOAD] Location service disabled — using 0.0,0.0');
        return (lat: 0.0, lng: 0.0);
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        debugPrint('⚠️ [SELFIE UPLOAD] Location permission denied — using 0.0,0.0');
        return (lat: 0.0, lng: 0.0);
      }

      final pos = await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.medium)).timeout(const Duration(seconds: 8));

      debugPrint('📍 [SELFIE UPLOAD] Location: ${pos.latitude}, ${pos.longitude}');
      return (lat: pos.latitude, lng: pos.longitude);
    } catch (e) {
      debugPrint('⚠️ [SELFIE UPLOAD] _getCurrentLocation error: $e — using 0.0,0.0');
      return (lat: 0.0, lng: 0.0);
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// WIDGET — IntervalSelfieButton
// ═══════════════════════════════════════════════════════════════════════════════

class IntervalSelfieButton extends StatelessWidget {
  const IntervalSelfieButton({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<IntervalSelfieService>()) {
      debugPrint('⚠️ [INTERVAL SELFIE BUTTON] Service not registered — widget invisible');
      return const SizedBox.shrink();
    }

    return Obx(() {
      final service = IntervalSelfieService.to;

      if (!service.isButtonVisible.value) return const SizedBox.shrink();

      final secondsLeft = service.graceSecondsLeft.value;
      final minutes     = secondsLeft ~/ 60;
      final seconds     = secondsLeft % 60;
      final countdown   = '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';

      // run 2 retest (F73): no log line here — it ran every second and pushed the tracker's lines out of the phone log

      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: GestureDetector(
          onTap: () => service.onSelfieButtonTapped(context),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF7C3AED), Color(0xFF4F46E5)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF7C3AED).withOpacity(0.40),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.18),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.camera_front_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),

                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Interval Selfie Verification',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Tap to verify your presence · expires in $countdown',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.75),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),

                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.18),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.arrow_forward_ios_rounded,
                    color: Colors.white,
                    size: 14,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}