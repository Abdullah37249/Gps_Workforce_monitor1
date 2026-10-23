

import '../ui/notification_tap.dart';
import 'wf_api.dart';
import 'wf_policy.dart';
import 'wf_vault.dart';
import 'wf_refused.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';                                    // ✅ OFFLINE: File I/O
import 'dart:typed_data';
import 'wf_refresh.dart';   // push audit (20 Oct)

import 'wf_location_settings.dart';
import 'package:connectivity_plus/connectivity_plus.dart'; // ✅ OFFLINE: Connectivity check
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';   // ✅ OFFLINE: Local path
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzData;
import 'package:timezone/timezone.dart' as tz;
import 'remote_config_service.dart';
import 'wf_outbox.dart';

import '../ui/app_toast.dart';
// ─────────────────────────────────────────────────────────────────────────────
// MODEL
// ─────────────────────────────────────────────────────────────────────────────

class SelfiePolicy {
  final int    id;
  final String empId;
  final String empName;
  final int    shiftGraceMinutes; // parsed from SHIFT_GRACE_TIME
  final int    shiftNotifCount;
  final String companyCode;

  const SelfiePolicy({
    required this.id,
    required this.empId,
    required this.empName,
    required this.shiftGraceMinutes,
    required this.shiftNotifCount,
    required this.companyCode,
  });

  @override
  String toString() =>
      'SelfiePolicy(id=$id empId=$empId grace=${shiftGraceMinutes}min notifCount=$shiftNotifCount)';
}

// ─────────────────────────────────────────────────────────────────────────────
// SERVICE
// ─────────────────────────────────────────────────────────────────────────────

class SelfieNotificationPolicyService extends GetxService {
  // ── Singleton accessor ────────────────────────────────────────────────────
  static SelfieNotificationPolicyService get to =>
      Get.find<SelfieNotificationPolicyService>();

  // ── Tag for debug logs ────────────────────────────────────────────────────
  static const String _TAG = 'SelfiePolicy';

  // ── Notification channel constants ────────────────────────────────────────
  static const String _CHANNEL_ID   = 'selfie_grace_notif_channel';
  static const String _CHANNEL_NAME = 'Selfie Grace Notifications';
  static const int    _NOTIF_BASE_ID = 7000; // avoids collision with existing notif IDs

  // ── SharedPreferences keys (prefixed flutter. per project convention) ──────
  static const String _KEY_GRACE_END_MS    = 'flutter.selfie_grace_end_ms';
  static const String _KEY_TOTAL_NOTIFS    = 'flutter.selfie_total_notifs';
  static const String _KEY_SENT_NOTIFS     = 'flutter.selfie_notifs_sent';
  static const String _KEY_GRACE_ACTIVE    = 'flutter.selfie_grace_active';
  /// v10.10 (audit P12): grace start, so a restore can tell which reminders already fired.
  static const String _KEY_GRACE_START_MS  = 'flutter.selfie_grace_start_ms';
  static const String _KEY_SELFIE_DONE     = 'flutter.selfie_done'; // ✅ selfie le li gayi
  static const String _KEY_SELFIE_DONE_FOR = 'wf_post_shift_done_for'; // v10.5: which clock-out it was for
  /// v10.5 (audit 16): the time of the automatic clock-out at shift end (set by TimerCard) — the
  /// post-shift selfie is asked only after one (never without a clock-in that day).
  static const String kPostShiftFrom = 'wf_post_shift_from';

  bool _doneForThisShiftEnd(SharedPreferences prefs) =>
      (prefs.getBool(_KEY_SELFIE_DONE) ?? false) &&
      prefs.getString(_KEY_SELFIE_DONE_FOR) == (prefs.getString(kPostShiftFrom) ?? '');

  // ── Policy category live-update keys (stored in SharedPrefs) ─────────────
  static const String _KEY_POLICY_GRACE_MIN  = 'flutter.selfie_policy_grace_min';
  static const String _KEY_POLICY_NOTIF_COUNT= 'flutter.selfie_policy_notif_count';
  static const String _KEY_POLICY_EMP_ID     = 'flutter.selfie_policy_emp_id';
  static const String _KEY_POLICY_COMPANY    = 'flutter.selfie_policy_company';

  // ── ✅ OFFLINE: Pending selfie keys ───────────────────────────────────────
  static const String _KEY_SELFIE_PENDING      = 'flutter.selfie_pending';       // bool
  static const String _KEY_SELFIE_PENDING_PATH = 'flutter.selfie_pending_path';  // local file path
  static const String _KEY_SELFIE_PENDING_META = 'flutter.selfie_pending_meta';  // JSON metadata
  // Audit 23 Oct (SA-03): selfies taken while one already waits (JSON metadata each, oldest first)
  static const String _KEY_SELFIE_PENDING_MORE = 'flutter.selfie_pending_more';

  // ── Observable state (consumed by SelfieGraceButton widget) ──────────────
  final RxBool isButtonEnabled  = false.obs;
  final RxInt  graceSecondsLeft = 0.obs;
  final RxBool isFetching       = false.obs;
  /// Phase 1 (17 Oct audit): a selfie is being taken / uploaded — the button is off until it ends.
  final RxBool isTakingSelfie   = false.obs;

  // ── Internals ─────────────────────────────────────────────────────────────
  late final FlutterLocalNotificationsPlugin _notifPlugin;
  Timer?      _countdownTimer;
  Timer?      _policyRefreshTimer;          // ✅ ~1 min live policy refresh
  String      _lastEmpId      = '';
  String      _lastCompanyCode= '';
  // v10.10 (audit P13): reminder N always uses id _NOTIF_BASE_ID + N (was an ever-growing
  // counter, never cancelled — each initialize() added another full set).
  static const int _MAX_NOTIFS = 50;
  int _notifIdFor(int seqNum) => _NOTIF_BASE_ID + seqNum;
  // Audit 23 Oct (SA-02): in-app fallback reminder timers, cancelled once the selfie is done.
  final List<Timer> _fallbackTimers = [];
  Timer?      _shiftEndTimer;               // v10.10 (audit P13): the single shift-end one-shot
  String?     _initKey;                     // v10.10 (audit P13): emp|company|shift-end already set up

  // ── ✅ OFFLINE: Connectivity ───────────────────────────────────────────────
  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool _isOnline = false;

  // ══════════════════════════════════════════════════════════════════════════
  // LIFECYCLE
  // ══════════════════════════════════════════════════════════════════════════

  @override
  Future<void> onInit() async {
    super.onInit();
    await _setupNotifications();
    await _restoreGraceState();

    // ── ✅ OFFLINE: Initial connectivity check ─────────────────────────────
    try {
      final results = await WfNet.check();
      _isOnline = results.any((r) => r != ConnectivityResult.none);
      debugPrint('🌐 [$_TAG] Initial connectivity: ${_isOnline ? "ONLINE" : "OFFLINE"}');
    } catch (_) {}

    // ── ✅ OFFLINE: Listen for connectivity changes ────────────────────────
    _connectivitySubscription = _connectivity.onConnectivityChanged.listen((results) {
      final bool wasOnline = _isOnline;
      _isOnline = results.any((r) => r != ConnectivityResult.none);
      debugPrint('🌐 [$_TAG] Connectivity changed: ${_isOnline ? "ONLINE" : "OFFLINE"}');

      if (_isOnline && !wasOnline) {
        debugPrint('🔄 [$_TAG] Internet restored — syncing pending selfie...');
        _syncPendingSelfie();

        // Also refresh policy data when connectivity restores
        if (_lastEmpId.isNotEmpty && _lastCompanyCode.isNotEmpty) {
          _fetchAndStorePolicyCategory(_lastEmpId, _lastCompanyCode);
        }
      }
    });

    // ── ✅ OFFLINE: Sync any pending selfie on startup (if online) ─────────
    _syncPendingSelfie();

    debugPrint('✅ [$_TAG] Service ready');
  }

  @override
  void onClose() {
    _countdownTimer?.cancel();
    _policyRefreshTimer?.cancel();
    _shiftEndTimer?.cancel();             // v10.10 (audit P13)
    _connectivitySubscription?.cancel();  // ✅ OFFLINE: Cancel connectivity listener
    super.onClose();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // PUBLIC: called from HomeScreen.initState  (or after _loadUserData)
  // ══════════════════════════════════════════════════════════════════════════

  /// Main entry point — fetch policy then activate grace window if applicable.
  Future<void> initialize(String empId, String companyCode) async {
    debugPrint('🚀 [$_TAG] initialize(empId=$empId companyCode=$companyCode)');
    _lastEmpId       = empId;
    _lastCompanyCode = companyCode;
    // v10.10 (audit P13): idempotent — home_screen and timer_card both call this; a repeat for the
    // same employee and the same shift-end clock-out only keeps the refresh timer alive.
    final prefs = await SharedPreferences.getInstance();
    final key = '$empId|$companyCode|${prefs.getString(kPostShiftFrom) ?? ''}';
    if (key == _initKey) {
      if (!(_policyRefreshTimer?.isActive ?? false)) _startPolicyRefreshTimer();
      debugPrint('ℹ️ [$_TAG] initialize: already set up for this shift end — skip');
      return;
    }
    _initKey = key;
    await fetchPolicy(empId, companyCode);
    _startPolicyRefreshTimer();
    _followConfigChanges();
  }

  // push audit (20 Oct): a policy changed by HR (push REFRESH / RELOAD_CONFIG, heartbeat, resume)
  // applies at once — the timer alone left it up to /config.refreshSec (5 min) late
  StreamSubscription<Set<String>>? _configSub;
  void _followConfigChanges() {
    _configSub ??= WfRefresh.changes.listen((t) {
      if (_lastEmpId.isEmpty || _lastCompanyCode.isEmpty) return;
      if (!WfRefresh.matches(t, WfRefresh.configTopics)) return;
      unawaited(_fetchAndStorePolicyCategory(_lastEmpId, _lastCompanyCode));
    });
  }

  // ── Policy category live refresh (every ~1 minute) ────────────────────────
  void _startPolicyRefreshTimer() {
    _policyRefreshTimer?.cancel();
    // Run 2 (F21): /config was fetched every minute on top of the config refresher; it now follows
    // the company's config refresh time (/config.config.refreshSec, default 5 min).
    _policyRefreshTimer = Timer.periodic(Duration(seconds: WfPolicy.configRefreshSec), (_) async {
      if (_lastEmpId.isEmpty || _lastCompanyCode.isEmpty) return;
      debugPrint('🔄 [$_TAG] [POLICY REFRESH] Fetching live policy at ${DateTime.now()}');
      await _fetchAndStorePolicyCategory(_lastEmpId, _lastCompanyCode);
    });
    debugPrint('✅ [$_TAG] Policy refresh timer started (every ${WfPolicy.configRefreshSec}s)');
  }

  /// Fetches only the policy category fields and stores them in SharedPrefs.
  /// Does NOT re-activate the grace window — that is handled separately.
  /// ✅ OFFLINE: If offline, uses cached policy from SharedPrefs silently.
  Future<void> _fetchAndStorePolicyCategory(String empId, String companyCode) async {
    // ── ✅ OFFLINE: Skip API call if offline, use cached values ──────────
    if (!_isOnline) {
      debugPrint('📴 [$_TAG] [POLICY REFRESH] Offline — using cached policy');
      return;
    }

    try {
      final Uri uri = Uri.parse(RemoteConfigService.getSelfiePolicyUrl(empId, companyCode));
      debugPrint('📦 [$_TAG] [POLICY REFRESH] policy from the saved /config');   // 20 Oct: no network call per tick

      final response = await WfApi.legacyGet('selfie_policy', uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 15));

      debugPrint('📥 [$_TAG] [POLICY REFRESH] Status=${response.statusCode}  Body=${response.body}');

      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint('❌ [$_TAG] [POLICY REFRESH] Non-2xx — skip');
        return;
      }

      final dynamic decoded = jsonDecode(response.body);
      Map<String, dynamic>? row;
      if (decoded is Map<String, dynamic>) {
        final List? items = decoded['items'] as List?;
        if (items != null && items.isNotEmpty) {
          row = items.first as Map<String, dynamic>;
        } else if (decoded.containsKey('SHIFT_GRACE_TIME') ||
            decoded.containsKey('shift_grace_time')) {
          row = decoded;
        }
      } else if (decoded is List && decoded.isNotEmpty) {
        row = decoded.first as Map<String, dynamic>;
      }

      if (row == null) {
        debugPrint('⚠️ [$_TAG] [POLICY REFRESH] No row found');
        return;
      }

      final String graceRaw  = _pickField(row, ['shift_grace_time', 'SHIFT_GRACE_TIME']) ?? '0';
      final String notifRaw  = _pickField(row, ['shift_notif_count', 'SHIFT_NOTIF_COUNT']) ?? '0';
      final int graceMinutes = _parseGraceTimeToMinutes(graceRaw);
      final int notifCount   = int.tryParse(notifRaw.trim()) ?? 0;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_KEY_POLICY_GRACE_MIN,   graceMinutes);
      await prefs.setInt(_KEY_POLICY_NOTIF_COUNT, notifCount);
      await prefs.setString(_KEY_POLICY_EMP_ID,   empId);
      await prefs.setString(_KEY_POLICY_COMPANY,  companyCode);

      debugPrint('✅ [$_TAG] [POLICY REFRESH] Stored → graceMin=$graceMinutes  notifCount=$notifCount');
    } catch (e) {
      debugPrint('❌ [$_TAG] [POLICY REFRESH] Error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // NOTIFICATION SETUP
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _setupNotifications() async {
    _notifPlugin = FlutterLocalNotificationsPlugin();

    const AndroidInitializationSettings androidInit =
    AndroidInitializationSettings('@mipmap/ic_launcher');
    const DarwinInitializationSettings iosInit =
    DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const InitializationSettings initSettings =
    InitializationSettings(android: androidInit, iOS: iosInit);

    await _notifPlugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (res) {
        debugPrint('📲 [$_TAG] Notification tapped: ${res.payload}');
        openFromNotificationPayload(res.payload);   // audit (15 Oct)
      },
    );

    // Create dedicated notification channel
    await _notifPlugin
        .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(
      const AndroidNotificationChannel(
        _CHANNEL_ID,
        _CHANNEL_NAME,
        description: 'Reminders to take attendance selfie during grace period',
        importance: Importance.high,
        enableVibration: true,
        playSound: true,
      ),
    );

    // Initialize timezone (needed for zonedSchedule — works even when app killed)
    try {
      tzData.initializeTimeZones();
      debugPrint('✅ [$_TAG] Timezone initialized (${tz.local.name})');
    } catch (e) {
      debugPrint('⚠️ [$_TAG] Timezone init failed: $e — will use timer-only fallback');
    }

    debugPrint('✅ [$_TAG] Notifications channel ready: $_CHANNEL_ID');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // API CALL  (with full debug logs as requested)
  // ✅ OFFLINE: Uses cached policy when offline
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> fetchPolicy(String empId, String companyCode) async {
    if (empId.isEmpty || companyCode.isEmpty) {
      debugPrint('⚠️ [$_TAG] fetchPolicy: empId or companyCode empty — skip');
      return;
    }

    isFetching.value = true;

    try {
      // ── ✅ OFFLINE: If no internet, use cached policy to activate grace ─
      if (!_isOnline) {
        debugPrint('📴 [$_TAG] fetchPolicy: OFFLINE — trying cached policy');
        await _activateGraceWindowFromCache(empId, companyCode);
        return;
      }

      final Uri uri = Uri.parse(RemoteConfigService.getSelfiePolicyUrl(empId, companyCode));

      debugPrint('🌐 [$_TAG] ── API REQUEST ──────────────────────────────');
      debugPrint('🌐 [$_TAG] GET  $uri');
      debugPrint('🌐 [$_TAG] ─────────────────────────────────────────────');

      final response = await WfApi.legacyGet('selfie_policy', uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 15));

      debugPrint('📥 [$_TAG] ── API RESPONSE ─────────────────────────────');
      debugPrint('📥 [$_TAG] Status : ${response.statusCode}');
      debugPrint('📥 [$_TAG] Body   : ${response.body}');
      debugPrint('📥 [$_TAG] ─────────────────────────────────────────────');

      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint('❌ [$_TAG] Non-2xx response — aborting');
        return;
      }

      final dynamic decoded = jsonDecode(response.body);

      // ── Parse response (handles: flat map, {items:[]}, bare list) ─────────
      Map<String, dynamic>? row;

      if (decoded is Map<String, dynamic>) {
        final List? items = decoded['items'] as List?;
        if (items != null && items.isNotEmpty) {
          row = items.first as Map<String, dynamic>;
          debugPrint('📦 [$_TAG] Found row in items[]');
        } else if (decoded.containsKey('SHIFT_GRACE_TIME') ||
            decoded.containsKey('shift_grace_time')) {
          row = decoded;
          debugPrint('📦 [$_TAG] Found row as flat map');
        }
      } else if (decoded is List && decoded.isNotEmpty) {
        row = decoded.first as Map<String, dynamic>;
        debugPrint('📦 [$_TAG] Found row as bare array[0]');
      }

      if (row == null) {
        debugPrint('⚠️ [$_TAG] No policy row found in response');
        return;
      }

      // ── Extract fields (case-insensitive) ─────────────────────────────────
      final String graceRaw    = _pickField(row, ['shift_grace_time', 'SHIFT_GRACE_TIME']) ?? '0';
      final String notifRaw    = _pickField(row, ['shift_notif_count', 'SHIFT_NOTIF_COUNT']) ?? '0';
      final String idRaw       = _pickField(row, ['id', 'ID']) ?? '0';
      final String empNameRaw  = _pickField(row, ['emp_name', 'EMP_NAME']) ?? '';
      final String companyRaw  = _pickField(row, ['company_code', 'COMPANY_CODE']) ?? companyCode;

      final int graceMinutes = _parseGraceTimeToMinutes(graceRaw);
      final int notifCount   = int.tryParse(notifRaw.trim()) ?? 0;
      final int policyId     = int.tryParse(idRaw.trim()) ?? 0;

      final policy = SelfiePolicy(
        id                : policyId,
        empId             : empId,
        empName           : empNameRaw,
        shiftGraceMinutes : graceMinutes,
        shiftNotifCount   : notifCount,
        companyCode       : companyRaw,
      );

      debugPrint('📋 [$_TAG] Policy parsed: $policy');
      debugPrint('📋 [$_TAG]   graceRaw="$graceRaw"  → ${graceMinutes}min');
      debugPrint('📋 [$_TAG]   notifRaw="$notifRaw"  → $notifCount notifications');

      // ── ✅ OFFLINE: Cache policy values for offline use ─────────────────
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_KEY_POLICY_GRACE_MIN,   graceMinutes);
      await prefs.setInt(_KEY_POLICY_NOTIF_COUNT, notifCount);
      await prefs.setString(_KEY_POLICY_EMP_ID,   empId);
      await prefs.setString(_KEY_POLICY_COMPANY,  companyCode);

      if (graceMinutes <= 0 || notifCount <= 0) {
        debugPrint('⚠️ [$_TAG] graceMinutes=$graceMinutes notifCount=$notifCount — nothing to schedule');
        return;
      }

      await _activateGraceWindow(policy);
    } catch (e) {
      debugPrint('❌ [$_TAG] fetchPolicy error: $e');
      // ── ✅ OFFLINE: On network error, fall back to cached policy ─────────
      debugPrint('📴 [$_TAG] Falling back to cached policy after error');
      await _activateGraceWindowFromCache(empId, companyCode);
    } finally {
      isFetching.value = false;
    }
  }

  // ── ✅ OFFLINE: Activate grace window using cached policy from SharedPrefs ─
  Future<void> _activateGraceWindowFromCache(String empId, String companyCode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final int graceMinutes = prefs.getInt(_KEY_POLICY_GRACE_MIN) ?? 0;
      final int notifCount   = prefs.getInt(_KEY_POLICY_NOTIF_COUNT) ?? 0;

      if (graceMinutes <= 0 || notifCount <= 0) {
        debugPrint('📴 [$_TAG] [CACHE] No cached policy — cannot activate grace window offline');
        return;
      }

      debugPrint('📴 [$_TAG] [CACHE] Using cached policy: graceMin=$graceMinutes  notifCount=$notifCount');

      final policy = SelfiePolicy(
        id                : 0,
        empId             : empId,
        empName           : '',
        shiftGraceMinutes : graceMinutes,
        shiftNotifCount   : notifCount,
        companyCode       : companyCode,
      );

      await _activateGraceWindow(policy);
    } catch (e) {
      debugPrint('❌ [$_TAG] [CACHE] _activateGraceWindowFromCache error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // GRACE WINDOW ACTIVATION
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _activateGraceWindow(SelfiePolicy policy) async {
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('🪟 [$_TAG] [GRACE WINDOW] ===== _activateGraceWindow =====');
    debugPrint('🪟 [$_TAG] Policy: graceMin=${policy.shiftGraceMinutes}  notifCount=${policy.shiftNotifCount}');

    final prefs = await SharedPreferences.getInstance();

    // ✅ Selfie already le li — grace window dobara activate mat karo
    final bool selfieDone = _doneForThisShiftEnd(prefs);
    debugPrint('🪟 [$_TAG] selfie_done flag = $selfieDone');
    if (selfieDone) {
      debugPrint('ℹ️ [$_TAG] [GRACE WINDOW] Selfie already taken — skipping. '
          'To reset: call resetSelfieDoneFlag() on next clock-in.');
      debugPrint('══════════════════════════════════════════════════════');
      return;
    }

    // Get shift end time

    // v10.5 (audit 16): the window starts at the automatic clock-out at shift end (TimerCard);
    // without one there is nothing to ask (before: cached_end_time of any day, also with no clock-in)
    final DateTime? shiftEnd = DateTime.tryParse(prefs.getString(kPostShiftFrom) ?? '');
    if (shiftEnd == null || DateTime.now().difference(shiftEnd).inHours >= 12) {
      debugPrint('ℹ️ [$_TAG] [GRACE WINDOW] no automatic shift-end clock-out — nothing to ask');
      return;
    }
    final DateTime  now      = DateTime.now();

    debugPrint('⏰ [$_TAG] [GRACE WINDOW] shiftEnd (parsed) = $shiftEnd');
    debugPrint('⏰ [$_TAG] [GRACE WINDOW] now               = $now');

    if (policy.shiftGraceMinutes <= 0) {
      debugPrint('❌ [$_TAG] [GRACE WINDOW] graceMinutes = ${policy.shiftGraceMinutes} — nothing to do. '
          'Check SHIFT_GRACE_TIME in the policy API response.');
      debugPrint('══════════════════════════════════════════════════════');
      return;
    }
    if (policy.shiftNotifCount <= 0) {
      debugPrint('❌ [$_TAG] [GRACE WINDOW] notifCount = ${policy.shiftNotifCount} — nothing to do. '
          'Check SHIFT_NOTIF_COUNT in the policy API response.');
      debugPrint('══════════════════════════════════════════════════════');
      return;
    }

    // ✅ SHIFT END GUARD
    if (now.isBefore(shiftEnd)) {
      final Duration untilShiftEnd = shiftEnd.difference(now);
      debugPrint('⏳ [$_TAG] [GRACE WINDOW] Shift NOT ended yet.');
      debugPrint('⏳ [$_TAG]   Shift ends in: ${untilShiftEnd.inMinutes}min ${untilShiftEnd.inSeconds % 60}s');
      debugPrint('⏳ [$_TAG]   Button will appear at: $shiftEnd');
      debugPrint('⏳ [$_TAG]   Scheduling internal Timer to fire at shift end...');
      _shiftEndTimer?.cancel(); // v10.10 (audit P13): one timer, not one per call
      _shiftEndTimer = Timer(untilShiftEnd, () async {
        debugPrint('✅ [$_TAG] [GRACE WINDOW] Timer fired — shift end reached at ${DateTime.now()}. Activating now.');
        final refreshedPrefs = await SharedPreferences.getInstance();
        final DateTime graceStart = shiftEnd;
        final DateTime graceEnd   = graceStart.add(Duration(minutes: policy.shiftGraceMinutes));
        debugPrint('⏰ [$_TAG] [GRACE WINDOW] graceStart=$graceStart  graceEnd=$graceEnd');
        await refreshedPrefs.setInt(_KEY_GRACE_END_MS, graceEnd.millisecondsSinceEpoch);
        await refreshedPrefs.setInt(_KEY_GRACE_START_MS, graceStart.millisecondsSinceEpoch); // v10.10 (audit P12)
        await refreshedPrefs.setInt(_KEY_TOTAL_NOTIFS,  policy.shiftNotifCount);
        await refreshedPrefs.setInt(_KEY_SENT_NOTIFS,   0);
        await refreshedPrefs.setBool(_KEY_GRACE_ACTIVE, true);
        _enableButtonWithCountdown(graceEnd, refreshedPrefs);
        _scheduleNotifications(graceStart, graceEnd, policy.shiftNotifCount, refreshedPrefs, sentAlready: 0);
      });
      debugPrint('══════════════════════════════════════════════════════');
      return;
    }

    // Shift already ended
    final DateTime graceBase = shiftEnd;
    final DateTime graceEnd  = graceBase.add(Duration(minutes: policy.shiftGraceMinutes));

    debugPrint('⏰ [$_TAG] [GRACE WINDOW] Shift already ended.');
    debugPrint('⏰ [$_TAG]   graceBase = $graceBase');
    debugPrint('⏰ [$_TAG]   graceEnd  = $graceEnd  (grace = ${policy.shiftGraceMinutes}min)');
    debugPrint('⏰ [$_TAG]   now       = $now');

    if (now.isAfter(graceEnd)) {
      debugPrint('❌ [$_TAG] [GRACE WINDOW] Grace window ALREADY EXPIRED.');
      debugPrint('❌ [$_TAG]   graceEnd was: $graceEnd');
      debugPrint('❌ [$_TAG]   now is      : $now');
      debugPrint('❌ [$_TAG]   Expired ${now.difference(graceEnd).inMinutes}min ago.');
      debugPrint('❌ [$_TAG]   Button will NOT appear. Increase SHIFT_GRACE_TIME or initialize earlier.');
      debugPrint('══════════════════════════════════════════════════════');
      return;
    }

    final int remainingSec = graceEnd.difference(now).inSeconds;
    debugPrint('✅ [$_TAG] [GRACE WINDOW] Grace window ACTIVE — ${remainingSec}s remaining');

    await prefs.setInt(_KEY_GRACE_END_MS, graceEnd.millisecondsSinceEpoch);
    await prefs.setInt(_KEY_GRACE_START_MS, graceBase.millisecondsSinceEpoch); // v10.10 (audit P12)
    await prefs.setInt(_KEY_TOTAL_NOTIFS,  policy.shiftNotifCount);
    await prefs.setInt(_KEY_SENT_NOTIFS,   0);
    await prefs.setBool(_KEY_GRACE_ACTIVE, true);

    debugPrint('✅ [$_TAG] [GRACE WINDOW] Prefs saved. Enabling button now...');

    final int alreadyElapsedSec = now.difference(graceBase).inSeconds;
    _enableButtonWithCountdown(graceEnd, prefs);

    final int totalNotifs  = policy.shiftNotifCount;
    final int totalSecs    = graceEnd.difference(graceBase).inSeconds;
    final int interval     = totalSecs ~/ totalNotifs;
    final int sentAlready  = (alreadyElapsedSec ~/ interval).clamp(0, totalNotifs);
    debugPrint('📲 [$_TAG] [GRACE WINDOW] Scheduling notifications: sentAlready=$sentAlready/$totalNotifs');
    await prefs.setInt(_KEY_SENT_NOTIFS, sentAlready);
    _scheduleNotifications(graceBase, graceEnd, totalNotifs, prefs, sentAlready: sentAlready);

    debugPrint('✅ [$_TAG] [GRACE WINDOW] ===== COMPLETE =====');
    debugPrint('══════════════════════════════════════════════════════');
  }

  // ── Enable button + start second-by-second countdown ─────────────────────

  void _enableButtonWithCountdown(DateTime graceEnd, SharedPreferences prefs) {
    debugPrint('');
    debugPrint('🟢 [$_TAG] [BUTTON] _enableButtonWithCountdown called');
    debugPrint('🟢 [$_TAG] [BUTTON] graceEnd = $graceEnd');
    debugPrint('🟢 [$_TAG] [BUTTON] isButtonEnabled BEFORE = ${isButtonEnabled.value}');

    isButtonEnabled.value  = true;
    graceSecondsLeft.value = graceEnd.difference(DateTime.now()).inSeconds.clamp(0, 999999);

    debugPrint('🟢 [$_TAG] [BUTTON] isButtonEnabled SET TO = ${isButtonEnabled.value}');
    debugPrint('🟢 [$_TAG] [BUTTON] graceSecondsLeft = ${graceSecondsLeft.value}s');
    debugPrint('🟢 [$_TAG] [BUTTON] Starting countdown timer...');

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      final rem = graceEnd.difference(DateTime.now()).inSeconds;
      if (rem <= 0) {
        graceSecondsLeft.value = 0;
        isButtonEnabled.value  = false;
        t.cancel();
        _clearSavedState(prefs);
        debugPrint('⏰ [$_TAG] [BUTTON] Grace window expired — button DISABLED');
      } else {
        graceSecondsLeft.value = rem;
      }
    });
    debugPrint('🟢 [$_TAG] [BUTTON] Countdown timer started ✅');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // NOTIFICATION SCHEDULING
  // ══════════════════════════════════════════════════════════════════════════

  void _scheduleNotifications(
      DateTime graceStart,
      DateTime graceEnd,
      int count,
      SharedPreferences prefs, {
        required int sentAlready,
      }) {
    if (count <= 0) return;

    final int totalMs   = graceEnd.difference(graceStart).inMilliseconds;
    final int intervalMs = (totalMs / count).round();
    final DateTime now   = DateTime.now();

    // v10.10 (audit P13): drop any earlier schedule of the not-yet-due reminders before re-adding
    // them under the same fixed ids (already-shown ones stay in the tray).
    for (int i = sentAlready; i < _MAX_NOTIFS; i++) {
      _notifPlugin.cancel(_notifIdFor(i + 1)).catchError((_) {});
    }

    debugPrint('📲 [$_TAG] Scheduling ${count - sentAlready} notifications '
        '(interval=${intervalMs ~/ 1000}s, sentAlready=$sentAlready/$count)');

    for (int i = sentAlready; i < count; i++) {
      final DateTime fireAt = graceStart.add(Duration(milliseconds: intervalMs * (i + 1)));
      final int     seqNum  = i + 1;

      if (fireAt.isAfter(graceEnd)) {
        debugPrint('📲 [$_TAG] Notif $seqNum would exceed graceEnd — skip');
        break;
      }

      const String title  = 'Attendance Selfie';
      const String body   = 'Your shift has ended. Please take your selfie.';

      final Duration delay = fireAt.difference(now);

      if (delay.isNegative || delay.inSeconds < 2) {
        debugPrint('📲 [$_TAG] Notif $seqNum/$count: firing immediately (past $fireAt)');
        _showNotification(_notifIdFor(seqNum), title, body, seqNum, count, prefs); // v10.10 (audit P13)
      } else {
        debugPrint('📲 [$_TAG] Notif $seqNum/$count: in ${delay.inSeconds}s at $fireAt');

        // v10.5 (audit 16): ONE notification per reminder — the exact alarm; the in-app Timer
        // only when the alarm could not be scheduled (before: both, so every reminder came twice)
        final int notifId = _notifIdFor(seqNum); // v10.10 (audit P13): fixed id
        _scheduleZoned(
          id     : notifId,
          at     : fireAt,
          title  : title,
          body   : body,
          seqNum : seqNum,
          total  : count,
          onFailed: () => _fallbackTimers.add(Timer(delay, () => _showNotification(notifId, title, body, seqNum, count, prefs))),
        );
      }
    }
  }

  Future<void> _showNotification(
      int id,
      String title,
      String body,
      int seqNum,
      int total,
      SharedPreferences prefs,
      ) async {
    // Audit 23 Oct (SA-02): never remind once the selfie is already done.
    if (prefs.getBool(_KEY_SELFIE_DONE) == true) {
      debugPrint('🔕 [$_TAG] Selfie already done — skip reminder id=$id');
      return;
    }
    debugPrint('🔔 [$_TAG] Showing notification $seqNum/$total  id=$id');
    try {
      await _notifPlugin.show(
        id,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            _CHANNEL_ID,
            _CHANNEL_NAME,
            channelDescription : 'Selfie attendance grace period reminder',
            importance         : Importance.high,
            priority           : Priority.high,
            enableVibration    : true,
            autoCancel         : true,
            category           : AndroidNotificationCategory.reminder,
          ),
          iOS: DarwinNotificationDetails(
            presentAlert : true,
            presentBadge : true,
            presentSound : true,
            interruptionLevel: InterruptionLevel.timeSensitive,
          ),
        ),
        payload: 'selfie_grace_$seqNum',
      );

      final int newSent = (prefs.getInt(_KEY_SENT_NOTIFS) ?? 0) + 1;
      await prefs.setInt(_KEY_SENT_NOTIFS, newSent);
      debugPrint('✅ [$_TAG] Notification sent: $newSent/$total');
    } catch (e) {
      debugPrint('❌ [$_TAG] _showNotification error: $e');
    }
  }

  void _scheduleZoned(
      {required int id,
        required DateTime at,
        required String title,
        required String body,
        required int seqNum,
        required int total,
        void Function()? onFailed}) {
    try {
      final tz.TZDateTime tzAt = tz.TZDateTime.from(at, tz.local);
      _notifPlugin.zonedSchedule(
        id,
        title,
        body,
        tzAt,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            _CHANNEL_ID,
            _CHANNEL_NAME,
            importance     : Importance.high,
            priority       : Priority.high,
            enableVibration: true,
            autoCancel     : true,
            category       : AndroidNotificationCategory.reminder,
          ),
          iOS: DarwinNotificationDetails(
            presentAlert   : true,
            presentSound   : true,
            interruptionLevel: InterruptionLevel.timeSensitive,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
        payload: 'selfie_grace_zoned_$seqNum',
      ).then((_) {
        debugPrint(
            '📲 [$_TAG] zonedSchedule OK: id=$id at=$at notif=$seqNum/$total');
      }).catchError((e) {
        debugPrint('⚠️ [$_TAG] zonedSchedule failed: $e (timer fallback covers it)');
        onFailed?.call();
      });
    } catch (e) {
      debugPrint('⚠️ [$_TAG] _scheduleZoned setup error: $e');
      onFailed?.call();
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // STATE RESTORATION
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> _restoreGraceState() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      if (_doneForThisShiftEnd(prefs)) {
        debugPrint('ℹ️ [$_TAG] Selfie already taken — button stays hidden');
        return;
      }

      if (!(prefs.getBool(_KEY_GRACE_ACTIVE) ?? false)) {
        debugPrint('ℹ️ [$_TAG] No saved grace state to restore');
        return;
      }

      final int?  graceEndMs  = prefs.getInt(_KEY_GRACE_END_MS);
      final int?  totalNotifs = prefs.getInt(_KEY_TOTAL_NOTIFS);
      final int?  graceStartMs = prefs.getInt(_KEY_GRACE_START_MS);

      if (graceEndMs == null || totalNotifs == null) {
        debugPrint('⚠️ [$_TAG] Incomplete saved state — clearing');
        await _clearSavedState(prefs);
        return;
      }

      final DateTime graceEnd = DateTime.fromMillisecondsSinceEpoch(graceEndMs);
      final DateTime now      = DateTime.now();

      if (now.isAfter(graceEnd)) {
        debugPrint('⚠️ [$_TAG] Restored grace period already expired — clearing');
        await _clearSavedState(prefs);
        return;
      }

      _enableButtonWithCountdown(graceEnd, prefs);

      // v10.10 (audit P12): reminders were set as OS alarms (zonedSchedule) that never bumped the
      // sent counter, so every app start re-showed all of them. "Already sent" now comes from the
      // schedule (fire time <= now); only the future ones are (re)scheduled, under the same ids.
      if (graceStartMs == null || totalNotifs <= 0) {
        debugPrint('ℹ️ [$_TAG] Restored grace period (no start saved) — not rescheduling reminders');
        return;
      }
      final DateTime graceStart = DateTime.fromMillisecondsSinceEpoch(graceStartMs);
      final int intervalMs = (graceEnd.difference(graceStart).inMilliseconds / totalNotifs).round();
      final int sentAlready = intervalMs <= 0
          ? totalNotifs
          : (now.difference(graceStart).inMilliseconds ~/ intervalMs).clamp(0, totalNotifs);
      debugPrint('✅ [$_TAG] Restored grace period: ${graceEnd.difference(now).inSeconds}s left '
          '| due=$sentAlready/$totalNotifs');
      await prefs.setInt(_KEY_SENT_NOTIFS, sentAlready);
      _scheduleNotifications(graceStart, graceEnd, totalNotifs, prefs, sentAlready: sentAlready);
    } catch (e) {
      debugPrint('❌ [$_TAG] _restoreGraceState error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ OFFLINE: CONNECTIVITY HELPER
  // ══════════════════════════════════════════════════════════════════════════

  Future<bool> _checkCurrentConnectivity() async {
    try {
      final results = await WfNet.check();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ OFFLINE: SAVE SELFIE LOCALLY
  // Selfie image ko app ke documents folder mein save karta hai.
  // Metadata (emp_id, company_code, lat, lng, etc.) SharedPrefs mein store.
  // Returns true if save successful, false otherwise.
  // ══════════════════════════════════════════════════════════════════════════

  Future<bool> _saveSelfieLocally(Uint8List imageBytes) async {
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('💾 [$_TAG] [LOCAL SAVE] ===== START =====');

    try {
      // ── Get local storage directory ───────────────────────────────────────
      final Directory appDir = await getApplicationDocumentsDirectory();
      final String timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final String fileName  = 'selfie_pending_$timestamp.jpg';
      final String filePath  = '${appDir.path}/$fileName';

      // ── Write image bytes to file ─────────────────────────────────────────
      final File imageFile = File(filePath);
      await WfVault.writeFile(imageFile, imageBytes);   // v10.6 (audit 3): encrypted while waiting
      debugPrint('💾 [$_TAG] [LOCAL SAVE] Image written: $filePath (${imageBytes.length} bytes)');

      // ── Read SharedPreferences for metadata ───────────────────────────────
      final prefs = await SharedPreferences.getInstance();

      // emp_id
      String empId = '';
      for (final k in ['emp_id', 'userId', 'user_id', 'empId', 'EMP_ID']) {
        final v = prefs.get(k);
        if (v != null && v.toString().trim().isNotEmpty) {
          empId = v.toString().trim();
          break;
        }
      }

      // emp_name
      String empName = 'Unknown';
      for (final k in ['emp_name', 'empName', 'employee_name', 'name', 'userName', 'user_name']) {
        final v = prefs.get(k);
        if (v != null && v.toString().trim().isNotEmpty) {
          empName = v.toString().trim();
          break;
        }
      }

      // company_code
      String companyCode = '';
      for (final k in ['company_code', 'companyCode', 'COMPANY_CODE', 'comp_code']) {
        final v = prefs.get(k);
        if (v != null && v.toString().trim().isNotEmpty) {
          companyCode = v.toString().trim();
          break;
        }
      }

      // attendance_out_id
      final String attendanceOutId = (prefs.get('attendanceId') ?? '').toString().trim();

      // captured_at timestamp
      final String capturedAt = DateFormat("yyyy-MM-dd'T'HH:mm:ss").format(DateTime.now());

      // GPS — best effort (short timeout to not block UI)
      double lat = 0.0;
      double lng = 0.0;
      try {
        final LocationPermission perm = await Geolocator.checkPermission();
        if (perm != LocationPermission.denied && perm != LocationPermission.deniedForever) {
          final bool serviceOn = await Geolocator.isLocationServiceEnabled();
          if (serviceOn) {
            final Position pos = await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.medium)).timeout(const Duration(seconds: 5));
            lat = pos.latitude;
            lng = pos.longitude;
            debugPrint('💾 [$_TAG] [LOCAL SAVE] GPS: lat=$lat  lng=$lng');
          }
        }
      } catch (locErr) {
        debugPrint('⚠️ [$_TAG] [LOCAL SAVE] GPS unavailable: $locErr — saving with lat=0 lng=0');
      }

      // ── Build metadata map ────────────────────────────────────────────────
      final Map<String, dynamic> meta = {
        'emp_id'           : empId,
        'emp_name'         : empName,
        'company_code'     : companyCode,
        'latitude'         : lat,
        'longitude'        : lng,
        'captured_at'      : capturedAt,
        'created_at'       : capturedAt,
        'attendance_out_id': attendanceOutId,
        'image_mime_type'  : 'image/jpeg',
        'local_file'       : filePath,
        'saved_at'         : DateTime.now().toIso8601String(),
        'at_utc'           : WfApi.atUtcNow(),   // v10.6 (audit 2): the exact instant
      };

      // Audit 23 Oct (SA-03): one already waits — this one queues behind it (never overwrites it)
      if ((prefs.getBool(_KEY_SELFIE_PENDING) ?? false) && prefs.getString(_KEY_SELFIE_PENDING_META) != null) {
        await prefs.setStringList(_KEY_SELFIE_PENDING_MORE,
            [...(prefs.getStringList(_KEY_SELFIE_PENDING_MORE) ?? const <String>[]), jsonEncode(meta)]);
        debugPrint('💾 [$_TAG] [LOCAL SAVE] Queued behind the waiting selfie');
        return true;
      }

      // ── Store pending info in SharedPreferences ───────────────────────────
      await prefs.setBool(_KEY_SELFIE_PENDING, true);
      await prefs.setString(_KEY_SELFIE_PENDING_PATH, filePath);
      await prefs.setString(_KEY_SELFIE_PENDING_META, jsonEncode(meta));

      debugPrint('💾 [$_TAG] [LOCAL SAVE] Metadata saved to SharedPrefs');
      debugPrint('💾 [$_TAG] [LOCAL SAVE]   emp_id=$empId  company=$companyCode  file=$fileName');
      debugPrint('💾 [$_TAG] [LOCAL SAVE] ===== SUCCESS =====');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return true;
    } catch (e) {
      debugPrint('❌ [$_TAG] [LOCAL SAVE] Error: $e');
      debugPrint('💾 [$_TAG] [LOCAL SAVE] ===== FAILED =====');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ OFFLINE: SYNC PENDING SELFIE
  // Internet aane par locally saved selfie server pe post karta hai.
  // Grace window expire ho chuki ho tab bhi sync hota hai.
  // ══════════════════════════════════════════════════════════════════════════

  /// v9.4: the sign-out sync and the unsent-records capture run this too.
  Future<void> syncPendingSelfieNow() => _syncPendingSelfie();

  Future<void> _syncPendingSelfie() async {
    // Audit 23 Oct (SA-03): one by one while each is sent or refused, the next waiting one moves up
    for (var n = 0; n < 20; n++) {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(_KEY_SELFIE_PENDING) ?? false) && !await _promoteNextSelfie(prefs)) return;
      if (!await _syncOnePendingSelfie()) return;
    }
  }

  /// Audit 23 Oct (SA-03): moves the oldest queued selfie into the pending slot; false = none.
  Future<bool> _promoteNextSelfie(SharedPreferences prefs) async {
    final more = List<String>.from(prefs.getStringList(_KEY_SELFIE_PENDING_MORE) ?? const <String>[]);
    if (more.isEmpty) return false;
    final next = more.removeAt(0);
    String path = '';
    try { path = '${(jsonDecode(next) as Map)['local_file'] ?? ''}'; } catch (_) {}
    await prefs.setBool(_KEY_SELFIE_PENDING, true);
    await prefs.setString(_KEY_SELFIE_PENDING_PATH, path);
    await prefs.setString(_KEY_SELFIE_PENDING_META, next);
    await prefs.setStringList(_KEY_SELFIE_PENDING_MORE, more);
    return true;
  }

  /// true = the slot is done (sent / refused / unusable) and the next may go; false = stop for now.
  Future<bool> _syncOnePendingSelfie() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final bool pending = prefs.getBool(_KEY_SELFIE_PENDING) ?? false;
      if (!pending) return false;

      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('🔄 [$_TAG] [OFFLINE SYNC] ===== Syncing pending selfie =====');

      // ── Check connectivity ────────────────────────────────────────────────
      final bool online = await _checkCurrentConnectivity();
      if (!online) {
        debugPrint('📴 [$_TAG] [OFFLINE SYNC] Still offline — sync deferred');
        debugPrint('══════════════════════════════════════════════════════');
        return false;
      }

      // ── Read saved file path and metadata ────────────────────────────────
      final String? filePath = prefs.getString(_KEY_SELFIE_PENDING_PATH);
      final String? metaStr  = prefs.getString(_KEY_SELFIE_PENDING_META);

      if (filePath == null || metaStr == null) {
        debugPrint('⚠️ [$_TAG] [OFFLINE SYNC] Missing path or metadata — clearing stale flag');
        await _clearPendingSelfieData(prefs);
        return true;
      }

      // ── Read local image file ─────────────────────────────────────────────
      final File imageFile = File(filePath);
      if (!await imageFile.exists()) {
        debugPrint('⚠️ [$_TAG] [OFFLINE SYNC] Local image file not found: $filePath — clearing');
        await _clearPendingSelfieData(prefs);
        return true;
      }

      final Uint8List imageBytes = await WfVault.readFile(imageFile);
      debugPrint('🔄 [$_TAG] [OFFLINE SYNC] Image loaded: ${imageBytes.length} bytes');

      // ── Parse metadata ────────────────────────────────────────────────────
      final Map<String, dynamic> meta = jsonDecode(metaStr) as Map<String, dynamic>;
      debugPrint('🔄 [$_TAG] [OFFLINE SYNC] Metadata: emp_id=${meta['emp_id']}  company=${meta['company_code']}');

      // ── POST selfie using saved metadata ──────────────────────────────────
      final String outcome = await _postSelfieWithMetadata(imageBytes, meta);

      if (outcome == 'refused') {
        // Audit 23 Oct (SA-04): a final 4xx is listed as refused (kept visible), no longer retried forever
        try { await imageFile.delete(); } catch (_) {}
        await _clearPendingSelfieData(prefs);
        return true;
      }
      if (outcome == 'sent') {
        // ── Delete local file and clear pending flag ──────────────────────
        try { await imageFile.delete(); } catch (_) {}
        await _clearPendingSelfieData(prefs);

        debugPrint('✅ [$_TAG] [OFFLINE SYNC] Pending selfie uploaded successfully');
        debugPrint('✅ [$_TAG] [OFFLINE SYNC] Local file deleted: $filePath');

        // Show snackbar (safe — app may or may not be in foreground)
        try {
          AppToast.getSnackbar(
            '✅ Selfie Synced',
            'Offline selfie has been uploaded successfully',
            snackPosition  : SnackPosition.TOP,
            backgroundColor: Colors.green.shade700,
            colorText      : Colors.white,
            duration       : const Duration(seconds: 3),
            icon           : const Icon(Icons.cloud_done_outlined, color: Colors.white),
          );
        } catch (_) {}
        return true;
      } else {
        debugPrint('❌ [$_TAG] [OFFLINE SYNC] Upload failed — will retry on next connection');
      }

      debugPrint('🔄 [$_TAG] [OFFLINE SYNC] ===== END =====');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return false;
    } catch (e) {
      debugPrint('❌ [$_TAG] [OFFLINE SYNC] Error: $e');
      return false;
    }
  }

  // ── Clear pending selfie SharedPrefs keys ─────────────────────────────────
  Future<void> _clearPendingSelfieData(SharedPreferences prefs) async {
    await prefs.remove(_KEY_SELFIE_PENDING);
    await prefs.remove(_KEY_SELFIE_PENDING_PATH);
    await prefs.remove(_KEY_SELFIE_PENDING_META);
    debugPrint('🧹 [$_TAG] Pending selfie data cleared from SharedPrefs');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ✅ OFFLINE: POST SELFIE WITH PRE-BUILT METADATA
  // Pending selfie sync ke liye — metadata pehle se JSON mein hai.
  // Same multipart POST logic, sirf metadata map se fields lete hai.
  // ══════════════════════════════════════════════════════════════════════════

  /// Audit 23 Oct (SA-04): 'sent' | 'keep' (try later) | 'refused' (listed in WfRefused).
  Future<String> _postSelfieWithMetadata(Uint8List imageBytes, Map<String, dynamic> meta) async {
    debugPrint('');
    debugPrint('📤 [$_TAG] [OFFLINE POST] ===== Posting pending selfie =====');

    try {
      final String empId           = meta['emp_id']?.toString() ?? '';
      final String empName         = meta['emp_name']?.toString() ?? 'Unknown';
      final String companyCode     = meta['company_code']?.toString() ?? '';
      final String capturedAt      = meta['captured_at']?.toString() ?? DateFormat("yyyy-MM-dd'T'HH:mm:ss").format(DateTime.now());
      final String attendanceOutId = meta['attendance_out_id']?.toString() ?? '';
      final String latStr          = (meta['latitude']  ?? 0.0).toString();
      final String lngStr          = (meta['longitude'] ?? 0.0).toString();

      if (empId.isEmpty || companyCode.isEmpty) {
        debugPrint('❌ [$_TAG] [OFFLINE POST] emp_id or company_code empty — cannot post');
        return 'keep';
      }

      if (imageBytes.isEmpty) {
        debugPrint('❌ [$_TAG] [OFFLINE POST] imageBytes empty — cannot post');
        return 'keep';
      }

      final String filename = 'selfie_${empId}_$capturedAt.jpg';

      debugPrint('📤 [$_TAG] [OFFLINE POST] URL = ${RemoteConfigService.getSelfiePostUrl()}');
      debugPrint('📤 [$_TAG] [OFFLINE POST] emp_id=$empId  company=$companyCode  file=$filename');

      final uri = Uri.parse(RemoteConfigService.getSelfiePostUrl());
      final request = http.MultipartRequest('POST', uri)
        ..headers['Accept'] = 'application/json'
        ..fields['emp_id']             = empId
        ..fields['emp_name']           = empName
        ..fields['company_code']       = companyCode
        ..fields['latitude']           = latStr
        ..fields['longitude']          = lngStr
        ..fields['captured_at']        = capturedAt
        ..fields['at_utc']             = meta['at_utc']?.toString() ?? ''   // v10.6 (audit 2)
        ..fields['created_at']         = capturedAt
        ..fields['attendance_out_id']  = attendanceOutId
        ..fields['image_mime_type']    = 'image/jpeg'
        ..files.add(
          http.MultipartFile.fromBytes(
            'selfie_image',
            imageBytes,
            filename: filename,
          ),
        );

      final response = await WfApi.postShiftSelfie(imageBytes, request.fields);

      debugPrint('📥 [$_TAG] [OFFLINE POST] Status: ${response.statusCode}');
      debugPrint('📥 [$_TAG] [OFFLINE POST] Body: ${response.body}');

      final outcome = WfApi.outcomeOf(response.statusCode, response.body);
      if (outcome == 'sent') {
        debugPrint('✅ [$_TAG] [OFFLINE POST] ===== SUCCESS =====');
      } else if (outcome == 'refused' && response.statusCode >= 400 && response.statusCode < 500) {
        // Audit 23 Oct (SA-04): final 4xx — recorded like other refused records, not retried forever
        await WfRefused.add(stream: 'Selfies', what: 'Shift selfie', status: response.statusCode,
            code: WfApi.codeOf(response.body), message: WfApi.messageOf(response.body),
            at: DateTime.tryParse('${meta['at_utc'] ?? ''}'));
        debugPrint('❌ [$_TAG] [OFFLINE POST] ===== REFUSED — status ${response.statusCode} =====');
      } else {
        debugPrint('❌ [$_TAG] [OFFLINE POST] ===== FAILED — status ${response.statusCode} =====');
        return 'keep';
      }
      return outcome;
    } catch (e) {
      debugPrint('💥 [$_TAG] [OFFLINE POST] Exception: $e');
      return 'keep';
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CAMERA OPEN  (called from SelfieGraceButton widget)
  // ✅ OFFLINE: Offline hone par locally save karta hai, online par POST.
  // ══════════════════════════════════════════════════════════════════════════

  Future<void> openCamera(BuildContext context) async {
    // Phase 1 (17 Oct audit): busy at the first tap — the button stayed on until the upload ended,
    // so a second tap opened a second camera and sent a second selfie. Released in the finally.
    if (isTakingSelfie.value) return;
    isTakingSelfie.value = true;
    debugPrint('📷 [$_TAG] Opening camera for selfie...');
    try {
      final ImagePicker picker = ImagePicker();
      final XFile? photo = await picker.pickImage(
        source              : ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        imageQuality        : 40,
        maxWidth            : 800,
        maxHeight           : 800,
      );

      if (photo == null) {
        debugPrint('📷 [$_TAG] User cancelled camera — no photo taken');
        return;
      }

      debugPrint('📸 [$_TAG] Selfie captured: ${photo.path}');

      // ── Read image bytes ───────────────────────────────────────────────────
      final Uint8List imageBytes = await photo.readAsBytes();
      debugPrint('📸 [$_TAG] Image size: ${imageBytes.length} bytes');

      // ── ✅ OFFLINE: Check connectivity before deciding how to proceed ──────
      final bool online = await _checkCurrentConnectivity();
      debugPrint('🌐 [$_TAG] Connectivity at selfie time: ${online ? "ONLINE" : "OFFLINE"}');

      bool posted      = false;
      bool savedLocally = false;

      if (online) {
        // ── ONLINE: Try to upload immediately ─────────────────────────────
        if (context.mounted) {
          AppToast.getSnackbar(
            '📤 Uploading Selfie',
            'Please wait, uploading to server...',
            snackPosition  : SnackPosition.TOP,
            backgroundColor: Colors.blueGrey.shade700,
            colorText      : Colors.white,
            duration       : const Duration(seconds: 60),
            showProgressIndicator: true,
            icon           : const Icon(Icons.cloud_upload_outlined, color: Colors.white),
          );
        }

        posted = await _postSelfieToApi(imageBytes);
        debugPrint('📤 [$_TAG] POST result: $posted');

        // ── Dismiss uploading snackbar ────────────────────────────────────
        Get.closeAllSnackbars();

        if (!posted) {
          // Online but API failed — save locally as fallback
          debugPrint('⚠️ [$_TAG] Online POST failed — saving locally as fallback');
          savedLocally = await _saveSelfieLocally(imageBytes);
        }
      } else {
        // ── OFFLINE: Save locally, sync later ────────────────────────────
        debugPrint('📴 [$_TAG] Device OFFLINE — saving selfie locally for later sync');
        savedLocally = await _saveSelfieLocally(imageBytes);
      }

      // ── Always hide button and clear grace state after selfie attempt ──────
      _countdownTimer?.cancel();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_KEY_SELFIE_DONE, true);
      // v10.5 (audit 16): done for THIS automatic clock-out only (before: for the rest of the sign-in)
      await prefs.setString(_KEY_SELFIE_DONE_FOR, prefs.getString(kPostShiftFrom) ?? '');
      await _clearSavedState(prefs);
      await _cancelAllReminders(); // Audit 23 Oct (SA-02)
      debugPrint('✅ [$_TAG] Selfie done — button hidden, grace state cleared, done flag saved');

      // ── Show appropriate result snackbar ───────────────────────────────────
      if (context.mounted) {
        if (posted) {
          // Uploaded immediately
          AppToast.getSnackbar(
            '✅ Selfie Posted',
            'Attendance selfie uploaded successfully',
            snackPosition  : SnackPosition.TOP,
            backgroundColor: Colors.green.shade700,
            colorText      : Colors.white,
            duration       : const Duration(seconds: 3),
            icon           : const Icon(Icons.check_circle_outline, color: Colors.white),
          );
        } else if (savedLocally) {
          // Saved locally (offline or online-but-failed)
          AppToast.getSnackbar(
            '💾 Selfie Saved Offline',
            online
                ? 'Upload failed. Selfie saved locally — will auto-sync when connection is stable.'
                : 'No internet. Selfie saved locally — will upload automatically when online.',
            snackPosition  : SnackPosition.TOP,
            backgroundColor: Colors.orange.shade700,
            colorText      : Colors.white,
            duration       : const Duration(seconds: 4),
            icon           : const Icon(Icons.save_alt_outlined, color: Colors.white),
          );
        } else {
          // Both upload and local save failed
          AppToast.getSnackbar(
            '⚠️ Selfie Failed',
            'Could not save selfie. Please try again.',
            snackPosition  : SnackPosition.TOP,
            backgroundColor: Colors.red.shade700,
            colorText      : Colors.white,
            duration       : const Duration(seconds: 4),
            icon           : const Icon(Icons.warning_amber_rounded, color: Colors.white),
          );
        }
      }
    } catch (e) {
      debugPrint('❌ [$_TAG] openCamera error: $e');
      if (context.mounted) {
        // Phase 1 (17 Oct audit): plain words, not the raw exception
        AppToast.getSnackbar(
          'Selfie not taken',
          'The camera could not be opened or the selfie could not be saved. Please try again.',
          backgroundColor: Colors.red.shade700,
          colorText      : Colors.white,
        );
      }
    } finally {
      isTakingSelfie.value = false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // SELFIE POST API  — ultra-detailed debug version
  // (Original method — unchanged. Called only when online.)
  // ══════════════════════════════════════════════════════════════════════════

  Future<bool> _postSelfieToApi(Uint8List imageBytes) async {
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('📤 [$_TAG] [SELFIE POST] ===== START =====');
    debugPrint('══════════════════════════════════════════════════════');

    try {

      // ── STEP 1: Dump ALL SharedPreferences keys ────────────────────────────
      debugPrint('');
      debugPrint('📦 [$_TAG] [STEP-1] Reading SharedPreferences...');
      final prefs = await SharedPreferences.getInstance();
      // v10.5 (audit 10): no preferences dump (it printed the employee's data to the log)

      // ── STEP 2: Extract emp_id ─────────────────────────────────────────────
      debugPrint('');
      debugPrint('👤 [$_TAG] [STEP-2] Extracting emp_id...');
      final List<String> empIdKeys = ['emp_id', 'userId', 'user_id', 'empId', 'EMP_ID'];
      String empId = '';
      for (final k in empIdKeys) {
        final v = prefs.get(k);
        debugPrint('👤 [$_TAG] [STEP-2]   trying "$k" → ${v == null ? "null" : '"$v"'}');
        if (v != null && v.toString().trim().isNotEmpty) {
          empId = v.toString().trim();
          debugPrint('👤 [$_TAG] [STEP-2]   ✅ Found in "$k": "$empId"');
          break;
        }
      }
      debugPrint('👤 [$_TAG] [STEP-2] emp_id = "$empId"');
      if (empId.isEmpty) {
        debugPrint('❌ [$_TAG] [STEP-2] emp_id is EMPTY — cannot post selfie. Check key name in SharedPreferences above.');
        debugPrint('══════════════════════════════════════════════════════');
        return false;
      }
      debugPrint('✅ [$_TAG] [STEP-2] emp_id OK');

      // ── STEP 3: Extract emp_name ───────────────────────────────────────────
      debugPrint('');
      debugPrint('👤 [$_TAG] [STEP-3] Extracting emp_name (trying multiple keys)...');
      final List<String> nameKeys = [
        'emp_name', 'empName', 'employee_name', 'name', 'userName', 'user_name',
      ];
      String empName = '';
      for (final k in nameKeys) {
        final v = prefs.get(k);
        debugPrint('👤 [$_TAG] [STEP-3]   trying "$k" → ${v == null ? "null" : '"$v"'}');
        if (v != null && v.toString().trim().isNotEmpty) {
          empName = v.toString().trim();
          debugPrint('👤 [$_TAG] [STEP-3]   ✅ Found in "$k": "$empName"');
          break;
        }
      }
      if (empName.isEmpty) {
        empName = 'Unknown';
        debugPrint('⚠️ [$_TAG] [STEP-3] emp_name not found — using "Unknown". Add correct key to nameKeys list above.');
      }
      debugPrint('👤 [$_TAG] [STEP-3] emp_name = "$empName"');

      // ── STEP 4: Extract company_code ──────────────────────────────────────
      debugPrint('');
      debugPrint('🏢 [$_TAG] [STEP-4] Extracting company_code...');
      final List<String> companyKeys = [
        'company_code', 'companyCode', 'COMPANY_CODE', 'comp_code',
      ];
      String companyCode = '';
      for (final k in companyKeys) {
        final v = prefs.get(k);
        debugPrint('🏢 [$_TAG] [STEP-4]   trying "$k" → ${v == null ? "null" : '"$v"'}');
        if (v != null && v.toString().trim().isNotEmpty) {
          companyCode = v.toString().trim();
          debugPrint('🏢 [$_TAG] [STEP-4]   ✅ Found in "$k": "$companyCode"');
          break;
        }
      }
      if (companyCode.isEmpty) {
        debugPrint('❌ [$_TAG] [STEP-4] company_code is EMPTY — check key name in SharedPreferences dump above.');
        debugPrint('══════════════════════════════════════════════════════');
        return false;
      }
      debugPrint('🏢 [$_TAG] [STEP-4] company_code = "$companyCode"');

      // ── STEP 5: Image bytes validation ────────────────────────────────────
      debugPrint('');
      debugPrint('🖼️ [$_TAG] [STEP-5] Validating image bytes...');
      debugPrint('🖼️ [$_TAG] [STEP-5] imageBytes.length = ${imageBytes.length} bytes (${(imageBytes.length / 1024).toStringAsFixed(1)} KB)');
      if (imageBytes.isEmpty) {
        debugPrint('❌ [$_TAG] [STEP-5] imageBytes is EMPTY — aborting');
        debugPrint('══════════════════════════════════════════════════════');
        return false;
      }
      if (imageBytes.length >= 3) {
        debugPrint('🖼️ [$_TAG] [STEP-5] First 4 bytes (hex): '
            '${imageBytes[0].toRadixString(16).padLeft(2,'0').toUpperCase()} '
            '${imageBytes[1].toRadixString(16).padLeft(2,'0').toUpperCase()} '
            '${imageBytes[2].toRadixString(16).padLeft(2,'0').toUpperCase()} '
            '${imageBytes.length > 3 ? imageBytes[3].toRadixString(16).padLeft(2,'0').toUpperCase() : "--"}'
            ' (JPEG starts with FF D8 FF)');
      }
      debugPrint('✅ [$_TAG] [STEP-5] Image bytes OK');

      // ── STEP 6: Get GPS location ───────────────────────────────────────────
      debugPrint('');
      debugPrint('📍 [$_TAG] [STEP-6] Getting GPS location...');
      double latitude  = 0.0;
      double longitude = 0.0;

      try {
        LocationPermission permission = await Geolocator.checkPermission();
        debugPrint('📍 [$_TAG] [STEP-6] Current permission = $permission');

        if (permission == LocationPermission.denied) {
          debugPrint('📍 [$_TAG] [STEP-6] Permission denied — requesting...');
          permission = await Geolocator.requestPermission();
          debugPrint('📍 [$_TAG] [STEP-6] After request = $permission');
        }

        if (permission == LocationPermission.deniedForever) {
          debugPrint('⚠️ [$_TAG] [STEP-6] Permission DENIED FOREVER — posting with lat=0 lng=0');
        } else if (permission == LocationPermission.denied) {
          debugPrint('⚠️ [$_TAG] [STEP-6] Permission still DENIED — posting with lat=0 lng=0');
        } else {
          debugPrint('📍 [$_TAG] [STEP-6] Permission OK — fetching position (timeout 10s)...');
          final bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
          debugPrint('📍 [$_TAG] [STEP-6] Location service enabled = $serviceEnabled');

          if (!serviceEnabled) {
            debugPrint('⚠️ [$_TAG] [STEP-6] Location SERVICE is OFF — posting with lat=0 lng=0');
          } else {
            final Position pos = await Geolocator.getCurrentPosition(locationSettings: await WfLocationSettings.get(accuracy: LocationAccuracy.high)).timeout(const Duration(seconds: 10));
            latitude  = pos.latitude;
            longitude = pos.longitude;
            debugPrint('✅ [$_TAG] [STEP-6] GPS OK → lat=$latitude  lng=$longitude  accuracy=${pos.accuracy}m');
          }
        }
      } catch (locErr, locStack) {
        debugPrint('⚠️ [$_TAG] [STEP-6] Location ERROR: $locErr');
        debugPrint('⚠️ [$_TAG] [STEP-6] Stack: $locStack');
        debugPrint('⚠️ [$_TAG] [STEP-6] Proceeding with lat=0 lng=0');
      }

      // ── STEP 7: Build fields ───────────────────────────────────────────────
      debugPrint('');
      debugPrint('📋 [$_TAG] [STEP-7] Building request fields...');
      final String capturedAt = DateFormat("yyyy-MM-dd'T'HH:mm:ss").format(DateTime.now());
      final String filename   = 'selfie_${empId}_$capturedAt.jpg';

      final String attendanceOutId = (prefs.get('attendanceId') ?? '').toString().trim();
      debugPrint('📋 [$_TAG] [STEP-7] attendance_out_id = "$attendanceOutId"');

      debugPrint('📋 [$_TAG] [STEP-7] ── FIELDS TO BE SENT ──────────────────');
      debugPrint('📋 [$_TAG]   emp_id             = "$empId"');
      debugPrint('📋 [$_TAG]   emp_name           = "$empName"');
      debugPrint('📋 [$_TAG]   company_code       = "$companyCode"');
      debugPrint('📋 [$_TAG]   latitude           = "${latitude.toStringAsFixed(7)}"');
      debugPrint('📋 [$_TAG]   longitude          = "${longitude.toStringAsFixed(7)}"');
      debugPrint('📋 [$_TAG]   captured_at        = "$capturedAt"');
      debugPrint('📋 [$_TAG]   created_at         = "$capturedAt"');
      debugPrint('📋 [$_TAG]   attendance_out_id  = "$attendanceOutId"');
      debugPrint('📋 [$_TAG]   image_mime_type    = "image/jpeg"');
      debugPrint('📋 [$_TAG]   selfie_image       = $filename (${imageBytes.length} bytes)');
      debugPrint('📋 [$_TAG] ── END FIELDS ────────────────────────────────────');

      // ── STEP 8: Build and send multipart request ───────────────────────────
      debugPrint('');
      debugPrint('🌐 [$_TAG] [STEP-8] Building MultipartRequest...');
      debugPrint('🌐 [$_TAG] [STEP-8] URL = ${RemoteConfigService.getSelfiePostUrl()}');

      final uri = Uri.parse(RemoteConfigService.getSelfiePostUrl());
      final request = http.MultipartRequest('POST', uri)
        ..headers['Accept'] = 'application/json'
        ..fields['emp_id']             = empId
        ..fields['emp_name']           = empName
        ..fields['company_code']       = companyCode
        ..fields['latitude']           = latitude.toStringAsFixed(7)
        ..fields['longitude']          = longitude.toStringAsFixed(7)
        ..fields['captured_at']        = capturedAt
        ..fields['at_utc']             = WfApi.atUtcNow()   // v10.6 (audit 2)
        ..fields['created_at']         = capturedAt
        ..fields['attendance_out_id']  = attendanceOutId
        ..fields['image_mime_type']    = 'image/jpeg'
        ..files.add(
          http.MultipartFile.fromBytes(
            'selfie_image',
            imageBytes,
            filename: filename,
          ),
        );

      debugPrint('🌐 [$_TAG] [STEP-8] Request built. Sending... (timeout 30s)');
      final stopwatch = Stopwatch()..start();

      final response = await WfApi.postShiftSelfie(imageBytes, request.fields);

      stopwatch.stop();

      // ── STEP 9: Log full response ─────────────────────────────────────────
      debugPrint('');
      debugPrint('📥 [$_TAG] [STEP-9] ── RESPONSE ───────────────────────────');
      debugPrint('📥 [$_TAG]   Time taken   : ${stopwatch.elapsedMilliseconds}ms');
      debugPrint('📥 [$_TAG]   Status code  : ${response.statusCode}');
      debugPrint('📥 [$_TAG]   Reason phrase: ${response.reasonPhrase}');
      debugPrint('📥 [$_TAG]   Headers      : ${response.headers}');
      debugPrint('📥 [$_TAG]   Body (raw)   : ${response.body}');
      debugPrint('📥 [$_TAG] ── END RESPONSE ─────────────────────────────────');

      if (response.statusCode >= 200 && response.statusCode < 300) {
        debugPrint('');
        debugPrint('✅ [$_TAG] [SELFIE POST] ===== SUCCESS — data posted to server =====');
        debugPrint('');
        debugPrint('══════════════════════════════════════════════════════');
        debugPrint('📤 [$_TAG] [SELFIE POST] ===== END =====');
        debugPrint('══════════════════════════════════════════════════════');
        debugPrint('');
        return true;
      } else {
        debugPrint('');
        debugPrint('❌ [$_TAG] [SELFIE POST] ===== FAILED — status ${response.statusCode} =====');
        debugPrint('❌ [$_TAG] Check: is the server reachable?');
        debugPrint('❌ [$_TAG] Check the upload field names against the API contract.');
        debugPrint('');
        debugPrint('══════════════════════════════════════════════════════');
        debugPrint('📤 [$_TAG] [SELFIE POST] ===== END =====');
        debugPrint('══════════════════════════════════════════════════════');
        debugPrint('');
        return false;
      }

    } catch (e, stack) {
      debugPrint('');
      debugPrint('💥 [$_TAG] [SELFIE POST] ===== EXCEPTION =====');
      debugPrint('💥 [$_TAG] Error type : ${e.runtimeType}');
      debugPrint('💥 [$_TAG] Error      : $e');
      debugPrint('💥 [$_TAG] Stacktrace : $stack');
      debugPrint('💥 [$_TAG] Common causes:');
      debugPrint('💥 [$_TAG]   • No internet / server unreachable → SocketException');
      debugPrint('💥 [$_TAG]   • Request took > 60s → TimeoutException');
      debugPrint('💥 [$_TAG]   • Wrong URL scheme (http vs https) → HandshakeException');
      debugPrint('💥 [$_TAG]   • Android cleartext blocked → add network_security_config.xml');
      debugPrint('');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('📤 [$_TAG] [SELFIE POST] ===== END =====');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // HELPERS
  // ══════════════════════════════════════════════════════════════════════════

  /// Parses SHIFT_GRACE_TIME to minutes.
  int _parseGraceTimeToMinutes(String raw) {
    final String trimmed = raw.trim().toUpperCase();

    final int? asInt = int.tryParse(trimmed);
    if (asInt != null) {
      debugPrint('📐 [$_TAG] Grace="$raw" → int → $asInt min');
      return asInt;
    }

    final RegExp minSuffix = RegExp(r'^(\d+)\s*M(?:IN)?$');
    final Match? minMatch  = minSuffix.firstMatch(trimmed);
    if (minMatch != null) {
      final int mins = int.tryParse(minMatch.group(1)!) ?? 0;
      debugPrint('📐 [$_TAG] Grace="$raw" → XminSuffix → $mins min');
      return mins;
    }

    final RegExp hrSuffix = RegExp(r'^(\d+(?:\.\d+)?)\s*H(?:R|OUR)?S?$');
    final Match? hrMatch  = hrSuffix.firstMatch(trimmed);
    if (hrMatch != null) {
      final double hrs  = double.tryParse(hrMatch.group(1)!) ?? 0;
      final int    mins = (hrs * 60).round();
      debugPrint('📐 [$_TAG] Grace="$raw" → XhrSuffix → $mins min');
      return mins;
    }

    if (trimmed.contains(':')) {
      final parts = trimmed.split(':');
      if (parts.length >= 2) {
        final int h     = int.tryParse(parts[0].trim()) ?? 0;
        final int m     = int.tryParse(parts[1].trim()) ?? 0;
        final int total = h * 60 + m;
        debugPrint('📐 [$_TAG] Grace="$raw" → HH:MM → $total min');
        return total;
      }
    }

    final double? asDouble = double.tryParse(trimmed);
    if (asDouble != null) {
      final int mins = (asDouble * 60).round();
      debugPrint('📐 [$_TAG] Grace="$raw" → double-hours → $mins min');
      return mins;
    }

    debugPrint('⚠️ [$_TAG] Cannot parse grace time "$raw" — defaulting to 0');
    return 0;
  }

  /// Case-insensitive field picker
  String? _pickField(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v != null) return v.toString();
    }
    return null;
  }

  // Audit 23 Oct (SA-02): stop every scheduled OS reminder and fallback timer.
  Future<void> _cancelAllReminders() async {
    for (final t in _fallbackTimers) {
      t.cancel();
    }
    _fallbackTimers.clear();
    for (int i = 1; i <= _MAX_NOTIFS; i++) {
      try {
        await _notifPlugin.cancel(_notifIdFor(i));
      } catch (_) {}
    }
  }

  Future<void> _clearSavedState(SharedPreferences prefs) async {
    await prefs.remove(_KEY_GRACE_END_MS);
    await prefs.remove(_KEY_GRACE_START_MS); // v10.10 (audit P12)
    await prefs.remove(_KEY_TOTAL_NOTIFS);
    await prefs.remove(_KEY_SENT_NOTIFS);
    await prefs.remove(_KEY_GRACE_ACTIVE);
    isButtonEnabled.value  = false;
    graceSecondsLeft.value = 0;
  }

  /// Next clock-in pe selfie done flag reset karo — taake agla shift end button show kare
  Future<void> resetSelfieDoneFlag() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_KEY_SELFIE_DONE);
    debugPrint('🔄 [$_TAG] Selfie done flag reset — ready for next shift');
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// WIDGET  — drop this anywhere in your widget tree
// ─────────────────────────────────────────────────────────────────────────────

class SelfieGraceButton extends StatelessWidget {
  const SelfieGraceButton({super.key});

  String _formatCountdown(int totalSeconds) {
    final int m = totalSeconds ~/ 60;
    final int s = totalSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final bool registered = Get.isRegistered<SelfieNotificationPolicyService>();
    debugPrint('🔲 [SelfieGraceButton] build() called — service registered=$registered');

    if (!registered) {
      debugPrint('🔲 [SelfieGraceButton] Service NOT registered → returning SizedBox.shrink()');
      debugPrint('🔲 [SelfieGraceButton] Fix: call Get.put(SelfieNotificationPolicyService()) '
          'in your bindings/main before this widget is rendered.');
      return const SizedBox.shrink();
    }

    final service = SelfieNotificationPolicyService.to;
    debugPrint('🔲 [SelfieGraceButton] Service found. '
        'isButtonEnabled=${service.isButtonEnabled.value}  '
        'isFetching=${service.isFetching.value}  '
        'graceSecondsLeft=${service.graceSecondsLeft.value}');

    return Obx(() {
      final bool enabled  = service.isButtonEnabled.value;
      final int  secs     = service.graceSecondsLeft.value;
      final bool fetching = service.isFetching.value;
      final bool taking   = service.isTakingSelfie.value;   // Phase 1 (17 Oct audit)

      debugPrint('🔲 [SelfieGraceButton] Obx rebuild → enabled=$enabled  fetching=$fetching  secs=$secs');

      if (!enabled && !fetching) {
        debugPrint('🔲 [SelfieGraceButton] Not enabled & not fetching → hidden (SizedBox.shrink)');
        return const SizedBox.shrink();
      }

      const Color activeColor   = Color(0xFF0A5F4D);
      const Color disabledColor = Color(0xFF4A5568);

      final Color btnColor   = enabled ? activeColor : disabledColor;
      final String countdown = _formatCountdown(secs);

      return AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        margin : const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
        child  : Material(
          color       : Colors.transparent,
          borderRadius: BorderRadius.circular(22),
          child       : InkWell(
            borderRadius: BorderRadius.circular(22),
            // Phase 1 (17 Oct audit): off while a selfie is being taken / uploaded
            onTap: enabled && !taking
                ? () => service.openCamera(context)
                : null,
            child: Ink(
              decoration: BoxDecoration(
                gradient: enabled
                    ? const LinearGradient(
                  colors: [Color(0xFF0B6B57), Color(0xFF0A5F4D), Color(0xFF083C32)],
                  begin  : Alignment.topLeft,
                  end    : Alignment.bottomRight,
                )
                    : null,
                color           : enabled ? null : disabledColor.withOpacity(0.1),
                borderRadius    : BorderRadius.circular(22),
                border          : Border.all(
                  color: btnColor.withOpacity(enabled ? 0.0 : 0.3),
                  width: 1,
                ),
                boxShadow: enabled
                    ? [
                  BoxShadow(
                    color      : activeColor.withOpacity(0.3),
                    blurRadius : 12,
                    offset     : const Offset(0, 4),
                  )
                ]
                    : [],
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width      : 40,
                      height     : 40,
                      decoration : BoxDecoration(
                        color        : (enabled ? Colors.white : btnColor).withOpacity(0.15),
                        borderRadius : BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.camera_alt_rounded,
                        color : enabled ? Colors.white : btnColor,
                        size  : 20,
                      ),
                    ),
                    const SizedBox(width: 14),

                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize      : MainAxisSize.min,
                        children          : [
                          Text(
                            'Attendance Selfie',
                            style: TextStyle(
                              fontSize  : 14,
                              fontWeight: FontWeight.w700,
                              color     : enabled ? Colors.white : btnColor,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            enabled
                                ? 'Grace window: $countdown remaining — tap to capture'
                                : fetching
                                ? 'Fetching policy...'
                                : 'Grace period not active',
                            style: TextStyle(
                              fontSize  : 11,
                              fontWeight: FontWeight.w400,
                              color     : (enabled ? Colors.white : btnColor)
                                  .withOpacity(0.75),
                            ),
                          ),
                        ],
                      ),
                    ),

                    if (fetching)
                      SizedBox(
                        width : 18,
                        height: 18,
                        child : CircularProgressIndicator(
                          strokeWidth: 2,
                          color: enabled ? Colors.white : btnColor,
                        ),
                      )
                    else if (enabled)
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: Colors.white,
                        size : 20,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}