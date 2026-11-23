import 'package:GPS_Workforce_Monitor/ui/secure_screen.dart';
import 'package:GPS_Workforce_Monitor/ui/wf_keyboard_dismiss.dart';
import 'dart:ui' show DartPluginRegistrant;
import 'Services/wf_consent.dart';
import 'Services/wf_usage.dart';
// owner (28 Oct) forced update: the App Store on the iPhone, Google Play on Android. Both files
// have a WfUpdateGate, so each is used through its own prefix.
import 'Services/wf_store_update.dart' as store_update;
import 'Services/wf_read_cache.dart';
import 'Services/wf_play_update.dart' as play_update;
import 'Services/wf_wipe.dart';
import 'Services/wf_server_switch.dart';
import 'Services/wf_app_session.dart';
import 'Services/wf_native_clockout.dart';
import 'Services/wf_isolate_init.dart';
import 'package:flutter/services.dart';
import 'AppColors.dart';


//fcm


import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'app_bindings.dart';
import 'Services/wf_outbox.dart';
import 'Services/wf_open_temp.dart';
import 'Services/wf_legacy_report.dart';
import 'Services/wf_background_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'Database/db_helper.dart';
import 'Screens/PermissionScreens/permission_flow.dart';
import 'Screens/code_screen.dart';
import 'Screens/home_screen.dart';
import 'Screens/login_screen.dart';
import 'Tracker/Fake_gps_log.dart';
import 'ViewModels/login_view_model.dart';
import 'ViewModels/location_tracker_bulk_viewmodel.dart';
import 'Services/wf_auth.dart';
import 'Services/wf_network.dart';
import 'Services/wf_identity.dart';
import 'Models/LoginModels/login_models.dart';
import 'Services/power_off_service.dart';
import 'Services/exit_reason_service.dart';
import 'Services/wf_action.dart';
import 'Services/wf_perf.dart';
import 'Services/battery_sync.dart';
import 'Services/crash_log_service.dart';
import 'Services/wf_error_reporter.dart';
import 'Services/device_info_service.dart'; // ✅ NEW
import 'Services/fcm_service.dart';          // ✅ FCM token + real-time sync
import 'Services/attendance_sync_service.dart'; // ✅ daily server verification
import 'Services/session_beacon_service.dart';   // ✅ shift beacon / recovery
import 'constants.dart';
import 'Services/wf_api.dart';

import 'Services/app_usage_service.dart';
import 'Services/theme_controller.dart';
// ✅ FIX: void main (not async) + runZonedGuarded wraps everything
// — solves "Zone mismatch" warning from Flutter bindings
/// Phase D (28 Oct): this start moved the phone to another server (server_switch).
bool _serverSwitched = false;

void main() {
  // v10.5 (audit 10) + owner (19 Oct, MASVS): no release logs + the server certificate pin
  wfIsolateInit();   // + owner (19 Oct, errors): the reporter's error hooks, before Firebase
  // owner (19 Oct, errors): release / profile never show the red / grey error box; debug keeps it
  WfErrorReporter.installErrorWidget();
  WfErrorReporter.routeOf = () => Get.currentRoute;
  runZonedGuarded(() async {

    bootClock.start();   // Run 1 (G12)
    WfPerfObserver.mainClock = () => bootClock.elapsedMilliseconds;   // build 83 (§36): cold start: every start-up step is logged with its time since launch
    WidgetsFlutterBinding.ensureInitialized();
    WfAppSession.markLaunch();   // v10.10: "Time on app" counts from the launch, splash included
    WfReadCache.routeNow = () => Get.currentRoute;   // 30 Oct: "Last updated" per screen
    // Run 1 (#12): the first frame is drawn NOW (a plain screen in the launch-screen colour).
    // Before, Android's launch screen stayed up until every start-up step below had finished —
    // one step that never returned (secure storage, the database, Firebase) left a signed-in
    // Tecno on the splash. Each step now also has a deadline (_bootStep).
    runApp(const _BootScreen());
    _bootMark('boot screen');
    // Run 1 (G12): the slow steps start together and are awaited only where they are needed —
    // Firebase (≤ 6 s), the sign-in token (secure storage, 0.6–0.9 s) and the theme ran one after
    // the other before. Firebase is needed by the app bindings (FcmService), so it is awaited just
    // before them; the theme just before Home is drawn.
    final Future<FirebaseApp> firebaseInit = Firebase.initializeApp();
    unawaited(firebaseInit.then((_) {}, onError: (_) {}));   // a failure is handled where it is awaited
    // v10.10: the sign-in token is read from secure storage ONCE, started here so it runs while
    // Firebase and the settings load (each read takes 0.6–0.9 s; start-up used to read it twice, in turn)
    final Future<String?> startToken = WfAuth.bootToken();
    final Future<void> themeInit = ThemeController.instance.init() // Settings › Appearance (dark mode, text size)
        .catchError((Object e) => debugPrint('⚠️ [BOOT] theme: $e'));
    // Portrait only: the screens and pop-ups are designed for a phone held upright
    // (landscape squeezed dialogs such as "Before you start"). Not awaited (run 1, G12).
    unawaited(_bootStep('orientation', () => SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown])));
    AppUsage.instance.start(); // "App usage today" card: screen-time measurement

    // v10.5: no Firebase Remote Config (every setting comes from our server's /config)

    // Run 1 (G12): the pending shutdown time is saved after Home is drawn (below); it only
    // writes a power-off row, which is sent after runApp anyway.

    debugPrint("Initializing SharedPreferences main...");
    final prefs = await SharedPreferences.getInstance();
    await _bootStep('prefs reload', prefs.reload);
    SecureScreen.load(prefs);   // owner 18 Nov: company "Allow screenshots in app"

    // ✅ FRESH INSTALL DETECTION - MOVED BEFORE PowerOffService
    // Fresh install = flag missing AND nothing else in prefs. If the flag is
    // missing but real data exists (company code / install id / a session),
    // this is NOT a fresh install — just set the flag and keep everything.
    final isAppInstalled = prefs.getBool('app_installed_flag') ?? false;
    final bool hasRealData = (prefs.getString(prefCompanyCode) ?? '').isNotEmpty ||
        (prefs.getString('install_id') ?? '').isNotEmpty ||
        (prefs.getBool(prefIsAuthenticated) ?? false);
    if (!isAppInstalled && !hasRealData) {
      await prefs.clear();                              // Wipe stale session
      await prefs.setBool('app_installed_flag', true);  // Mark as installed
      debugPrint('🆕 Fresh install detected — session cleared');
    } else if (!isAppInstalled) {
      await prefs.setBool('app_installed_flag', true);
      debugPrint('ℹ️ app_installed_flag missing but data exists — flag restored, nothing cleared');
    }
    // ✅ END

    // Owner (17 Oct, dev / prod split): data of another server is forgotten here, before any
    // request (nothing is sent to the new server); then this phone belongs to WfServer.host
    if (await WfServerSwitch.blocked()) {
      await _bootStep('new server wipe', WfWipe.forNewServer, max: const Duration(seconds: 20));
      _serverSwitched = true;   // Phase D: counted once the usage switch is read
    }
    await WfServerSwitch.settle();

    // v10.10 (audit M12): the pending power-off post moved after runApp (unawaited) — it can wait
    // ~15 s on the network. The old note "must be BEFORE prefs.clear()" was wrong: the fresh-install
    // clear runs above, so ordering with it is unchanged.

    // Restore company code on app start
    Future<void> backfill = Future<void>.value();
    final savedCompanyCode = prefs.getString(prefCompanyCode);
    if (savedCompanyCode != null && savedCompanyCode.isNotEmpty) {
      DBHelper.setCompanyCode(savedCompanyCode);
      debugPrint('🏢 Restored company code: $savedCompanyCode');
      // Rows saved before the code was restored have company_code = NULL and
      // would never be picked up by the company-filtered sync queries.
      // Run 1 (G12): no longer holds Home; the cold-start point drain below waits for it.
      backfill = _bootStep('company-code backfill', () => DBHelper().backfillCompanyCode(savedCompanyCode), max: const Duration(seconds: 20));
    }
    // Phase 0 (audit C1): location records an old build's native service left on disk move into
    // the encrypted queue (before, native code wrote them with plain SQLite and Android deleted the
    // database). Not awaited: start-up never waits for it.
    unawaited(backfill.then((_) => DBHelper().importLegacyNativePoints()).then((_) {}, onError: (Object e) {
      debugPrint('⚠️ [BOOT] old native points: $e');
    }));

    // ✅ FRESH INSTALL DETECTION
    // final isAppInstalled = prefs.getBool('app_installed_flag') ?? false;
    // ✅ END

    // Register dependencies
    // v9.3: all permanent registrations in app_bindings.dart (also re-run after a sign-out wipe)
    // Run 1 (G12): these read saved settings only; they run together
    await Future.wait([
      _bootStep('network settings', WfNetwork.load),   // v10.3 (D-101): the last network settings, also offline
      _bootStep('id formats', WfIdentity.load),  // v10.4 (§23.1): ID / phone formats, also offline
      _bootStep('ref v2', WfApi.loadRefV2),  // v10.5: clock-in refs unique per record from now on
    ]);
    // v10.5: the old on-phone geofence-exit queue is gone (the server judges exits); its
    // leftover would count as "not sent" for ever
    await prefs.remove('geofence_failed_posts_queue');
    await prefs.remove('beacon_queue_v1');   // v10.5: the old punch-beacon queue (no-op on our server)
    await _bootStep('ids', WfIds.load);   // v9.5: employee identity for local ids / client refs, before anything records
    // ✅ Firebase before the bindings: FcmService reads FirebaseMessaging.instance when it is made
    await _bootStep('Firebase', () => firebaseInit, max: const Duration(seconds: 6));
    if (Firebase.apps.isNotEmpty) {
      debugPrint("🔥 Firebase initialized");
      _installFirebaseHooks();
    } else {
      // Run 1 (#12): late Firebase — start-up goes on; the hooks follow when it is ready
      unawaited(firebaseInit.then((_) => _installFirebaseHooks(), onError: (e) => debugPrint('⚠️ Firebase init: $e')));
    }
    final loginVM = registerAppBindings();
    _bootMark('app bindings');
    // v9.4 (D-94): records kept at earlier sign-outs are sent whenever there is internet —
    // also on the company-code screen, before anyone signs in
    WfOutbox.startSender();
    unawaited(WfOpenTemp.clearAll());
    // 23 Oct (v1.14.0): the old app's records report, once they are all sent (after the first sync)
    unawaited(Future.delayed(const Duration(seconds: 90), WfLegacyReport.maybeSend));   // Audit 23 Oct (F4-04): documents opened last time are not left decrypted
    // v10.2 (§21.2): points left on the phone (offline, app killed, reboot) are sent at app start
    // and whenever connectivity returns, signed in or not clocked in
    final boot = await _bootToken(startToken);
    _bootMark('sign-in token');
    final bool hasToken = boot.token != null;

    // Restore user session if exists
    // v10.5 (audit 8): signed in = the flag AND a token in secure storage. A flag without a token
    // (token removed by a 401 / consent refusal / storage cleared) opens the sign-in screens.
    // Run 1 (#12): unless secure storage did not answer in time — then the flag is trusted.
    final bool signedInFlag = prefs.getBool(prefIsAuthenticated) ?? false;
    bool isAuthenticated = bootSignedIn(flag: signedInFlag, hasToken: hasToken, tokenKnown: boot.known);
    if (!isAuthenticated && signedInFlag) await prefs.setBool(prefIsAuthenticated, false);
    if (isAuthenticated) {
      loginVM.currentUser.value = LoginModels(
        emp_id: prefs.getInt('emp_id'),
        emp_name: prefs.getString(prefUserName),
        job: prefs.getString(prefUserDesignation),
      );

      // ✅ START BATTERY WATCHER - User is logged in
      _startBatteryWatcher(prefs);

      // ✅ NEW: Sync device storage info (7-day interval, online only)
      unawaited(DeviceInfoService.syncDeviceInfoIfNeeded());
    }

    // ✅ FCM: install listeners once (foreground / opened / terminated /
    // token refresh). If a session was restored above it also re-syncs the
    // token (PUT if changed) and drains any background signal.
    if (Firebase.apps.isNotEmpty) {
      unawaited(Get.find<FcmService>().init());
    } else {
      unawaited(firebaseInit.then((_) => Get.find<FcmService>().init(), onError: (_) {}));
    }

    // ✅ FORCE-STOP DETECTION: read how the process died last time and, if it was
    // a deliberate force stop (or OEM kill / crash), post that event to the server.
    // Additive — reads the OS exit-reason log, dedupes by timestamp, never blocks startup.
    // v10.10: it posts to the server (15 s timeout each), so it now runs after runApp (below).

    // Start listening for connectivity changes
    FakeGpsLog.startConnectivityListener();

    // ✅ POWER OFF: auto-sync any pending power-off events the moment
    // internet is restored, not just at app start.
    PowerOffService.startConnectivityListener();

    // Sync any records that were saved during offline session
    // v10.10 (audit M12): FakeGpsLog.syncPending() now runs after runApp (unawaited)

    // ✅ NEW: Unconditional cold-start drain of the bulk-location SQLite queue.
    // Level-triggered replacement for the old edge-triggered path (which only
    // fired on an offline→online transition — the reason a reboot "fixed" it).
    // Runs regardless of clock-in; no-ops if offline or the queue is empty.
    // Run 1 (G12): after the company-code backfill (it no longer holds Home). The second call that
    // ran here for a signed-in phone was a duplicate (syncPendingRecords skips while one runs).
    unawaited(backfill.then((_) => LocationBulkTracker.instance.syncPendingRecords()));

    // ✅ Server verification on every start: confirm rows marked synced really
    // exist on the server; missing ones are re-queued (never deleted).
    // verify() is a no-op when nothing is waiting for verification.
    if (isAuthenticated) {
      // Records left pending at clock-out are sent first thing on next open:
      // the VMs' onInit sync posts them; verify() confirms them right after.
      unawaited(Future.delayed(const Duration(seconds: 8),
              () => AttendanceSyncService.instance.verify()));
    }
    // Install identity (new after every wipe/reinstall)
    unawaited(SessionBeaconService.installId());


    await _bootStep('theme', () => themeInit);   // dark mode / text size of the first frame
    debugPrint("Running the app...");
    runApp(const MyApp());
    _bootMark('runApp(MyApp)');
    WfNativeClockOut.listenIos();   // build 99 (iPhone): location access removed → clock-out sent at once
    WfBackgroundSync.startUiMark();   // Phase 0: the shift service takes over sending when this goes
    unawaited(WfAppSession.init());   // v10.10 (§9.2): APP_SESSION — "Time on app"

    // v10.10 (audit M12): network posts that used to hold the splash — run once the UI is up
    unawaited(ExitReasonService.runOnLaunch());
    // Audit (15 Oct): the shutdown time is saved by the native BootCompletedReceiver; here the
    // power-off row is only moved into the DB and sent
    unawaited(PowerOffService.checkAndPostPowerOffEvent());
    unawaited(FakeGpsLog.syncPending());
    unawaited(WfErrorReporter.flush());   // owner (19 Oct, errors): reports kept while offline
    // owner (28 Oct): ask the store on every open / return — each check runs only on its own platform
    store_update.WfStoreUpdate.start();   // iPhone: the App Store
    play_update.WfPlayUpdate.start();   // Android: Google Play
    WfPerf.start();   // build 83 (§36): the perf switch and the freeze watch
    WfAction.screenNow = () => WfPerf.currentScreen;   // monitoring rebuild APP-3a: the last action
    WfAction.start();
    // Phase D (28 Oct): the usage switch from the saved /config, then app_start
    unawaited(WfUsage.load().then((_) {
      WfUsage.note('app_start');
      if (_serverSwitched) WfUsage.note('server_switch');
    }));

  }, (error, stack) {
    // ✅ Zone-level error catcher — Firebase + Oracle dono
    // Run 1 (#12): Firebase may not be ready yet (slow start-up)
    try {
      if (Firebase.apps.isNotEmpty) FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    } catch (_) {}
    CrashLogService.postCrashToServer(
      error: error.toString(),
      stack: stack.toString(),
      errorType: 'zone_error',
    );
  });
}

/// Run 1 (#12): Crashlytics / FCM hooks — installed once Firebase is ready (at start-up, or
/// later when Firebase was slow and start-up went on without it).
bool _firebaseHooksInstalled = false;
void _installFirebaseHooks() {
  if (_firebaseHooksInstalled) return;
  _firebaseHooksInstalled = true;
  unawaited(WfConsent.boot());   // owner (19 Oct, MASVS privacy): known consent state + Crashlytics only after consent
  // ✅ FCM: background/terminated data-message handler (top-level fn).
  // Firebase is NOT re-initialised here.
  FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

  // ✅ Crashlytics + Oracle error handlers
  FlutterError.onError = (errorDetails) {
    // 17 Oct (owner: screens must fit every phone): test builds print EVERY layout error in full —
    // Flutter abbreviates repeats to one line, which hid the file:line of the overflowing widget
    if (kDebugMode && errorDetails.exceptionAsString().contains('overflowed')) {
      debugPrint('🟥 [OVERFLOW] ${Get.currentRoute}\n${_errorDetailsText(errorDetails)}', wrapWidth: 1024);
    }
    FirebaseCrashlytics.instance.recordFlutterFatalError(errorDetails);
    CrashLogService.postCrashToServer(
      error: errorDetails.exception.toString(),
      stack: errorDetails.stack.toString(),
      errorType: 'flutter_error',
      kind: errorDetails.exception.runtimeType.toString(),
      details: _errorDetailsText(errorDetails),
      // v10.10: where it happened — route + the widget Flutter names (e.g. "while laying out Row")
      // prod (31 Oct, ISS-0003): release-safe — was "/home · Instance of 'ErrorDescription' · gesture"
      screenName: '${WfErrorReporter.errorScreen(Get.currentRoute, errorDetails.context)}'
          '${errorDetails.library != null ? ' · ${errorDetails.library}' : ''}',
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    CrashLogService.postCrashToServer(
      error: error.toString(),
      stack: stack.toString(),
      errorType: 'async_error',
      kind: error.runtimeType.toString(),
    );
    return true;
  };
  debugPrint("🛡️ Crashlytics + server crash logging initialized");
}

/// Run 1 (G12): time since the app process started its Dart code (started first thing in main).
/// Read by Home to log when its first frame is drawn.
final Stopwatch bootClock = Stopwatch();

/// Pure (G12): one start-up log line: "[BOOT] +1234 ms Firebase (812 ms)".
String bootLine(String what, int sinceLaunchMs, [int? tookMs]) =>
    '[BOOT] +$sinceLaunchMs ms $what${tookMs == null ? '' : ' ($tookMs ms)'}';

void _bootMark(String what) {
  debugPrint('⏱️ ${bootLine(what, bootClock.elapsedMilliseconds)}');
  _bootDone.value++;
}

/// Owner 16 Oct: the start screen shows how far start-up is (steps done of about [_bootSteps]).
final ValueNotifier<int> _bootDone = ValueNotifier(0);
const int _bootSteps = 15;

/// Run 1 (#12): runs one awaited start-up step with a deadline. Past it, start-up goes on (the
/// step keeps running in the background); an error is logged, never thrown.
/// Run 1 (G12): every step is logged with its time since launch and how long it took.
Future<void> _bootStep(String what, Future<void> Function() step, {Duration max = const Duration(seconds: 4)}) async {
  final sw = Stopwatch()..start();
  try { return await _bootStepInner(what, step, max, sw); } finally { _bootDone.value++; }
}

Future<void> _bootStepInner(String what, Future<void> Function() step, Duration max, Stopwatch sw) async {
  try {
    await Future.sync(step).timeout(max);
  } on TimeoutException {
    debugPrint('⏱️ [BOOT] "$what" still running after ${max.inSeconds} s — start-up goes on');
  } catch (e) {
    debugPrint('⚠️ [BOOT] "$what" failed: $e');
  }
  debugPrint('${sw.elapsedMilliseconds > 700 ? '🐢' : '⏱️'} ${bootLine(what, bootClock.elapsedMilliseconds, sw.elapsedMilliseconds)}');
}

/// Run 1 (#12): the sign-in token for start-up. [known] is false when secure storage did not
/// answer in time — then the saved "signed in" flag is trusted (never signed out for a slow
/// keystore); a token that is really missing still opens the sign-in screens.
Future<({String? token, bool known})> _bootToken(Future<String?> read) async {
  try {
    return (token: await read.timeout(const Duration(seconds: 5)), known: true);
  } on TimeoutException {
    // also: iPhone locked and the token not readable yet (22 Oct)
    debugPrint('⏱️ [BOOT] secure storage did not answer in 5 s — the saved sign-in flag is used');
    return (token: null, known: false);
  } catch (_) {
    return (token: null, known: true);
  }
}

/// Run 1 (#12): signed in at start-up. A flag without a token opens the sign-in screens — but
/// only when the token read really answered.
bool bootSignedIn({required bool flag, required bool hasToken, required bool tokenKnown}) =>
    flag && (hasToken || !tokenKnown);

/// Run 1 (#12): the app's first frame, drawn at once in the launch-screen colour while start-up
/// runs. A small spinner appears only when start-up is slow (> 2 s), and a line after 10 s.
class _BootScreen extends StatefulWidget {
  const _BootScreen();
  @override
  State<_BootScreen> createState() => _BootScreenState();
}

class _BootScreenState extends State<_BootScreen> {
  bool _slow = false, _verySlow = false;
  Timer? _t1, _t2;

  @override
  void initState() {
    super.initState();
    _t1 = Timer(const Duration(seconds: 2), () { if (mounted) setState(() => _slow = true); });
    _t2 = Timer(const Duration(seconds: 10), () { if (mounted) setState(() => _verySlow = true); });
  }

  @override
  void dispose() {
    _t1?.cancel();
    _t2?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF084A3D),   // @color/splash_background
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_slow)
                ValueListenableBuilder<int>(
                  valueListenable: _bootDone,
                  builder: (_, done, __) {
                    final v = (done / _bootSteps).clamp(0.0, 0.95);
                    return SizedBox(
                      width: 200,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                              value: v, minHeight: 6, color: const Color(0xFFBFF2E3), backgroundColor: const Color(0x33FFFFFF)),
                        ),
                        const SizedBox(height: 8),
                        Text('${(v * 100).round()}%',
                            style: const TextStyle(fontSize: 13, color: Color(0xFFE6FFF7), decoration: TextDecoration.none)),
                      ]),
                    );
                  },
                ),
              if (_verySlow) ...[
                const SizedBox(height: 16),
                const DefaultTextStyle(
                  style: TextStyle(fontSize: 14, color: Color(0xFFE6FFF7), decoration: TextDecoration.none),
                  textAlign: TextAlign.center,
                  child: Text('Starting… this is taking longer than usual'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ✅ NEW FUNCTION: Start battery watcher
void _startBatteryWatcher(SharedPreferences prefs) {
  try {
    // Get user data from preferences
    final empId = prefs.getInt('emp_id')?.toString() ?? '';
    final empName = prefs.getString(prefUserName) ?? '';
    final companyCode = prefs.getString(prefCompanyCode) ?? '';

    debugPrint('🔋 [MAIN] _startBatteryWatcher() called');
    debugPrint('🔋 [MAIN] empId: $empId, empName: $empName, companyCode: $companyCode');

    if (empId.isNotEmpty && empName.isNotEmpty && companyCode.isNotEmpty) {
      debugPrint('🔋 [MAIN] ✅ Starting BatteryLifecycleWatcher...');

      BatteryLifecycleWatcher.startFor(empId: empId, empName: empName, companyCode: companyCode);

      debugPrint('🔋 [MAIN] ✅ BatteryLifecycleWatcher started successfully');
    } else {
      debugPrint('⚠️ [MAIN] Battery watcher not started - incomplete user data');
      debugPrint('   empId: "$empId", empName: "$empName", companyCode: "$companyCode"');
    }
  } catch (e, st) {
    debugPrint('❌ [MAIN] Error starting battery watcher: $e');
    debugPrint('❌ [MAIN] StackTrace: $st');
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final loginVM = Get.find<LoginViewModel>();

    return GetMaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'GPS WorkForce Monitor',
      theme: AppColors.lightTheme,
      // Settings › Text size: one scale for the whole app.
      builder: (context, child) => ValueListenableBuilder<double>(
        valueListenable: ThemeController.instance.textScale,
        builder: (context, scale, _) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          // owner (28 Oct): a newer version in the store blocks every screen until updated —
          // the App Store on the iPhone, Google Play on Android
          // build 99 (iPhone test 23 Nov): a tap outside a field closes the keyboard, app-wide
          child: WfKeyboardDismiss(
            child: defaultTargetPlatform == TargetPlatform.iOS
                ? store_update.WfUpdateGate(child: child ?? const SizedBox.shrink())
                : play_update.WfUpdateGate(child: child ?? const SizedBox.shrink()),
          ),
        ),
      ),
      defaultTransition: Transition.fade,
      transitionDuration: const Duration(milliseconds: 220),
      initialRoute: loginVM.currentUser.value != null
          ? loginVM.getHomeRoute()
          : routeSignInStart,   // D-147: email sign-in (the company-code step only for an old ID)
      getPages: [
        GetPage(name: routeSignInStart, page: () => const SignInStart()),
        GetPage(name: routeCodeScreen, page: () => const CodeScreen()),
        GetPage(name: '/permissions', page: () => const PermissionsFlow()),
        GetPage(name: routeLogin, page: () => const LoginScreen()),
        GetPage(name: routeHome, page: () => const HomeScreen()),
      ],
      navigatorObservers: [AppLifecycleObserver(), WfPerf.observer],   // build 83 (§36): screen open times
    );
  }
}

// v10.5 (audit MEDIUM): the setup dialog is shown by Home only (once per app start); this
// observer showed a second copy on top of it.
class AppLifecycleObserver extends NavigatorObserver {}


/// v10.10 (audit week 1): run by a headless engine from WfEventSendWorker (Kotlin) — sends the
/// native event queue and the kept GPS_FRAUD / APP_UPDATE / TIME_DIFF events without the app open.
@pragma('vm:entry-point')
Future<void> nativeEventsEntry() async {
  wfIsolateInit();   // owner (19 Oct, MASVS): own isolate — no release logs, pinned server
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  WfBackgroundSync.inBackground = true;   // Phase 0: headless — no screen
  try {
    await WfIds.load();
    await WfNetwork.load();
    // Build 92: an automatic clock-out the native service made is turned into its record and
    // sent first (the job runs once the phone is online, also with the app closed)
    await WfNativeClockOut.flushInBackground();
    await WfApi.drainNativeOutbox();
    await WfBackgroundSync.headlessRun();   // Phase 1: heartbeat + every queue when nothing else sends
  } catch (e) {
    debugPrint('⚠️ [NativeEvents] headless send: $e');
  }
}

/// v10.10: run by a headless Flutter engine that the native services start after an automatic
/// clock-out when neither the app nor the shift service is running (WfNative.sendPendingClockOut).
@pragma('vm:entry-point')
Future<void> nativeClockOutEntry() async {
  wfIsolateInit();   // owner (19 Oct, MASVS): own isolate — no release logs, pinned server
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  WfBackgroundSync.inBackground = true;   // Phase 0: headless — no screen
  try {
    await WfIds.load();
    await WfNetwork.load();
    await WfNativeClockOut.flushInBackground();
    await WfApi.drainNativeOutbox();
  } catch (e) {
    debugPrint('⚠️ [NativeClockOut] headless send: $e');
  }
}

/// v10.10 (Work-Force): the full Flutter error text ("The relevant error-causing widget was: …").
/// Falls back to the short form + context + collected information when toString() fails.
String _errorDetailsText(FlutterErrorDetails d) {
  // prod (31 Oct, ISS-0003): in a release build toString() has no readable context or handler —
  // the release-safe lines (gesture handler, recognizer, pointer event, widget) are added.
  final info = WfErrorReporter.errorInfo(d);
  try {
    final text = d.toString();
    return info.isEmpty || text.contains(info) ? text : '$text\n$info';
  } catch (_) {
    try {
      final b = StringBuffer(d.toStringShort());
      final ctx = WfErrorReporter.describeNode(d.context);
      if (ctx.isNotEmpty) b.write('\n$ctx');
      if (info.isNotEmpty) b.write('\n$info');
      return b.toString();
    } catch (_) {
      return '';
    }
  }
}
