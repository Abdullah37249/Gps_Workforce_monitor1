import '../Services/wf_consent.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../Services/wf_ui_stuck.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../constants.dart';
import '../Services/wf_api.dart';
import '../Services/wf_wipe.dart';
import '../Services/battery_sync.dart';
import '../Services/attendance_sync_service.dart';
import '../Services/wf_sync_scheduler.dart';

import '../ui/app_toast.dart';
import '../ui/app_ui.dart';
/// The ONE consent of the app (owner ruling D-86, Mobile API §10), asked right
/// after sign-in, before the employee enters the app.
///
/// Flow:
/// 1. [show] is called right after a successful sign-in. When the server said
///    `consentRequired: false` (the current notice was already accepted), it
///    calls [onConsentGranted] at once.
/// 2. Otherwise it loads the notice from the server (`GET /consent`: version,
///    English and Arabic text — it covers location AND selfies) and shows it.
///    The dialog cannot be dismissed.
///      - "I Agree"  -> `POST /consent {accepted: true}`. Only when the server
///                      confirms does the app continue ([onConsentGranted]).
///                      On failure the employee can try again.
///      - "Decline"  -> a final warning:
///           - "I Agree"   -> same as above.
///           - "Exit App"  -> `POST /consent {accepted: false}` (the server
///                            records the refusal and ends the sign-in), the
///                            token is removed and the app returns to the
///                            Company Code screen.
///
/// The server refuses every other call (clock-in, clock-out, points, events,
/// selfies, heartbeat) with 409 CONSENT_REQUIRED until the notice is accepted,
/// so nothing can be recorded without consent.
const String prefLocationConsentGiven = 'location_consent_given';

class LocationConsentDialog {
  LocationConsentDialog._();

  /// Work-Force finding #2: ONE notice at a time. The sign-in path and the 409 path both call
  /// [show]; a second call while one is up (or loading) waits for that one's answer instead of
  /// opening another (EMP-0009 accepted twice, 2 s apart, from two dialogs).
  static bool _showing = false;
  static bool get isShowing => _showing;
  static final List<VoidCallback> _waiting = [];

  static void _granted() {
    _showing = false;
    final l = List<VoidCallback>.of(_waiting);
    _waiting.clear();
    for (final f in l) {
      try { f(); } catch (_) {}
    }
  }

  static void _closed() {
    _showing = false;
    _waiting.clear();
  }

  /// After "I Agree": the calls held back while consent was outstanding go out ONCE — /config,
  /// the server verification and the queues — instead of each owner retrying on its own.
  static DateTime? _afterAcceptedAt;
  static void _afterAccepted() {
    final now = DateTime.now();
    if (_afterAcceptedAt != null && now.difference(_afterAcceptedAt!) < const Duration(seconds: 5)) return;   // once per answer
    _afterAcceptedAt = now;
    // v10.5 (audit LOW): /config is read again now — before consent it was held back, so Home
    // started with default shift / geofence values. Then the verification and the queues, once.
    unawaited(() async {
      try { await WfConfig.load(force: true); } catch (_) {}
      unawaited(AttendanceSyncService.instance.verify());
      unawaited(WfSyncScheduler.runNow('consent'));
    }());
  }

  static Future<void> show(
    BuildContext context, {
    required VoidCallback onConsentGranted,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    // v10.5 (audit 8): the employee counts as signed in on this phone only once the notice is
    // accepted (before, sign-in set it first, so a killed app opened Home without consent)
    final VoidCallback inner = onConsentGranted;
    onConsentGranted = () {
      prefs.setBool(prefIsAuthenticated, true);
      // v10.5: battery events for the employee who just signed in
      BatteryLifecycleWatcher.startFor(
          empId: prefs.getString('wf_employee_code') ?? '${prefs.get('emp_id') ?? ''}',
          empName: prefs.getString(prefUserName) ?? '',
          companyCode: prefs.getString(prefCompanyCode) ?? '');
      _afterAccepted();
      inner();
    };
    // Set by sign-in from the server's answer (consentRequired).
    final required = prefs.getBool('wf_consent_required') ?? true;
    if (!required) {
      await prefs.setBool(prefLocationConsentGiven, true);
      onConsentGranted();
      return;
    }

    if (_showing) {   // one notice at a time: this caller continues when that one is accepted
      _waiting.add(onConsentGranted);
      return;
    }
    _showing = true;
    _waiting.add(onConsentGranted);
    final notice = await WfApi.consentNotice();
    if (notice == null) {
      _closed();
      AppToast.getSnackbar('No connection', 'Could not load the consent notice. Check the internet and sign in again.',
          snackPosition: SnackPosition.BOTTOM);
      return; // stay on the sign-in screen
    }
    if (notice['accepted'] == true) {
      await _markAccepted(prefs);
      _granted();
      return;
    }

    if (!context.mounted) {
      _closed();
      return;
    }
    _showNotice(context, notice, onConsentGranted: _granted);
    unawaited(WfApi.consentShown('${notice['version'] ?? ''}'));
  }

  static String _text(Map<String, dynamic> notice) {
    final ar = Get.locale?.languageCode == 'ar';
    final t = (ar ? notice['textAr'] : notice['text']) ?? notice['text'] ?? '';
    return t.toString();
  }

  // ── Step 1: the notice ────────────────────────────────────────────────────
  static void _showNotice(
    BuildContext context,
    Map<String, dynamic> notice, {
    required VoidCallback onConsentGranted,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        bool busy = false;
        return StatefulBuilder(builder: (ctx, setState) {
          return PopScope(
            canPop: false,
            child: AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: AppColors.divider)),
              title: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IconTile(icon: Icons.location_on_rounded, size: 56),
                  SizedBox(height: 12),
                  Text('Location and selfie consent'),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(_text(notice), style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary)),
                  // v10.10 (owner point 11): shown while the company has the "UI stuck" report on
                  if (WfUiStuck.enabled && !_text(notice).toLowerCase().contains('seems stuck')) ...[   // §28: the server's notice says it from 2026-10-09
                    const SizedBox(height: 12),
                    Text(WfUiStuck.consentNote, style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.textSecondary)),
                  ],
                ]),
              ),
              actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              actions: [
                Row(children: [
                  Expanded(child: TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: const StadiumBorder(), backgroundColor: AppColors.cardBg, side: BorderSide(color: AppColors.border), foregroundColor: AppColors.textPrimary, textStyle: const TextStyle(fontWeight: FontWeight.w700)),
                  onPressed: busy
                      ? null
                      : () {
                          Navigator.of(dialogContext).pop();
                          _showFinalWarning(context, notice, onConsentGranted: onConsentGranted);
                        },
                  child: const Text('Decline'),
                )),
                  const SizedBox(width: 10),
                  Expanded(child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.tealLight,
                    foregroundColor: Colors.white,
                    shape: const StadiumBorder(),
                    minimumSize: const Size.fromHeight(48),
                    elevation: 0,
                    textStyle: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() => busy = true);
                          final ok = await _accept(notice);
                          if (!ok) {
                            if (!dialogContext.mounted) return;   // v10.5: the dialog may be closed by now
                            setState(() => busy = false);
                            return;
                          }
                          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                          onConsentGranted();
                        },
                  child: busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('I Agree'),
                )),
                ]),
              ],
            ),
          );
        });
      },
    );
  }

  // ── Step 2: final warning (after "Decline") ───────────────────────────────
  static void _showFinalWarning(
    BuildContext context,
    Map<String, dynamic> notice, {
    required VoidCallback onConsentGranted,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        bool busy = false;
        return StatefulBuilder(builder: (ctx, setState) {
          return PopScope(
            canPop: false,
            child: AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: AppColors.divider)),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IconTile(icon: Icons.warning_amber_rounded, color: AppColors.warning, background: AppColors.warningBg, size: 56),
                  const SizedBox(height: 12),
                  const Text('Consent required'),
                ],
              ),
              content: Text(
                'This app cannot be used without your consent. If you exit, you are '
                'signed out; ask HR how your attendance will be recorded.\n\n'
                'Do you want to agree now, or exit?',
                style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary),
              ),
              actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              actions: [
                Row(children: [
                  Expanded(child: TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: const StadiumBorder(), backgroundColor: AppColors.error, foregroundColor: Colors.white, textStyle: const TextStyle(fontWeight: FontWeight.w700)),
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() => busy = true);
                          await _refuse(notice);
                          _closed();
                          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                          // v10.5 (audit 8, D-86): refusing signs out — everything of the employee
                          // leaves the phone (also when refused later, during a shift)
                          await WfWipe.signOutAndWipe(message: 'You declined the notice, so you were signed out.');
                        },
                  child: const Text('Exit App'),
                )),
                  const SizedBox(width: 10),
                  Expanded(child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.tealLight,
                    foregroundColor: Colors.white,
                    shape: const StadiumBorder(),
                    minimumSize: const Size.fromHeight(48),
                    elevation: 0,
                    textStyle: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() => busy = true);
                          final ok = await _accept(notice);
                          if (!ok) {
                            if (!dialogContext.mounted) return;   // v10.5: the dialog may be closed by now
                            setState(() => busy = false);
                            return;
                          }
                          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                          onConsentGranted();
                        },
                  child: const Text('I Agree'),
                )),
                ]),
              ],
            ),
          );
        });
      },
    );
  }

  /// POST /consent {accepted: true}; true only when the server recorded it.
  static Future<bool> _accept(Map<String, dynamic> notice) async {
    final ok = await WfApi.answerConsent(notice['version'].toString(), true);
    if (ok) {
      await _markAccepted(await SharedPreferences.getInstance());
    } else {
      AppToast.getSnackbar('Not saved', 'Your answer could not reach the server. Check the internet and tap "I Agree" again.',
          snackPosition: SnackPosition.BOTTOM);
    }
    return ok;
  }

  /// POST /consent {accepted: false}: the server records it and ends the sign-in.
  /// Audit (15 Oct): the token is NOT removed here — WfWipe needs it to keep the unsent
  /// records (step 3) and clears it itself (step 5), also when offline.
  static Future<void> _refuse(Map<String, dynamic> notice) async {
    await WfApi.answerConsent(notice['version'].toString(), false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefLocationConsentGiven, false);
    await WfConsent.markRequired(prefs, true);   // v10.10 (D-86): nothing recorded until accepted (declined)
  }

  static Future<void> _markAccepted(SharedPreferences prefs) async {
    await prefs.setBool(prefLocationConsentGiven, true);
    // v10.10 (D-86): recording may start; anything recorded while it was outstanding is dropped
    await WfConsent.markAccepted(prefs);
  }
}
