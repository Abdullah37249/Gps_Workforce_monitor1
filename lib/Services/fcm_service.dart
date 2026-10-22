import 'dart:io';
import 'wf_api.dart';
import 'wf_auth.dart';
import 'wf_push.dart';
import 'wf_network.dart';
import 'wf_isolate_init.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../ui/notification_tap.dart';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/util.dart' as util;
import '../Models/LoginModels/login_models.dart';
import '../Repositories/LoginRepositories/login_repository.dart';
import '../ViewModels/login_view_model.dart';
import '../constants.dart';
import 'wf_server.dart';

// ── Backend endpoints (FCM only — separate from Remote Config managed URLs) ──
const String kFcmTokenPostUrl =
    '${WfServer.mobile}/push-token';
const String kFcmTokenPutUrl =
    '${WfServer.mobile}/push-token';

// ── SharedPreferences keys owned by this service ──
const String prefFcmRegisteredToken = 'fcm_registered_token'; // last token accepted by backend
const String prefFcmRegisteredFor   = 'fcm_registered_for';   // "userId|empId|company" it was registered for
const String prefFcmPendingPut      = 'fcm_pending_put';      // PUT failed → retry later
const String prefFcmPendingRefresh  = 'fcm_pending_refresh';  // bg message arrived → refresh on resume
const String prefFcmLastMessageAt   = 'fcm_last_message_at';

/// Message `type` values that mean "your backend data changed — re-fetch".
const Set<String> kFcmRefreshTypes = {
  'EMPLOYEE_DATA_UPDATED',
  'EMPLOYEE_UPDATED',
  'SHIFT_UPDATED',
  'ATTENDANCE_UPDATED',
  'POLICY_UPDATED',
  'DATA_UPDATED',
};

// ═══════════════════════════════════════════════════════════════════════════
// BACKGROUND ISOLATE HANDLER (must be top-level + vm:entry-point)
// Runs when a data message arrives while the app is in background/terminated.
// No GetX / UI here. We only persist a flag so the main isolate refreshes on
// resume. Registered ONCE in main.dart via
// FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler).
// ═══════════════════════════════════════════════════════════════════════════
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  wfIsolateInit();   // owner (19 Oct, MASVS): own isolate — no release logs, pinned server
  try {
    // Separate isolate → Firebase must be initialised here (idempotent).
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
    final data = message.data;
    debugPrint('📨 [FCM-BG] keys=${data.keys.join(',')}');   // owner (19 Oct, MASVS): never the payload
    // Work-Force push (17 Oct contract): commands run now, with no screen; NOTIFY is shown
    try {
      await WfIds.load();
      await WfNetwork.load();
      // 22 Oct (iPhone): an alert push in the background was shown by iOS itself
      final d = Map<String, dynamic>.from(data);
      if (Platform.isIOS && message.notification != null) d['_wf_system_shown'] = '1';
      if (await WfPush.handle(d, background: true)) return;
    } catch (e) {
      debugPrint('⚠️ [FCM-BG] Work-Force push: $e');
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    if (!_isRefreshSignal(data)) return;
    if (!_messageBelongsToStoredUser(prefs, data)) {
      debugPrint('🚫 [FCM-BG] Signal is for another user — ignored');
      return;
    }

    await prefs.setBool(prefFcmPendingRefresh, true);
    await prefs.setString(prefFcmLastMessageAt, DateTime.now().toIso8601String());
    debugPrint('💾 [FCM-BG] pending refresh flag set — will sync on resume');
  } catch (e, st) {
    debugPrint('❌ [FCM-BG] handler error: $e\n$st');
  }
}

bool _isRefreshSignal(Map<String, dynamic> data) {
  final type = (data['type'] ?? data['TYPE'] ?? '').toString().trim().toUpperCase();
  return kFcmRefreshTypes.contains(type);
}

/// Identity check using ONLY locally stored (authenticated) identity.
/// The message may carry `user_id` (login id) and/or `emp_id` and/or
/// `company_code`. Whatever it carries must match; a message carrying
/// nothing identifying is rejected (never blindly trust the push).
bool _messageBelongsToStoredUser(SharedPreferences prefs, Map<String, dynamic> data) {
  final bool isAuth = prefs.getBool(prefIsAuthenticated) ?? false;
  if (!isAuth) return false;

  final String localUserId  = (prefs.getString(prefUserId) ?? '').trim();
  final String localEmpId   = (prefs.get('emp_id')?.toString() ?? '').trim();
  final String localCompany = (prefs.getString(prefCompanyCode) ?? '').trim().toUpperCase();

  final String msgUserId  = (data['user_id'] ?? data['USER_ID'] ?? '').toString().trim();
  final String msgEmpId   = (data['emp_id'] ?? data['EMP_ID'] ?? '').toString().trim();
  final String msgCompany = (data['company_code'] ?? data['COMPANY_CODE'] ?? '')
      .toString().trim().toUpperCase();

  if (msgUserId.isEmpty && msgEmpId.isEmpty) return false;

  // user_id in the message may be either the login id or the numeric emp id.
  if (msgUserId.isNotEmpty &&
      msgUserId != localUserId &&
      msgUserId != localEmpId) {
    return false;
  }
  if (msgEmpId.isNotEmpty && msgEmpId != localEmpId && msgEmpId != localUserId) {
    return false;
  }
  if (msgCompany.isNotEmpty && localCompany.isNotEmpty && msgCompany != localCompany) {
    return false;
  }
  return true;
}

// ═══════════════════════════════════════════════════════════════════════════
// Event pushed to listeners (TimerCard, ProfileSection …) after a refresh.
// ═══════════════════════════════════════════════════════════════════════════
class FcmRefreshEvent {
  final DateTime at;
  final String reason;
  final String oldEndTime;
  final String newEndTime;
  final String oldEntryTime;
  final String newEntryTime;
  final LoginModels? user;

  const FcmRefreshEvent({
    required this.at,
    required this.reason,
    required this.oldEndTime,
    required this.newEndTime,
    required this.oldEntryTime,
    required this.newEntryTime,
    this.user,
  });

  bool get endTimeChanged   => newEndTime.isNotEmpty && newEndTime != oldEndTime;
  bool get entryTimeChanged => newEntryTime.isNotEmpty && newEntryTime != oldEntryTime;
}

// ═══════════════════════════════════════════════════════════════════════════
// SERVICE
// ═══════════════════════════════════════════════════════════════════════════
class FcmService extends GetxService with WidgetsBindingObserver {
  static FcmService get instance => Get.find<FcmService>();
  static bool get isRegistered => Get.isRegistered<FcmService>();

  // A32 16 Oct: read on first use, never when the service is made — Firebase can still be
  // starting (slow phone); reading it here threw core/no-app and left the app on its start screen
  FirebaseMessaging get _messaging => FirebaseMessaging.instance;

  /// Latest completed refresh — UI layers react with `ever(...)`.
  final Rx<FcmRefreshEvent?> lastRefresh = Rx<FcmRefreshEvent?>(null);

  /// Increments on every successful refresh (cheap trigger for widgets).
  final RxInt refreshTick = 0.obs;

  /// True while a GET refresh is running.
  final RxBool isRefreshing = false.obs;

  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onOpenedSub;

  bool _listenersInstalled = false;

  // Debounce / lock / queue for refresh requests.
  Timer? _debounce;
  bool _refreshRunning = false;
  bool _refreshQueued  = false;
  int  _retryCount     = 0;
  Timer? _retryTimer;
  static const Duration _debounceWindow = Duration(milliseconds: 800);
  static const int _maxRetries = 3;

  // ─────────────────────────────────────────────────────────────────────────
  // LIFECYCLE
  // ─────────────────────────────────────────────────────────────────────────

  /// Called once from main() after Firebase.initializeApp() and after the
  /// GetX dependencies are registered. Safe to call again — idempotent.
  Future<void> init() async {
    if (_listenersInstalled) return;
    _listenersInstalled = true;

    WidgetsBinding.instance.addObserver(this);
    WfPush.onTap = openFromNotificationPayload;   // push audit (20 Oct): NOTIFY shown on screen keeps the tap

    // push audit (20 Oct): app started by tapping a local notification (NOTIFY shown while the
    // app was closed) — open its screen once the first screen is up. Only that launch counts.
    unawaited(_openLaunchNotification());

    try {
      // Android 13+ notification permission (data-only messages still arrive
      // without it, but this keeps notification-type messages working too).
      await _messaging.requestPermission(alert: true, badge: true, sound: true);
    } catch (e) {
      debugPrint('⚠️ [FCM] requestPermission: $e');
    }

    // ── Token refresh → PUT ──
    _tokenRefreshSub = _messaging.onTokenRefresh.listen(
          (token) => unawaited(_onTokenRefreshed(token)),
      onError: (e) => debugPrint('⚠️ [FCM] onTokenRefresh error: $e'),
    );

    // ── Foreground data message → immediate refresh ──
    _onMessageSub = FirebaseMessaging.onMessage.listen(
          (m) => unawaited(handleMessage(m, source: 'foreground')),
      onError: (e) => debugPrint('⚠️ [FCM] onMessage error: $e'),
    );

    // ── App opened from a notification (background → foreground) ──
    _onOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen(
          (m) => unawaited(handleMessage(m, source: 'opened')),
      onError: (e) => debugPrint('⚠️ [FCM] onMessageOpenedApp error: $e'),
    );

    // ── App launched from terminated state by tapping a notification ──
    try {
      final initial = await _messaging.getInitialMessage();
      if (initial != null) {
        unawaited(handleMessage(initial, source: 'terminated'));
      }
    } catch (e) {
      debugPrint('⚠️ [FCM] getInitialMessage: $e');
    }

    debugPrint('✅ [FCM] listeners installed');

    // Session restored at cold start? Make sure token + data are current.
    await onAppStart();
  }

  Future<void> _openLaunchNotification() async {
    try {
      final d = await FlutterLocalNotificationsPlugin().getNotificationAppLaunchDetails();
      final payload = d?.notificationResponse?.payload;
      if (!(d?.didNotificationLaunchApp ?? false) || notificationRoute(payload) == null) return;
      if (!await _isLoggedIn()) return;
      await Future<void>.delayed(const Duration(seconds: 2));   // the home screen is shown first
      await openFromNotificationPayload(payload);
    } catch (e) {
      debugPrint('⚠️ [FCM] launch notification: $e');
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _tokenRefreshSub?.cancel();
    _onMessageSub?.cancel();
    _onOpenedSub?.cancel();
    _debounce?.cancel();
    _retryTimer?.cancel();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_onResumed());
    }
  }

  /// Cold start with a restored session: sync token if it changed while the
  /// app was dead, retry a failed PUT, and drain any background signal.
  Future<void> onAppStart() async {
    if (!await _isLoggedIn()) return;
    await syncTokenIfChanged();
    await _drainPendingBackgroundRefresh();
  }

  Future<void> _onResumed() async {
    if (!await _isLoggedIn()) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getBool(prefFcmPendingPut) ?? false) {
      await syncTokenIfChanged(force: true);
    }
    await _drainPendingBackgroundRefresh();
  }

  Future<void> _drainPendingBackgroundRefresh() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getBool(prefFcmPendingRefresh) ?? false) {
      await prefs.setBool(prefFcmPendingRefresh, false);
      debugPrint('📨 [FCM] pending background signal found → refreshing');
      requestRefresh(reason: 'background-signal');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // IDENTITY (always from the existing authenticated session — never from push)
  // ─────────────────────────────────────────────────────────────────────────

  Future<bool> _isLoggedIn() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(prefIsAuthenticated) ?? false;
  }

  /// Returns {USER_ID, EMP_ID, EMP_NAME, COMPANY_CODE} from the existing
  /// login/GET-2 data (LoginViewModel.currentUser + SharedPreferences).
  Future<Map<String, dynamic>?> _currentIdentity() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(prefIsAuthenticated) ?? false)) return null;

    LoginModels? user;
    if (Get.isRegistered<LoginViewModel>()) {
      user = Get.find<LoginViewModel>().currentUser.value;
    }

    final String userId = (prefs.getString(prefUserId) ?? '').trim();
    final int? empId = user?.emp_id ?? prefs.getInt('emp_id');
    final String empName = (user?.emp_name ?? prefs.getString(prefUserName) ?? '').trim();
    final String company = (user?.company_code ??
        prefs.getString(prefCompanyCode) ??
        '')
        .trim();

    // v10.5 (audit 9): signed in = a token; the old numeric id may be 0 on the new server
    if (userId.isEmpty || company.isEmpty || await WfAuth.token() == null) {
      debugPrint('⚠️ [FCM] incomplete identity userId="$userId" empId=$empId company="$company"');
      return null;
    }
    return {
      'USER_ID': userId,
      'EMP_ID': empId,
      'EMP_NAME': empName,
      'COMPANY_CODE': company,
    };
  }

  String _identityKey(Map<String, dynamic> id) =>
      '${id['USER_ID']}|${id['EMP_ID']}|${id['COMPANY_CODE']}';

  // ─────────────────────────────────────────────────────────────────────────
  // 1. TOKEN REGISTRATION (POST) — called right after successful login
  // ─────────────────────────────────────────────────────────────────────────

  /// Fire-and-forget from LoginViewModel.login(). Never throws, never blocks
  /// login.
  Future<void> registerTokenAfterLogin() async {
    try {
      final id = await _currentIdentity();
      if (id == null) return;

      final token = await _messaging.getToken();
      if (token == null || token.isEmpty) {
        debugPrint('⚠️ [FCM] getToken() returned null — registration skipped');
        return;
      }

      final ok = await _post(id, token);
      final prefs = await SharedPreferences.getInstance();
      if (ok) {
        await prefs.setString(prefFcmRegisteredToken, token);
        await prefs.setString(prefFcmRegisteredFor, _identityKey(id));
        await prefs.setBool(prefFcmPendingPut, false);
        debugPrint('✅ [FCM] token registered (POST) for emp=${id['EMP_ID']}');
      } else {
        // Backend may already have a row (re-login on same device) — try PUT.
        final okPut = await _put(id, token);
        if (okPut) {
          await prefs.setString(prefFcmRegisteredToken, token);
          await prefs.setString(prefFcmRegisteredFor, _identityKey(id));
          await prefs.setBool(prefFcmPendingPut, false);
          debugPrint('✅ [FCM] token updated (PUT fallback) for emp=${id['EMP_ID']}');
        } else {
          await prefs.setBool(prefFcmPendingPut, true);
          debugPrint('❌ [FCM] token registration failed — will retry on resume');
        }
      }
    } catch (e, st) {
      debugPrint('❌ [FCM] registerTokenAfterLogin: $e\n$st');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // 2. TOKEN REFRESH (PUT)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _onTokenRefreshed(String newToken) async {
    debugPrint('🔄 [FCM] onTokenRefresh fired');
    if (!await _isLoggedIn()) {
      debugPrint('ℹ️ [FCM] not logged in — token will be registered at next login');
      return;
    }
    await _updateTokenOnBackend(newToken);
  }

  /// Compares the live token with the last one the backend accepted for the
  /// current identity. Sends PUT only when they differ (or [force]).
  Future<void> syncTokenIfChanged({bool force = false}) async {
    try {
      final id = await _currentIdentity();
      if (id == null) return;
      final prefs = await SharedPreferences.getInstance();
      final token = await _messaging.getToken();
      if (token == null || token.isEmpty) return;

      final registered   = prefs.getString(prefFcmRegisteredToken) ?? '';
      final registeredFor = prefs.getString(prefFcmRegisteredFor) ?? '';
      final sameIdentity = registeredFor == _identityKey(id);

      if (!force && sameIdentity && registered == token) return;

      if (!sameIdentity || registered.isEmpty) {
        // Never registered for this identity on this install → POST first.
        await registerTokenAfterLogin();
        return;
      }
      await _updateTokenOnBackend(token);
    } catch (e) {
      debugPrint('⚠️ [FCM] syncTokenIfChanged: $e');
    }
  }

  Future<void> _updateTokenOnBackend(String token) async {
    try {
      final id = await _currentIdentity();
      if (id == null) return;
      final prefs = await SharedPreferences.getInstance();
      final ok = await _put(id, token);
      if (ok) {
        await prefs.setString(prefFcmRegisteredToken, token);
        await prefs.setString(prefFcmRegisteredFor, _identityKey(id));
        await prefs.setBool(prefFcmPendingPut, false);
        debugPrint('✅ [FCM] token updated (PUT) for emp=${id['EMP_ID']}');
      } else {
        await prefs.setBool(prefFcmPendingPut, true);
        debugPrint('❌ [FCM] PUT failed — flagged for retry');
      }
    } catch (e) {
      debugPrint('❌ [FCM] _updateTokenOnBackend: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // HTTP
  // ─────────────────────────────────────────────────────────────────────────

  Map<String, dynamic> _body(Map<String, dynamic> id, String token) => {
    'USER_ID': id['USER_ID'],
    'EMP_ID': id['EMP_ID'],
    'EMP_NAME': id['EMP_NAME'],
    'COMPANY_CODE': id['COMPANY_CODE'],
    'FCM_TOKEN': token,
  };

  Future<bool> _post(Map<String, dynamic> id, String token) async {
    try {
      final res = await WfApi.pushToken(Uri.parse(kFcmTokenPostUrl),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(_body(id, token)))
          .timeout(const Duration(seconds: 20));
      debugPrint('📤 [FCM] POST ${res.statusCode}: ${_short(res.body)}');
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      debugPrint('❌ [FCM] POST error: $e');
      return false;
    }
  }

  Future<bool> _put(Map<String, dynamic> id, String token) async {
    try {
      final res = await WfApi.pushToken(Uri.parse(kFcmTokenPutUrl),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(_body(id, token)))
          .timeout(const Duration(seconds: 20));
      debugPrint('📤 [FCM] PUT ${res.statusCode}: ${_short(res.body)}');
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      debugPrint('❌ [FCM] PUT error: $e');
      return false;
    }
  }

  String _short(String s) => s.length > 200 ? '${s.substring(0, 200)}…' : s;

  // ─────────────────────────────────────────────────────────────────────────
  // 3. MESSAGE HANDLING (main isolate)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> handleMessage(RemoteMessage message, {required String source}) async {
    try {
      final data = message.data;

      // Work-Force push (17 Oct contract, data.v = "1"): commands + NOTIFY
      if (await WfPush.handle(Map<String, dynamic>.from(data), background: false)) return;
      debugPrint('📨 [FCM-$source] keys=${data.keys.join(',')}');   // owner (19 Oct, MASVS): never the payload

      if (!_isRefreshSignal(data)) {
        debugPrint('ℹ️ [FCM] not a refresh signal — ignored');
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!_messageBelongsToStoredUser(prefs, data)) {
        debugPrint('🚫 [FCM] signal is for another user — ignored');
        return;
      }
      await prefs.setString(prefFcmLastMessageAt, DateTime.now().toIso8601String());

      requestRefresh(reason: 'fcm-$source');
    } catch (e, st) {
      debugPrint('❌ [FCM] handleMessage: $e\n$st');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // 4. REAL-TIME DATA REFRESH — debounced, locked, queued, retried
  // ─────────────────────────────────────────────────────────────────────────

  /// Public entry point. Multiple calls inside [_debounceWindow] collapse into
  /// one GET. A call arriving while a GET is running is queued and executed
  /// exactly once after the current one finishes.
  void requestRefresh({String reason = 'manual'}) {
    _retryCount = 0;
    _retryTimer?.cancel();
    _debounce?.cancel();
    _debounce = Timer(_debounceWindow, () => unawaited(_runRefresh(reason)));
  }

  Future<void> _runRefresh(String reason) async {
    if (_refreshRunning) {
      _refreshQueued = true;
      debugPrint('⏳ [FCM] refresh already running — queued ($reason)');
      return;
    }
    _refreshRunning = true;
    isRefreshing.value = true;
    try {
      final ok = await _performRefresh(reason);
      if (!ok) _scheduleRetry(reason);
    } finally {
      _refreshRunning = false;
      isRefreshing.value = false;
      if (_refreshQueued) {
        _refreshQueued = false;
        unawaited(_runRefresh('$reason+queued'));
      }
    }
  }

  void _scheduleRetry(String reason) {
    if (_retryCount >= _maxRetries) {
      debugPrint('⚠️ [FCM] refresh gave up after $_maxRetries retries');
      return;
    }
    _retryCount++;
    final delay = Duration(seconds: 15 * _retryCount);
    debugPrint('🔁 [FCM] refresh retry #$_retryCount in ${delay.inSeconds}s');
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () => unawaited(_runRefresh('$reason-retry$_retryCount')));
  }

  /// Calls the EXISTING GET APIs through LoginRepository and pushes the
  /// result to GetX. Returns false when the primary employee GET failed so
  /// the caller can retry. Existing valid local data is never overwritten
  /// with null/empty values (LoginRepository already guards every field).
  Future<bool> _performRefresh(String reason) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    if (!(prefs.getBool(prefIsAuthenticated) ?? false)) {
      debugPrint('ℹ️ [FCM] not logged in — refresh skipped');
      return true;
    }
    if (!Get.isRegistered<LoginRepository>()) return false;
    final repo = Get.find<LoginRepository>();

    final String userId  = (prefs.getString(prefUserId) ?? '').trim();
    final String empIdStr = (prefs.get('emp_id')?.toString() ?? '').trim();
    final String company = (prefs.getString(prefCompanyCode) ?? '').trim();
    if (userId.isEmpty || company.isEmpty) return false;

    // Snapshot BEFORE so we can detect what changed (same trick TimerCard uses).
    final oldEndTime   = prefs.getString(LoginRepository.prefCachedEndTime)   ?? '';
    final oldEntryTime = prefs.getString(LoginRepository.prefCachedEntryTime) ?? '';

    debugPrint('📡 [FCM] refresh start ($reason) emp=$empIdStr');

    // (a) Employee master (login/GET-2): end_time, over_time, shift, entry_time,
    //     allow_check_in_before_shift, image_url, dep_id … → SharedPreferences.
    //     The repository matches on emp_id; fall back to login id.
    LoginModels? user = await repo.refreshEmployeeDataIfOnline(
        empIdStr.isNotEmpty ? empIdStr : userId, company);
    user ??= await repo.refreshEmployeeDataIfOnline(userId, company);
    if (user == null) {
      debugPrint('⚠️ [FCM] employee GET failed — local data kept as-is');
      return false;
    }

    // (b) Day-wise shift schedule + GPS interval + server-side logout check —
    //     all existing repository methods, all safe when offline.
    await Future.wait<void>([
      repo.refreshShiftSchedule(userId, company).catchError((_) {}),
      repo.refreshGpsIntervalForCurrentUser().then((_) {}).catchError((_) {}),
      repo.checkServerLogout(userId, company).catchError((_) {}),
    ]);

    // (c) Fields the login flow stores under other keys (name/job/geofence/
    //     timekeeper) — same guards: never write empty over existing.
    if ((user.emp_name ?? '').isNotEmpty) {
      await prefs.setString(prefUserName, user.emp_name!);
    }
    if ((user.job ?? '').isNotEmpty) {
      await prefs.setString(prefUserDesignation, user.job!);
    }
    if (user.geo_fencing != null) {
      await prefs.setString('geoFencing', user.geo_fencing!);
    }
    if (user.timekeeper != null) {
      final raw = user.timekeeper!.trim().toLowerCase();
      final tk  = raw == 'yes' || raw == '1' || raw == 'true';
      debugPrint('⏱️ [TIMEKEEPER] old employee field ignored: $tk (v8.1: /config only)');
    }

    // (d) GetX: replace currentUser with the fresh model (keeps password/
    //     device_token from the previous model if the API omitted them).
    if (Get.isRegistered<LoginViewModel>()) {
      final vm  = Get.find<LoginViewModel>();
      final old = vm.currentUser.value;
      user.portal_password ??= old?.portal_password;
      user.device_token    ??= old?.device_token;
      vm.currentUser.value = user;
    }

    // (e) Global util vars used by ProfileSection etc.
    await util.loadEmployeeData();

    final newEndTime   = prefs.getString(LoginRepository.prefCachedEndTime)   ?? '';
    final newEntryTime = prefs.getString(LoginRepository.prefCachedEntryTime) ?? '';

    final event = FcmRefreshEvent(
      at: DateTime.now(),
      reason: reason,
      oldEndTime: oldEndTime,
      newEndTime: newEndTime,
      oldEntryTime: oldEntryTime,
      newEntryTime: newEntryTime,
      user: user,
    );
    lastRefresh.value = event;
    refreshTick.value++;

    debugPrint('✅ [FCM] refresh done — end_time "$oldEndTime"→"$newEndTime"'
        '${event.endTimeChanged ? " (CHANGED)" : ""}');
    return true;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // LOGOUT — nothing is deleted on the backend (existing design keeps the
  // row; IS_ACTIVE is managed server-side). We only clear local bookkeeping so
  // the next login POSTs a fresh registration.
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> onLogout() async {
    _debounce?.cancel();
    _retryTimer?.cancel();
    _refreshQueued = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(prefFcmRegisteredToken);
      await prefs.remove(prefFcmRegisteredFor);
      await prefs.remove(prefFcmPendingPut);
      await prefs.remove(prefFcmPendingRefresh);
    } catch (_) {}
  }
}
