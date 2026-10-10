import 'dart:ui' show DartPluginRegistrant;
import 'Services/wf_app_session.dart';
import 'Services/wf_native_clockout.dart';
import 'package:flutter/services.dart';
//
//
// import 'dart:async';
// import 'dart:convert';
// import 'dart:ui';
// import 'package:flutter/material.dart';
import 'AppColors.dart';


//fcm


import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'app_bindings.dart';
import 'Services/wf_outbox.dart';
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
import 'Services/battery_sync.dart';
import 'Services/crash_log_service.dart';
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
void main() {
  // v10.5 (audit 10): no log output in release builds (logcat is readable by other tools on the phone)
  if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
  runZonedGuarded(() async {

    WidgetsFlutterBinding.ensureInitialized();
    WfAppSession.markLaunch();   // v10.10: "Time on app" counts from the launch, splash included
    // Portrait only: the screens and pop-ups are designed for a phone held upright
    // (landscape squeezed dialogs such as "Before you start").
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
    AppUsage.instance.start(); // "App usage today" card: screen-time measurement
    await ThemeController.instance.init(); // Settings › Appearance (dark mode, text size)
    // v10.10: the sign-in token is read from secure storage ONCE, started here so it runs while
    // Firebase and the settings load (each read takes 0.6–0.9 s; start-up used to read it twice, in turn)
    final Future<String?> startToken = WfAuth.token();
    // v10.10: one splash only — Android's own launch screen stays up until the app's first frame
    // The second, Flutter-drawn boot splash and its 1.8 s minimum are gone.

    // ✅ Initialize Firebase FIRST
    await Firebase.initializeApp();
    debugPrint("🔥 Firebase initialized");

    // ✅ FCM: background/terminated data-message handler (top-level fn).
    // Must be registered before runApp; Firebase is NOT re-initialised here.
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

    // ✅ Crashlytics + Oracle error handlers
    FlutterError.onError = (errorDetails) {
      FirebaseCrashlytics.instance.recordFlutterFatalError(errorDetails);
      CrashLogService.postCrashToServer(
        error: errorDetails.exception.toString(),
        stack: errorDetails.stack.toString(),
        errorType: 'flutter_error',
        details: _errorDetailsText(errorDetails),
        // v10.10: where it happened — route + the widget Flutter names (e.g. "while laying out Row")
        screenName: '${Get.currentRoute}${errorDetails.context != null ? ' · ${errorDetails.context}' : ''}'
            '${errorDetails.library != null ? ' · ${errorDetails.library}' : ''}',
      );
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
      CrashLogService.postCrashToServer(
        error: error.toString(),
        stack: stack.toString(),
        errorType: 'async_error',
      );
      return true;
    };
    debugPrint("🛡️ Crashlytics + server crash logging initialized");

    // v10.5: no Firebase Remote Config (every setting comes from our server's /config)

    // ── ✅ Capture pending shutdown time ──
    await _capturePendingShutdownTime();

    debugPrint("Initializing SharedPreferences main...");
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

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

    // v10.10 (audit M12): the pending power-off post moved after runApp (unawaited) — it can wait
    // ~15 s on the network. The old note "must be BEFORE prefs.clear()" was wrong: the fresh-install
    // clear runs above, so ordering with it is unchanged.

    // Restore company code on app start
    final savedCompanyCode = prefs.getString(prefCompanyCode);
    if (savedCompanyCode != null && savedCompanyCode.isNotEmpty) {
      DBHelper.setCompanyCode(savedCompanyCode);
      debugPrint('🏢 Restored company code: $savedCompanyCode');
      // Rows saved before the code was restored have company_code = NULL and
      // would never be picked up by the company-filtered sync queries.
      await DBHelper().backfillCompanyCode(savedCompanyCode);
    }

    // ✅ FRESH INSTALL DETECTION
    // final isAppInstalled = prefs.getBool('app_installed_flag') ?? false;
    // ✅ END

    // Register dependencies
    // v9.3: all permanent registrations in app_bindings.dart (also re-run after a sign-out wipe)
    await WfNetwork.load();   // v10.3 (D-101): the last network settings, also offline
    await WfIdentity.load();  // v10.4 (§23.1): ID / phone formats, also offline
    await WfApi.loadRefV2();  // v10.5: clock-in refs unique per record from now on
    // v10.5: the old on-phone geofence-exit queue is gone (the server judges exits); its
    // leftover would count as "not sent" for ever
    await prefs.remove('geofence_failed_posts_queue');
    await prefs.remove('beacon_queue_v1');   // v10.5: the old punch-beacon queue (no-op on our server)
    await WfIds.load();   // v9.5: employee identity for local ids / client refs, before anything records
    final loginVM = registerAppBindings();
    // v9.4 (D-94): records kept at earlier sign-outs are sent whenever there is internet —
    // also on the company-code screen, before anyone signs in
    WfOutbox.startSender();
    // v10.2 (§21.2): points left on the phone (offline, app killed, reboot) are sent at app start
    // and whenever connectivity returns, signed in or not clocked in
    final bool hasToken = await startToken != null;
    if (hasToken) unawaited(LocationBulkTracker.instance.syncPendingRecords());

    // Restore user session if exists
    // v10.5 (audit 8): signed in = the flag AND a token in secure storage. A flag without a token
    // (token removed by a 401 / consent refusal / storage cleared) opens the sign-in screens.
    bool isAuthenticated = (prefs.getBool(prefIsAuthenticated) ?? false) && hasToken;
    if (!isAuthenticated && (prefs.getBool(prefIsAuthenticated) ?? false)) await prefs.setBool(prefIsAuthenticated, false);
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
    unawaited(Get.find<FcmService>().init());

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
    unawaited(LocationBulkTracker.instance.syncPendingRecords());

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


    debugPrint("Running the app...");
    runApp(const MyApp());
    unawaited(WfAppSession.init());   // v10.10 (§9.2): APP_SESSION — "Time on app"

    // v10.10 (audit M12): network posts that used to hold the splash — run once the UI is up
    unawaited(ExitReasonService.runOnLaunch());
    unawaited(PowerOffService.checkAndPostPowerOffEvent());
    unawaited(FakeGpsLog.syncPending());

  }, (error, stack) {
    // ✅ Zone-level error catcher — Firebase + Oracle dono
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    CrashLogService.postCrashToServer(
      error: error.toString(),
      stack: stack.toString(),
      errorType: 'zone_error',
    );
  });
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

/// ── ✅ EXACT COPY from rubyform_orderbooking ──
Future<void> _capturePendingShutdownTime() async {
  debugPrint('🔍 [ShutdownCapture] Checking for pending shutdown time...');

  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    final pendingMillis = prefs.getInt('pending_shutdown_time');

    if (pendingMillis == null) {
      debugPrint('ℹ️ [ShutdownCapture] Koi pending shutdown time nahi mila');
      return;
    }

    debugPrint('🔍 [ShutdownCapture] Pending millis mila: $pendingMillis');

    final empId = prefs.getString('flutter.emp_id') ??
        prefs.getString('emp_id') ??
        prefs.getString('flutter.user_id') ??
        prefs.getString('user_id') ?? '';

    final empName = prefs.getString('flutter.emp_name') ??
        prefs.getString('emp_name') ??
        prefs.getString('flutter.user_name') ??
        prefs.getString('user_name') ?? '';

    final companyCode = prefs.getString('flutter.company_code') ??
        prefs.getString('company_code') ?? '';

    debugPrint('🔍 [ShutdownCapture] empId=$empId empName=$empName companyCode=$companyCode');

    if (empId.isEmpty) {
      debugPrint('⚠️ [ShutdownCapture] emp_id khali hai — record discard kar rahe hain');
      await prefs.remove('pending_shutdown_time');
      return;
    }

    final shutdownTime = DateTime.fromMillisecondsSinceEpoch(pendingMillis);
    final formattedTime =
        '${shutdownTime.year}-${shutdownTime.month.toString().padLeft(2, '0')}-${shutdownTime.day.toString().padLeft(2, '0')}'
        'T${shutdownTime.hour.toString().padLeft(2, '0')}:${shutdownTime.minute.toString().padLeft(2, '0')}:${shutdownTime.second.toString().padLeft(2, '0')}';

    debugPrint('💾 [ShutdownCapture] Shutdown captured → empId=$empId time=$formattedTime');

    await DBHelper().insertPowerOffEvent(
      empId: empId,
      empName: empName,
      companyCode: companyCode,
      eventTime: formattedTime,
      atUtc: DateTime.fromMillisecondsSinceEpoch(pendingMillis).toUtc().toIso8601String(),   // v10.6
    );

    await prefs.remove('pending_shutdown_time');
    debugPrint('🧹 [ShutdownCapture] pending_shutdown_time key clear kar di');

    // v10.10: the record is saved above; it is sent right after runApp (main), not while the
    // splash waits on the network (up to 15 s)

  } catch (e, stack) {
    debugPrint('❌ [ShutdownCapture] Error: $e');
    debugPrint('❌ [ShutdownCapture] Stack: $stack');
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final loginVM = Get.find<LoginViewModel>();

    return GetMaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'GPS Workforce Monitor',
      theme: AppColors.lightTheme,
      // Settings › Text size: one scale for the whole app.
      builder: (context, child) => ValueListenableBuilder<double>(
        valueListenable: ThemeController.instance.textScale,
        builder: (context, scale, _) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      defaultTransition: Transition.fade,
      transitionDuration: const Duration(milliseconds: 220),
      initialRoute: loginVM.currentUser.value != null
          ? loginVM.getHomeRoute()
          : routeCodeScreen,
      getPages: [
        GetPage(name: routeCodeScreen, page: () => const CodeScreen()),
        GetPage(name: '/permissions', page: () => const PermissionsFlow()),
        GetPage(name: routeLogin, page: () => const LoginScreen()),
        GetPage(name: routeHome, page: () => const HomeScreen()),
      ],
      navigatorObservers: [AppLifecycleObserver()],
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
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    await WfIds.load();
    await WfNetwork.load();
    await WfApi.drainNativeOutbox();
  } catch (e) {
    debugPrint('⚠️ [NativeEvents] headless send: $e');
  }
}

/// v10.10: run by a headless Flutter engine that the native services start after an automatic
/// clock-out when neither the app nor the shift service is running (WfNative.sendPendingClockOut).
@pragma('vm:entry-point')
Future<void> nativeClockOutEntry() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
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
  try {
    return d.toString();
  } catch (_) {
    try {
      final b = StringBuffer(d.toStringShort());
      if (d.context != null) b.write('\n${d.context}');
      for (final n in d.informationCollector?.call() ?? const <DiagnosticsNode>[]) {
        b.write('\n$n');
      }
      return b.toString();
    } catch (_) {
      return '';
    }
  }
}
