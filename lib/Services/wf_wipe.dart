import 'dart:async';
import 'dart:convert';
// ═════════════════════════════════════════════════════════════════════════════
// WfWipe — sign out and delete everything of the employee on this phone
// (v9.3, D-93, MOBILE_API.md §19.8). ONE function for both paths:
//   • forced: 401 SIGNED_IN_ELSEWHERE / DEVICE_REVOKED (LoginRepository.performDeviceSignOut)
//   • normal: Logout in the side menu or on the profile
// Never sends a clock-out. v9.4 (D-94): records not sent yet are NEVER deleted while they
// can still be sent: everything is uploaded first; what cannot be sent is kept, encrypted,
// in the employee's own store (WfOutbox) with that employee's send-only token and sent
// automatically when online. Also kept: the install id, the company code / name and — after
// an offline Logout with nothing pending — the pending server sign-out (token + time only).
// ═════════════════════════════════════════════════════════════════════════════
import 'wf_server.dart';
import 'wf_server_switch.dart';
import 'wf_legacy_report.dart';
import '../Screens/login_screen.dart';
import 'wf_company_logo.dart';
import 'wf_my_photo.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../Database/db_helper.dart';
import '../Database/util.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import '../app_bindings.dart';
import '../constants.dart';
import 'background_tracker.dart';
import 'battery_sync.dart';
import 'fcm_service.dart';
import 'logout_api_service.dart';
import 'wf_api.dart';
import 'wf_auth.dart';
import 'wf_field_ops.dart';
import 'wf_fo_stock.dart';
import 'wf_timekeeper.dart';
import 'wf_policy.dart';
import '../Screens/Tasks/task_detail_screen.dart';
import '../Screens/Tasks/chat_thread_screen.dart';
import 'wf_breaks.dart';
import 'wf_visit_actions.dart';
import 'wf_vault.dart';
import 'wf_live.dart';
import 'wf_outbox.dart';
import 'wf_saved_login.dart';
import 'wf_tasks.dart';
import 'wf_health_trigger.dart';
import 'wf_event_chain.dart';
import 'wf_privacy.dart';
import 'wf_evidence.dart';
import 'wf_read_cache.dart';

import '../ui/app_ui.dart';
import '../ui/owned_dialog.dart';
import '../AppColors.dart';
class WfWipe {
  WfWipe._();

  /// Kept across a wipe (not the employee's data).
  static const keepKeys = {'install_id', prefCompanyCode, 'company_code', prefCompanyName, prefWorkspaceName,
    WfSavedLogin.kLastCode, WfSavedLogin.kLastCodeCompany, WfSavedLogin.kLastEmail, WfSignInPolicy.kPolicy,   // v9.6: the last employee code + the company's sign-in choices
    'login_api_url', 'company_api_url', WfCompanyLogo.kUrl, WfCompanyLogo.kBytes, WfCompanyLogo.kAt,   // owner 16 Oct: sign-out → sign-in screen of the same company
    DBHelper.pointSeqLastPref,   // v10.2: point seq numbers continue on this install (never reused)
    WfEventChain.kHead, WfEventChain.kLinks, WfPrivacy.kUrl,   // v10.12 (§9.7): the event chain is per install
    WfApi.kRefV2Since,   // 17 Oct: made again after a sign-out, it moved past an open clock-in (duplicate clock-in)
    WfEvidence.kChain,
    kLastAutoSignOut,   // 21 Oct: why the last automatic sign-out happened (diagnostics)
    WfServerSwitch.kHost};   // 22 Oct (iPhone test): a sign-out keeps the server — without it the next start read the phone as another server's and wiped the new sign-in

  static const String kLastAutoSignOut = 'wf_last_auto_sign_out';   // 17 Oct (Work-Force): the punch chain is per install — restarted at seq 1 after a sign-out it read seq_reused + prev_mismatch

  /// Owner (17 Oct, dev / prod split): the app now talks to ANOTHER server — forget everything of
  /// the old one, locally, and send nothing anywhere (WfServerSwitch). Runs at start-up, before any
  /// request. Kept: the install id and the display settings. Then the company-code screen.
  static Future<void> forNewServer() async {
    debugPrint('🔀 [SERVER] new server ${WfServer.host}: clearing the old server\'s data on this phone');
    // Owner (20 Oct): an old-store-app install keeps its UNSENT clock records and GPS points (and
    // the keys / photos they need) for the same employee's first sign-in on the new server
    final p0 = await SharedPreferences.getInstance();
    final keepOld = WfServerSwitch.keepOldRecords(saved: p0.getString(WfServerSwitch.kHost), hasData: WfServerSwitch.hasData(p0));
    // the old store app saved the employee's OLD numeric id (emp_id int / the typed userId)
    // A build that already signed in on the new API has wf_employee_code; its int emp_id is only
    // that code's digits (EMP-0001 → 1), never an old id — so then the code is kept, not "1".
    final newCode = '${p0.get('wf_employee_code') ?? ''}'.trim();
    final legacyEmp = newCode.isNotEmpty ? newCode : '${p0.get('emp_id') ?? p0.get(prefUserId) ?? ''}'.trim();
    // owner (20 Oct): and its company code (old ids repeat across companies)
    final legacyCompany = '${p0.get(prefCompanyCode) ?? p0.get('company_code') ?? ''}'.trim();
    await _quiet(() => BackgroundTracker().clockOut());   // stops recording (no clock-out is sent)
    await _quiet(() => FlutterForegroundTask.stopService());
    await _quiet(() => FlutterLocalNotificationsPlugin().cancelAll());
    if (Platform.isAndroid) {
      await _quiet(() => const MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor')
          .invokeMethod('cancelAllScheduled'));
    }
    if (keepOld) {
      await WfAuth.wipeExcept({DBHelper.dbKeyName, WfVault.keyName});   // the kept records stay readable
    } else {
      await WfAuth.wipeEverything();
      WfVault.forget();
    }
    final prefs = await SharedPreferences.getInstance();
    const keep = {'install_id', 'app_installed_flag', 'wf_theme_mode', 'wf_text_scale'};
    for (final k in prefs.getKeys().toList()) {
      if (!keep.contains(k)) await prefs.remove(k);
    }
    await _quiet(() => WfReadCache.clear());
    await _quiet(() => WfOutbox.deleteAllStores());
    if (keepOld && legacyEmp.isNotEmpty) {
      await prefs.setString(WfServerSwitch.kLegacyEmp, legacyEmp);
      if (legacyCompany.isNotEmpty) await prefs.setString(WfServerSwitch.kLegacyCompany, legacyCompany);
      debugPrint('🔀 [SERVER] unsent records kept for $legacyEmp (sent after the same employee signs in)');
      try { await prefs.setString(WfServerSwitch.kSince, DateTime.now().toUtc().toIso8601String()); } catch (_) {}
      await WfServerSwitch.settle();
      return;   // databases, selfies and pending photos stay
    }
    await _quiet(() => DBHelper.closeForWipe());
    for (final name in databases) {
      await _quiet(() async => deleteDatabase(p.join(await getDatabasesPath(), name)));
    }
    await _quiet(() async {
      await for (final f in Directory(await getDatabasesPath()).list()) {
        if (f is File && p.basename(f.path).startsWith('${DBHelper.dbName}.')) await f.delete();
      }
    });
    await _quiet(() async => _emptyDir(await getTemporaryDirectory()));
    await _quiet(() async {
      final docs = await getApplicationDocumentsDirectory();
      final selfies = Directory(p.join(docs.path, 'selfies'));
      if (await selfies.exists()) await selfies.delete(recursive: true);
      await WfFieldOps.deleteQueue();
      await WfBreaks.deleteFiles();
      await WfVisitActions.deleteFiles();
      final nq = await WfApi.nativeQueueDir();
      if (await nq.exists()) await nq.delete(recursive: true);
      await for (final f in docs.list()) {
        if (f is File && p.basename(f.path).startsWith('selfie_pending_')) await f.delete();
      }
    });
    try { await prefs.setString(WfServerSwitch.kSince, DateTime.now().toUtc().toIso8601String()); } catch (_) {}
    await WfServerSwitch.settle();
  }

  /// Owner (20 Oct): first sign-in after an old-app update — the kept unsent records go to the new
  /// server only when the SAME employee signed in; otherwise they are deleted (never someone else's).
  static Future<void> afterSignInOnNewServer(String employeeCode) async {
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getString(WfServerSwitch.kLegacyEmp);
    if (kept == null) return;
    final keptCompany = prefs.getString(WfServerSwitch.kLegacyCompany);
    await prefs.remove(WfServerSwitch.kLegacyEmp);
    await prefs.remove(WfServerSwitch.kLegacyCompany);
    // workforce-26 (20 Oct): the server returns the old id as employee.legacyEmpId (optional)
    String? legacyId;
    final companies = <String?>[];
    try {
      final cfg = await WfConfig.load(force: true);
      final e = cfg?['employee'];
      if (e is Map && e['legacyEmpId'] != null) legacyId = '${e['legacyEmpId']}';
      final c = cfg?['company'];
      if (c is Map) companies..add(c['legacyCode']?.toString())..add(c['code']?.toString());
    } catch (_) {}
    // the company this sign-in belongs to (from the sign-in reply / the verified company code)
    companies.add(prefs.getString(prefCompanyCode));
    if (shouldSendKept(keptEmp: kept, keptCompany: keptCompany, legacyId: legacyId,
        employeeCode: employeeCode, companies: companies)) {
      debugPrint('🔀 [SERVER] same employee — the kept unsent records are sent now');
      await WfLegacyReport.start();   // 23 Oct (v1.14.0): LEGACY_IMPORT_REPORT once they are out
      unawaited(WfOutbox.syncAll().whenComplete(WfLegacyReport.maybeSend));
      return;
    }
    debugPrint('🔀 [SERVER] another employee signed in — the kept records of the old app are deleted');
    final gone = await WfLegacyReport.keptNow();
    await _quiet(() => DBHelper.closeForWipe());
    for (final name in databases) {
      await _quiet(() async => deleteDatabase(p.join(await getDatabasesPath(), name)));
    }
    await _quiet(() async {
      final docs = await getApplicationDocumentsDirectory();
      final selfies = Directory(p.join(docs.path, 'selfies'));
      if (await selfies.exists()) await selfies.delete(recursive: true);
    });
    await WfLegacyReport.deleted(gone);
  }

  /// Pure (owner 20 Oct): the kept old-app records go out only for the same employee id AND
  /// the same company; no kept company code → never sent.
  static bool shouldSendKept({required String keptEmp, required String? keptCompany, String? legacyId,
      String? employeeCode, required List<String?> companies}) =>
      WfServerSwitch.sameCompany(keptCompany, companies) &&
      (WfServerSwitch.sameEmployee(keptEmp, legacyId) || WfServerSwitch.sameEmployee(keptEmp, employeeCode));

  /// The local databases of the app (every table, unsent records included).
  static const databases = ['employee_portal.db', 'attendance_app.db', 'offline_queue.db'];

  static bool _running = false;

  /// [message]: shown in "Signed out on this phone" (forced sign-out: taken over / revoked / admin);
  /// null = normal Logout.
  /// [tellServer]: normal Logout — upload everything, ask if something is left, then
  /// POST /auth/sign-out { pending }.
  /// [reason]: set for every AUTOMATIC sign-out (server session end, command, pending flag) — logged
  /// and kept in [kLastAutoSignOut] (survives the wipe) so a sign-out nobody asked for can be traced.
  static Future<void> signOutAndWipe({String? message, bool tellServer = false, bool askUnsent = true, String? reason}) async {
    if (_running) return;
    _running = true;
    if (reason != null) {
      debugPrint('🚪 [SIGN-OUT] automatic: $reason');
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(kLastAutoSignOut, jsonEncode({'reason': reason, 'at': DateTime.now().toUtc().toIso8601String()}));
      } catch (_) {}
    }
    var kept = 0, keptRecords = 0, lostRecords = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = await WfAuth.token();
      final employeeId = await _employeeId(prefs);

      // 0. taken over / revoked: stop tracking at once (records made before still count)
      if (message != null && !tellServer) {
        await _quiet(() => BackgroundTracker().clockOut());
        await _quiet(() => LocationBulkTracker.instance.stopWithoutSending());
      }

      // 1. upload everything waiting, with the current token (§19.8)
      if (tellServer) _progress('Sending your data…');
      await _quiet(() => WfOutbox.syncAll());
      var pending = await WfOutbox.pendingCounts();
      // Owner (17 Oct): a sign-out from the company sends ALL unsent data first — two more tries
      // a few seconds apart before anything is left for the send-only pass
      for (var i = 0; tellServer && !askUnsent && i < 2 && WfOutbox.total(pending) > 0; i++) {
        await Future.delayed(const Duration(seconds: 4));
        await _quiet(() => WfOutbox.syncAll());
        pending = await WfOutbox.pendingCounts();
      }
      if (tellServer) _closeProgress();
      while (tellServer && askUnsent && WfOutbox.total(pending) > 0) {
        final choice = await _askUnsent(WfOutbox.signOutTotal(pending), await WfOutbox.notKeptAtSignOut());   // same number as the sync card
        if (choice == null) return;                 // the employee closed the question: stay signed in
        if (choice == 'anyway') break;
        _progress('Sending your data…');
        await _quiet(() => WfOutbox.syncAll());
        pending = await WfOutbox.pendingCounts();
        _closeProgress();
      }

      // 2. end the session on the server, telling it what is still on the phone
      if (tellServer) {
        if (WfOutbox.total(pending) == 0) {
          try { await LogoutApiService.postLogout(prefs); } catch (_) {}   // queued when offline
        } else if (token != null) {
          await WfAuth.signOut(withToken: token, pending: pending);       // offline: the store's last call ends it
        }
      }

      // 3. what is still unsent stays, encrypted, with this employee's (send-only) token
      if (WfOutbox.total(pending) > 0 && token != null && employeeId != null) {
        // Phase 0 (audit E2): only what the store can keep is announced as "will be sent"
        final notKept = await WfOutbox.notKeptAtSignOut();
        kept = await WfOutbox.keepUnsent(employeeId, token);
        keptRecords = (WfOutbox.total(pending) - notKept).clamp(0, WfOutbox.total(pending));
        lostRecords = WfOutbox.total(pending) - keptRecords;
      } else {
        lostRecords = WfOutbox.total(pending);   // nothing can keep them (no token / employee)
      }

      // 4. stop tracking and every background job; cancel scheduled notifications (no clock-out is sent)
      await _quiet(() => BackgroundTracker().clockOut());
      await _quiet(() => LocationBulkTracker.instance.stopWithoutSending());
      await _quiet(() => WfLive.instance.stop());   // v10.3
      await _quiet(() => FlutterForegroundTask.stopService());
      await _quiet(() => FlutterLocalNotificationsPlugin().cancelAll());
      // Security (15 Oct): native alarms (interval selfies, shift end, overtime) + location/OT services.
      // (Workmanager is not used in the Dart code — nothing to cancel there.)
      if (Platform.isAndroid) {
        await _quiet(() => const MethodChannel('com.metaxperts.GPS_Workforce_Monitor/location_monitor')
            .invokeMethod('cancelAllScheduled'));
      }
      if (FcmService.isRegistered) await _quiet(() => FcmService.instance.onLogout());

      // 5. secure storage: the token and any saved sign-in secrets (the unsent-records stores stay)
      await WfAuth.clearAll();
      await _quiet(() => WfHealthTrigger.clear());   // v10.12 (P3): next sign-in is a first sign-in (per user)
      WfVault.forget();   // v10.6 (audit 3): the media key is gone with the secure store (clearAll)

      // 6. SharedPreferences: everything except keepKeys (v10.5: a pending server sign-out is kept in
      //    secure storage by LogoutApiService, never here)
      for (final k in prefs.getKeys().toList()) {
        if (!keepKeys.contains(k)) await prefs.remove(k);
      }

      // 6b. owner (17 Oct): the kept copies of the employee's server data
      await _quiet(() => WfReadCache.clear());

      // 7. the local databases (their unsent rows were uploaded or copied into the store in 1–3) (attendance, locations, breaks, events, selfie queue, offline queues …)
      await DBHelper.closeForWipe();
      for (final name in databases) {
        await _quiet(() async => deleteDatabase(p.join(await getDatabasesPath(), name)));
      }
      await _quiet(() async {   // Security (15 Oct): leftovers of the encryption migration
        await for (final f in Directory(await getDatabasesPath()).list()) {
          if (f is File && p.basename(f.path).startsWith('${DBHelper.dbName}.')) await f.delete();
        }
      });
      await _quiet(() => DBHelper.deleteDbKey());   // Security (15 Oct): the DB encryption key goes with the DB

      // 8. files: temp folder (chat / comment / task downloads, voice notes, temp images),
      //    stored selfies and the image cache
      await _quiet(() async => _emptyDir(await getTemporaryDirectory()));
      await _quiet(() async {
        final docs = await getApplicationDocumentsDirectory();
        final selfies = Directory(p.join(docs.path, 'selfies'));
        if (await selfies.exists()) await selfies.delete(recursive: true);
        await WfFieldOps.deleteQueue();
        await WfBreaks.deleteFiles();
        await WfVisitActions.deleteFiles();   // v10.5: queued break selfies and visit photos
        final nq = await WfApi.nativeQueueDir();   // v10.6: the native event queue (captured in step 3)
        if (await nq.exists()) await nq.delete(recursive: true);   // v10.0: Field Operations items, break / visit files: their records were captured in step 3
        await for (final f in docs.list()) {
          if (f is File && p.basename(f.path).startsWith('selfie_pending_')) await f.delete();
        }
      });
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();

      // 9. memory: counters, caches and every GetX controller, then the permanent ones again
      WfApi.resetMemory();
      WfPolicy.snapshot = null;   // 26 Oct (stale-data audit): no previous company's rules in memory
      resetEmployeeGlobals();   // v10.5
      BatteryLifecycleWatcher.stopCurrent();   // v10.5
      WfMyPhoto.photo.value = null;   // owner 16 Oct: never the previous employee's photo
      WfInbox.unread.value = 0;
      WfTasks.unreadChats.value = 0;
      // 26 Oct (stale-data audit): nothing of the previous person stays in memory
      WfTasks.unreadTaskNotifications.value = 0;
      TaskDetailScreen.clearCache();
      ChatThreadScreen.clearImageCache();
      WfFieldOps.resetMemory();
      WfFoStock.resetMemory();
      WfTimekeeper.resetMemory();
      WfTasks.enabled.value = false;
      await Get.deleteAll(force: true);
      registerAppBindings();
    } finally {
      _running = false;
    }

    // 10. the company-code screen, with the server's message for a forced sign-out;
    //     the background sender starts uploading the kept records whenever there is internet
    // owner 16 Oct: the sign-in screen of the same company (employee code + password); the
    // company-code screen only when no company is kept ("Switch company" on the sign-in screen)
    // D-147: the email sign-in screen (the old-ID path is a link on it)
    Get.offAll(() => const LoginScreen());
    WfOutbox.startSender();
    if (message != null) {
      final more = (kept > 0 && keptRecords > 0
              // E2E 21 Nov: it said "when you're online" while online — after a forced sign-out they
              // go once you sign in again (WfOutbox sends them with that sign-in)
              ? '\n\n$keptRecords record${keptRecords == 1 ? ' is' : 's are'} kept on this phone and will be sent after you sign in again.'
              : '') +
          // Phase 0 (audit E2): never silent about records the sign-out could not keep
          (lostRecords > 0
              ? '\n\n$lostRecords record${lostRecords == 1 ? '' : 's'} could not be kept on this phone and ${lostRecords == 1 ? 'was' : 'were'} deleted.'
              : '');
      Future.delayed(const Duration(milliseconds: 400), () {
        OwnedDialog.show<void>(null, builder: (ctx) => AppDialog(
          icon: Icons.logout_rounded,
          tone: ChipTone.warning,
          title: 'Signed out on this phone',
          message: '$message$more',
          actions: [AppButton(label: 'OK', height: 48, onPressed: () => closeOwnRoute<void>(ctx))],
        ));
      });
    }
  }

  /// The employee whose records these are (from /config, else the sign-in data).
  static Future<String?> _employeeId(SharedPreferences prefs) async {
    try {
      final cfg = await WfConfig.cached();
      final e = cfg?['employee'];
      if (e is Map && e['id'] != null) return '${e['id']}';
    } catch (_) {}
    final v = prefs.getString('wf_employee_id') ?? prefs.get('emp_id') ?? prefs.get(prefUserId);
    return v == null || '$v'.isEmpty ? null : '$v';
  }

  // Phase 0 (17 Oct audit, "UI stuck"): the progress popup is closed by its own route. Get.back()
  // only hid a visible toast (e.g. "signed out" from the drawer), so "Sending your data…" stayed
  // on screen and could not be dismissed.
  static OwnedDialog<void>? _progressDialog;

  static void _progress(String text) {
    _closeProgress();
    _progressDialog = OwnedDialog.show<void>(null,
        builder: (_) => PopScope(canPop: false, child: AlertDialog(content: Row(children: [
              const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 16),
              Expanded(child: Text(text)),
            ]))));
  }

  static void _closeProgress() {
    _progressDialog?.close();
    _progressDialog = null;
  }

  /// 'retry' | 'anyway' | null (closed: stay signed in).
  ///
  /// Phase 0 (17 Oct audit E1/E2): honest about what a sign-out can keep. [notKept] of the [n]
  /// records (visit results, vehicle forms …) can be sent only while signed in — the sign-out
  /// deletes them, so the employee is told before choosing. The buttons close this dialog by its
  /// own route (Get.back() only hid a visible toast, so a tap was lost).
  static Future<String?> _askUnsent(int n, [int notKept = 0]) async {
    final d = OwnedDialog.show<String>(null, builder: (ctx) => Dialog(
          backgroundColor: AppColors.cardBg,
          surfaceTintColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 22),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28),
            side: BorderSide(color: AppColors.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
            // scrolls on a small phone / large text instead of overflowing
            child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              IconTile(icon: Icons.cloud_off_rounded, color: AppColors.warning, background: AppColors.warningBg, size: 56),
              const SizedBox(height: 12),
              Text('Not everything is sent',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary)),
              const SizedBox(height: 8),
              Text(unsentText(n, notKept), style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary)),
              const SizedBox(height: 16),
              // owner (20 Oct): "Send now" first; "Sign out anyway" is the least prominent choice
              SizedBox(
                width: double.infinity,
                child: AppButton(label: 'Send now', icon: Icons.sync_rounded, height: 48, onPressed: () => closeOwnRoute<String>(ctx, 'retry')),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: AppButton(label: 'Cancel', kind: AppButtonKind.secondary, height: 48, onPressed: () => closeOwnRoute<String>(ctx)),
              ),
              const SizedBox(height: 4),
              Center(
                child: TextButton(
                  onPressed: () => closeOwnRoute<String>(ctx, 'anyway'),
                  child: Text('Sign out anyway', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                ),
              ),
            ])),
          ),
        ));
    return d == null ? null : await d.result;
  }

  /// Pure (Phase 0, audit E2): what the unsent-records question says. [notKept] of [n] cannot be
  /// kept by a sign-out (their routes are not send-only) and are deleted with the phone's data.
  static String unsentText(int n, int notKept) {
    final k = notKept.clamp(0, n);
    String recs(int x) => '$x record${x == 1 ? '' : 's'}';
    // owner (20 Oct): the wording of the unsent-records warning
    final head = '${recs(n)} ${n == 1 ? "hasn't" : "haven't"} been sent yet. Connect to the internet and wait for '
        '${n == 1 ? 'it' : 'them'} to send before signing out.\n\n';
    if (k == 0) {
      return '${head}If you sign out anyway, ${n == 1 ? 'it stays' : 'they stay'} on this phone (encrypted) and '
          '${n == 1 ? 'is' : 'are'} sent automatically when it is online.';
    }
    final kept = n - k;
    return '$head${kept > 0 ? 'If you sign out anyway, ${recs(kept)} stay on this phone (encrypted) and are sent automatically when it is online. ' : ''}'
        '${recs(k)} (visit results or vehicle forms) can be sent only while you are signed in: '
        '${k == 1 ? 'it is' : 'they are'} deleted if you sign out now.';
  }

  static Future<void> _emptyDir(Directory d) async {
    if (!await d.exists()) return;
    await for (final e in d.list()) {
      try { await e.delete(recursive: true); } catch (_) {}
    }
  }

  static Future<void> _quiet(Future<dynamic> Function() f) async {
    try { await f(); } catch (e) { debugPrint('⚠️ [WIPE] $e'); }
  }
}
