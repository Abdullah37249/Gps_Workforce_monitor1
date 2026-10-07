//
//
// import 'dart:async';
// import 'dart:convert';
// import 'dart:ui';
// import 'package:flutter/material.dart';
import 'AppColors.dart';
// import 'package:get/get.dart';
// import 'package:shared_preferences/shared_preferences.dart';
// import 'package:firebase_core/firebase_core.dart';
// import 'package:firebase_crashlytics/firebase_crashlytics.dart';
// import 'package:firebase_remote_config/firebase_remote_config.dart';
// import 'Database/db_helper.dart';
// import 'Repositories/LoginRepositories/login_repository.dart';
// import 'Screens/PermissionScreens/camera_screen.dart';
// import 'Screens/PermissionScreens/location_screen.dart';
// import 'Screens/PermissionScreens/notification_screen.dart';
// import 'Screens/PermissionScreens/permission_flow.dart';
// import 'Screens/code_screen.dart';
// import 'Screens/home_screen.dart';
// import 'Screens/login_screen.dart';
// import 'Screens/splash_screen.dart';
// import 'Tracker/Fake_gps_log.dart';
// import 'ViewModels/login_view_model.dart';
// import 'ViewModels/travel_session_view_model.dart';
// import 'ViewModels/attendance_view_model.dart';
// import 'ViewModels/attendance_out_view_model.dart';
// import 'ViewModels/location_view_model.dart';
// import 'ViewModels/location_tracker_bulk_viewmodel.dart';
// import 'Models/LoginModels/login_models.dart';
// import 'Services/remote_config_service.dart';
// import 'Services/play_integrity_service.dart';
// import 'Services/power_off_service.dart';
// import 'Services/exit_reason_service.dart';
// import 'Services/battery_sync.dart';
// import 'Services/crash_log_service.dart';
// import 'Services/device_info_service.dart'; // ✅ NEW
// import 'constants.dart';
//
// // ✅ FIX: void main (not async) + runZonedGuarded wraps everything
// // — solves "Zone mismatch" warning from Flutter bindings
// void main() {
//   runZonedGuarded(() async {
//
//     WidgetsFlutterBinding.ensureInitialized();
//
//     // ✅ Initialize Firebase FIRST
//     await Firebase.initializeApp();
//     debugPrint("🔥 Firebase initialized");
//
//     // ✅ Crashlytics + Oracle error handlers
//     FlutterError.onError = (errorDetails) {
//       FirebaseCrashlytics.instance.recordFlutterFatalError(errorDetails);
//       CrashLogService.postCrashToServer(
//         error: errorDetails.exception.toString(),
//         stack: errorDetails.stack.toString(),
//         errorType: 'flutter_error',
//       );
//     };
//     PlatformDispatcher.instance.onError = (error, stack) {
//       FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
//       CrashLogService.postCrashToServer(
//         error: error.toString(),
//         stack: stack.toString(),
//         errorType: 'async_error',
//       );
//       return true;
//     };
//     debugPrint("🛡️ Crashlytics + Oracle crash logging initialized");
//
//     // ✅ Initialize Remote Config service
//     await RemoteConfigService.initialize();
//     debugPrint("⚙️ Remote Config initialized");
//
//     // ✅ FORCE REFRESH to get latest values from server
//     await RemoteConfigService.refresh();
//     debugPrint("🔄 Remote Config force refreshed");
//
//     // ── ✅ Capture pending shutdown time ──
//     await _capturePendingShutdownTime();
//
//     debugPrint("Initializing SharedPreferences main...");
//     final prefs = await SharedPreferences.getInstance();
//     await prefs.reload();
//
//     // ✅ FRESH INSTALL DETECTION - MOVED BEFORE PowerOffService
//     final isAppInstalled = prefs.getBool('app_installed_flag') ?? false;
//     if (!isAppInstalled) {
//       await prefs.clear();                              // Wipe stale session
//       await prefs.setBool('app_installed_flag', true);  // Mark as installed
//       debugPrint('🆕 Fresh install detected — session cleared');
//     }
//     // ✅ END
//
//     // ✅ POWER OFF: Check and post any pending power off event
//     // NOTE: Must be BEFORE prefs.clear() — fresh install wipe se pehle post kar do
//     await PowerOffService.checkAndPostPowerOffEvent();
//
//     // Restore company code on app start
//     final savedCompanyCode = prefs.getString(prefCompanyCode);
//     if (savedCompanyCode != null && savedCompanyCode.isNotEmpty) {
//       DBHelper.setCompanyCode(savedCompanyCode);
//       debugPrint('🏢 Restored company code: $savedCompanyCode');
//     }
//
//     // ✅ FRESH INSTALL DETECTION
//     // final isAppInstalled = prefs.getBool('app_installed_flag') ?? false;
//     if (!isAppInstalled) {
//       await prefs.clear();
//       await prefs.setBool('app_installed_flag', true);
//       debugPrint('🆕 Fresh install detected — session cleared');
//     }
//     // ✅ END
//
//     // Register dependencies
//     Get.put(LoginRepository(), permanent: true);
//     Get.put(LocationViewModel(), permanent: true);
//     Get.put(AttendanceViewModel(), permanent: true);
//     Get.put(AttendanceOutViewModel(), permanent: true);
//     Get.put(TravelViewModel(), permanent: true);
//     Get.put(PlayIntegrityService(), permanent: true);
//
//     final loginVM = Get.put(LoginViewModel(), permanent: true);
//
//     // Restore user session if exists
//     bool isAuthenticated = prefs.getBool(prefIsAuthenticated) ?? false;
//     if (isAuthenticated) {
//       loginVM.currentUser.value = LoginModels(
//         emp_id: prefs.getInt('emp_id'),
//         emp_name: prefs.getString(prefUserName),
//         job: prefs.getString(prefUserDesignation),
//       );
//
//       // ✅ START BATTERY WATCHER - User is logged in
//       _startBatteryWatcher(prefs);
//
//       // ✅ NEW: Sync device storage info (7-day interval, online only)
//       unawaited(DeviceInfoService.syncDeviceInfoIfNeeded());
//     }
//
//     // ✅ FORCE-STOP DETECTION: read how the process died last time and, if it was
//     // a deliberate force stop (or OEM kill / crash), post that event to the server.
//     // Additive — reads the OS exit-reason log, dedupes by timestamp, never blocks startup.
//     await ExitReasonService.runOnLaunch();
//
//     // Start listening for connectivity changes
//     FakeGpsLog.startConnectivityListener();
//
//     // ✅ POWER OFF: auto-sync any pending power-off events the moment
//     // internet is restored, not just at app start.
//     PowerOffService.startConnectivityListener();
//
//     // Sync any records that were saved during offline session
//     await FakeGpsLog.syncPending();
//
//     // ✅ NEW: Unconditional cold-start drain of the bulk-location SQLite queue.
//     // Level-triggered replacement for the old edge-triggered path (which only
//     // fired on an offline→online transition — the reason a reboot "fixed" it).
//     // Runs regardless of clock-in; no-ops if offline or the queue is empty.
//     unawaited(LocationBulkTracker.instance.syncPendingRecords());
//
//     debugPrint("Running the app...");
//     runApp(const MyApp());
//
//   }, (error, stack) {
//     // ✅ Zone-level error catcher — Firebase + Oracle dono
//     FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
//     CrashLogService.postCrashToServer(
//       error: error.toString(),
//       stack: stack.toString(),
//       errorType: 'zone_error',
//     );
//   });
// }
//
// // ✅ NEW FUNCTION: Start battery watcher
// void _startBatteryWatcher(SharedPreferences prefs) {
//   try {
//     // Get user data from preferences
//     final empId = prefs.getInt('emp_id')?.toString() ?? '';
//     final empName = prefs.getString(prefUserName) ?? '';
//     final companyCode = prefs.getString(prefCompanyCode) ?? '';
//
//     debugPrint('🔋 [MAIN] _startBatteryWatcher() called');
//     debugPrint('🔋 [MAIN] empId: $empId, empName: $empName, companyCode: $companyCode');
//
//     if (empId.isNotEmpty && empName.isNotEmpty && companyCode.isNotEmpty) {
//       debugPrint('🔋 [MAIN] ✅ Starting BatteryLifecycleWatcher...');
//
//       final watcher = BatteryLifecycleWatcher(
//         empId: empId,
//         empName: empName,
//         companyCode: companyCode,
//       );
//       watcher.start();
//
//       debugPrint('🔋 [MAIN] ✅ BatteryLifecycleWatcher started successfully');
//     } else {
//       debugPrint('⚠️ [MAIN] Battery watcher not started - incomplete user data');
//       debugPrint('   empId: "$empId", empName: "$empName", companyCode: "$companyCode"');
//     }
//   } catch (e, st) {
//     debugPrint('❌ [MAIN] Error starting battery watcher: $e');
//     debugPrint('❌ [MAIN] StackTrace: $st');
//   }
// }
//
// /// ── ✅ EXACT COPY from rubyform_orderbooking ──
// Future<void> _capturePendingShutdownTime() async {
//   debugPrint('🔍 [ShutdownCapture] Checking for pending shutdown time...');
//
//   try {
//     final prefs = await SharedPreferences.getInstance();
//     await prefs.reload();
//
//     final pendingMillis = prefs.getInt('pending_shutdown_time');
//
//     if (pendingMillis == null) {
//       debugPrint('ℹ️ [ShutdownCapture] Koi pending shutdown time nahi mila');
//       return;
//     }
//
//     debugPrint('🔍 [ShutdownCapture] Pending millis mila: $pendingMillis');
//
//     final empId = prefs.getString('flutter.emp_id') ??
//         prefs.getString('emp_id') ??
//         prefs.getString('flutter.user_id') ??
//         prefs.getString('user_id') ?? '';
//
//     final empName = prefs.getString('flutter.emp_name') ??
//         prefs.getString('emp_name') ??
//         prefs.getString('flutter.user_name') ??
//         prefs.getString('user_name') ?? '';
//
//     final companyCode = prefs.getString('flutter.company_code') ??
//         prefs.getString('company_code') ?? '';
//
//     debugPrint('🔍 [ShutdownCapture] empId=$empId empName=$empName companyCode=$companyCode');
//
//     if (empId.isEmpty) {
//       debugPrint('⚠️ [ShutdownCapture] emp_id khali hai — record discard kar rahe hain');
//       await prefs.remove('pending_shutdown_time');
//       return;
//     }
//
//     final shutdownTime = DateTime.fromMillisecondsSinceEpoch(pendingMillis);
//     final formattedTime =
//         '${shutdownTime.year}-${shutdownTime.month.toString().padLeft(2, '0')}-${shutdownTime.day.toString().padLeft(2, '0')}'
//         'T${shutdownTime.hour.toString().padLeft(2, '0')}:${shutdownTime.minute.toString().padLeft(2, '0')}:${shutdownTime.second.toString().padLeft(2, '0')}';
//
//     debugPrint('💾 [ShutdownCapture] Shutdown captured → empId=$empId time=$formattedTime');
//
//     await DBHelper().insertPowerOffEvent(
//       empId: empId,
//       empName: empName,
//       companyCode: companyCode,
//       eventTime: formattedTime,
//     );
//
//     await prefs.remove('pending_shutdown_time');
//     debugPrint('🧹 [ShutdownCapture] pending_shutdown_time key clear kar di');
//
//     debugPrint('📡 [ShutdownCapture] Trying to sync pending power-off event(s)...');
//     await PowerOffService.checkAndPostPowerOffEvent();
//
//   } catch (e, stack) {
//     debugPrint('❌ [ShutdownCapture] Error: $e');
//     debugPrint('❌ [ShutdownCapture] Stack: $stack');
//   }
// }
//
// class MyApp extends StatelessWidget {
//   const MyApp({super.key});
//
//   @override
//   Widget build(BuildContext context) {
//     final loginVM = Get.find<LoginViewModel>();
//
//     return GetMaterialApp(
//       debugShowCheckedModeBanner: false,
//       title: 'GPS Workforce Monitor',
//       initialRoute: loginVM.currentUser.value != null
//           ? loginVM.getHomeRoute()
//           : routeCodeScreen,
//       getPages: [
//         GetPage(name: '/', page: () => const SplashScreen()),
//         GetPage(name: routeCodeScreen, page: () => const CodeScreen()),
//         GetPage(name: '/permissions', page: () => const PermissionsFlow()),
//         GetPage(name: routeCameraScreen, page: () => const CameraScreen()),
//         GetPage(name: '/locationScreen', page: () => const LocationScreen()),
//         GetPage(
//             name: '/notificationScreen',
//             page: () => const NotificationScreen()),
//         GetPage(name: routeLogin, page: () => const LoginScreen()),
//         GetPage(name: routeHome, page: () => const HomeScreen()),
//       ],
//       navigatorObservers: [AppLifecycleObserver()],
//     );
//   }
// }
//
// // ✅ Global Navigation Observer
// class AppLifecycleObserver extends NavigatorObserver {
//   DateTime? _lastDialogClosedTime;
//   bool _isDialogShowing = false;
//
//   @override
//   void didPush(Route route, Route? previousRoute) {
//     super.didPush(route, previousRoute);
//     _checkAndShowDialog(route);
//   }
//
//   @override
//   void didReplace({Route? newRoute, Route? oldRoute}) {
//     super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
//     if (newRoute != null) {
//       _checkAndShowDialog(newRoute);
//     }
//   }
//
//   @override
//   void didPop(Route route, Route? previousRoute) {
//     super.didPop(route, previousRoute);
//     if (previousRoute != null) {
//       _checkAndShowDialog(previousRoute);
//     }
//   }
//
//   void _checkAndShowDialog(Route route) async {
//     if (route.settings.name == routeHome) {
//       final prefs = await SharedPreferences.getInstance();
//       final alreadyAcknowledged =
//           prefs.getBool(AppSetupDialog.prefSetupDialogAcknowledged) ?? false;
//       final alreadyShownOnce =
//           prefs.getBool('setup_dialog_shown_once') ?? false; // ✅ NEW
//
//       if (alreadyAcknowledged || alreadyShownOnce) { // ✅ CHANGED
//         debugPrint('✅ [Observer] Setup dialog already shown/acknowledged, skipping...');
//         return;
//       }
//
//       Future.delayed(const Duration(milliseconds: 500), () {
//         final context = navigator?.context;
//         if (context != null && context.mounted) {
//           if (Get.isDialogOpen == true) return;
//           if (_isDialogShowing) return;
//
//           if (_lastDialogClosedTime != null) {
//             final elapsed = DateTime.now().difference(_lastDialogClosedTime!);
//             if (elapsed.inSeconds < 2) return;
//           }
//
//           debugPrint('📋 [Observer] Showing setup dialog from NavigatorObserver');
//           _isDialogShowing = true;
//
//           // ✅ Mark as shown IMMEDIATELY — before user even responds
//           prefs.setBool('setup_dialog_shown_once', true);
//
//           showDialog(
//             context: context,
//             barrierDismissible: false,
//             builder: (ctx) => const AppSetupDialog(),
//           ).then((_) {
//             _isDialogShowing = false;
//             _lastDialogClosedTime = DateTime.now();
//             debugPrint('📋 [Observer] Setup dialog closed at $_lastDialogClosedTime');
//           });
//         }
//       });
//     }
//   }
//
// }


//fcm


import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'Database/db_helper.dart';
import 'Repositories/LoginRepositories/login_repository.dart';
import 'Screens/PermissionScreens/camera_screen.dart';
import 'Screens/PermissionScreens/location_screen.dart';
import 'Screens/PermissionScreens/notification_screen.dart';
import 'Screens/PermissionScreens/permission_flow.dart';
import 'Screens/code_screen.dart';
import 'Screens/home_screen.dart';
import 'Screens/login_screen.dart';
import 'Screens/splash_screen.dart';
import 'Tracker/Fake_gps_log.dart';
import 'ViewModels/login_view_model.dart';
import 'ViewModels/travel_session_view_model.dart';
import 'ViewModels/attendance_view_model.dart';
import 'ViewModels/attendance_out_view_model.dart';
import 'ViewModels/location_view_model.dart';
import 'ViewModels/location_tracker_bulk_viewmodel.dart';
import 'Models/LoginModels/login_models.dart';
import 'Services/remote_config_service.dart';
import 'Services/play_integrity_service.dart';
import 'Services/power_off_service.dart';
import 'Services/offline_sync_service.dart';
import 'Services/exit_reason_service.dart';
import 'Services/battery_sync.dart';
import 'Services/crash_log_service.dart';
import 'Services/device_info_service.dart'; // ✅ NEW
import 'Services/fcm_service.dart';          // ✅ FCM token + real-time sync
import 'Services/attendance_sync_service.dart'; // ✅ daily server verification
import 'Services/session_beacon_service.dart';   // ✅ shift beacon / recovery
import 'constants.dart';

// ✅ FIX: void main (not async) + runZonedGuarded wraps everything
// — solves "Zone mismatch" warning from Flutter bindings
void main() {
  runZonedGuarded(() async {

    WidgetsFlutterBinding.ensureInitialized();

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
    debugPrint("🛡️ Crashlytics + Oracle crash logging initialized");

    // ✅ Initialize Remote Config service
    await RemoteConfigService.initialize();
    debugPrint("⚙️ Remote Config initialized");

    // ✅ FORCE REFRESH to get latest values from server
    await RemoteConfigService.refresh();
    debugPrint("🔄 Remote Config force refreshed");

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

    // ✅ POWER OFF: Check and post any pending power off event
    // NOTE: Must be BEFORE prefs.clear() — fresh install wipe se pehle post kar do
    await PowerOffService.checkAndPostPowerOffEvent();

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
    Get.put(LoginRepository(), permanent: true);
    Get.put(LocationViewModel(), permanent: true);
    Get.put(AttendanceViewModel(), permanent: true);
    Get.put(AttendanceOutViewModel(), permanent: true);
    Get.put(TravelViewModel(), permanent: true);
    Get.put(PlayIntegrityService(), permanent: true);

    final loginVM = Get.put(LoginViewModel(), permanent: true);
    Get.put(FcmService(), permanent: true); // ✅ FCM token + real-time sync

    // Restore user session if exists
    bool isAuthenticated = prefs.getBool(prefIsAuthenticated) ?? false;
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
    await ExitReasonService.runOnLaunch();

    // Start listening for connectivity changes
    FakeGpsLog.startConnectivityListener();

    // ✅ POWER OFF: auto-sync any pending power-off events the moment
    // internet is restored, not just at app start.
    PowerOffService.startConnectivityListener();

    // Shops / visits / visit stock saved offline: upload on start and as soon
    // as internet comes back (not only when a Shops screen is opened).
    OfflineSync.instance.startConnectivityListener();
    unawaited(OfflineSync.instance.sync());

    // Sync any records that were saved during offline session
    await FakeGpsLog.syncPending();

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
    // Install identity (new after every wipe/reinstall) + drain any punch
    // beacons that were queued offline.
    unawaited(SessionBeaconService.installId());
    unawaited(Future.delayed(const Duration(seconds: 5),
            () => SessionBeaconService.instance.flushQueue()));


    debugPrint("Running the app...");
    runApp(const MyApp());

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

      final watcher = BatteryLifecycleWatcher(
        empId: empId,
        empName: empName,
        companyCode: companyCode,
      );
      watcher.start();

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
    );

    await prefs.remove('pending_shutdown_time');
    debugPrint('🧹 [ShutdownCapture] pending_shutdown_time key clear kar di');

    debugPrint('📡 [ShutdownCapture] Trying to sync pending power-off event(s)...');
    await PowerOffService.checkAndPostPowerOffEvent();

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
      defaultTransition: Transition.cupertino,
      transitionDuration: const Duration(milliseconds: 280),
      initialRoute: loginVM.currentUser.value != null
          ? loginVM.getHomeRoute()
          : routeCodeScreen,
      getPages: [
        GetPage(name: '/', page: () => const SplashScreen()),
        GetPage(name: routeCodeScreen, page: () => const CodeScreen()),
        GetPage(name: '/permissions', page: () => const PermissionsFlow()),
        GetPage(name: routeCameraScreen, page: () => const CameraScreen()),
        GetPage(name: '/locationScreen', page: () => const LocationScreen()),
        GetPage(
            name: '/notificationScreen',
            page: () => const NotificationScreen()),
        GetPage(name: routeLogin, page: () => const LoginScreen()),
        GetPage(name: routeHome, page: () => const HomeScreen()),
      ],
      navigatorObservers: [AppLifecycleObserver()],
    );
  }
}

// ✅ Global Navigation Observer
class AppLifecycleObserver extends NavigatorObserver {
  DateTime? _lastDialogClosedTime;
  bool _isDialogShowing = false;

  @override
  void didPush(Route route, Route? previousRoute) {
    super.didPush(route, previousRoute);
    _checkAndShowDialog(route);
  }

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    if (newRoute != null) {
      _checkAndShowDialog(newRoute);
    }
  }

  @override
  void didPop(Route route, Route? previousRoute) {
    super.didPop(route, previousRoute);
    if (previousRoute != null) {
      _checkAndShowDialog(previousRoute);
    }
  }

  void _checkAndShowDialog(Route route) async {
    if (route.settings.name == routeHome) {
      final prefs = await SharedPreferences.getInstance();
      final alreadyAcknowledged =
          prefs.getBool(AppSetupDialog.prefSetupDialogAcknowledged) ?? false;
      final alreadyShownOnce =
          prefs.getBool('setup_dialog_shown_once') ?? false; // ✅ NEW

      if (alreadyAcknowledged || alreadyShownOnce) { // ✅ CHANGED
        debugPrint('✅ [Observer] Setup dialog already shown/acknowledged, skipping...');
        return;
      }

      Future.delayed(const Duration(milliseconds: 500), () {
        final context = navigator?.context;
        if (context != null && context.mounted) {
          if (Get.isDialogOpen == true) return;
          if (_isDialogShowing) return;

          if (_lastDialogClosedTime != null) {
            final elapsed = DateTime.now().difference(_lastDialogClosedTime!);
            if (elapsed.inSeconds < 2) return;
          }

          debugPrint('📋 [Observer] Showing setup dialog from NavigatorObserver');
          _isDialogShowing = true;

          // ✅ Mark as shown IMMEDIATELY — before user even responds
          prefs.setBool('setup_dialog_shown_once', true);

          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => const AppSetupDialog(),
          ).then((_) {
            _isDialogShowing = false;
            _lastDialogClosedTime = DateTime.now();
            debugPrint('📋 [Observer] Setup dialog closed at $_lastDialogClosedTime');
          });
        }
      });
    }
  }

}