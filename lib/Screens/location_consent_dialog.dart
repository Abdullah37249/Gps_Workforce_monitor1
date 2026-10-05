import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';
import '../constants.dart';
import '../Services/wf_api.dart';
import '../Services/wf_auth.dart';
import '../Services/battery_sync.dart';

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
///           - "Not now"   -> v10.10 (spec X8): the dialog closes and the app
///                            stays usable, but clock-in is blocked
///                            ([ensureAccepted]) until the notice is accepted.
///
/// The server refuses every other call (clock-in, clock-out, points, events,
/// selfies, heartbeat) with 409 CONSENT_REQUIRED until the notice is accepted,
/// so nothing can be recorded without consent.
const String prefLocationConsentGiven = 'location_consent_given';

class LocationConsentDialog {
  LocationConsentDialog._();

  static Future<bool> show( // v10.10 (spec X8): false when the notice could not be loaded
    BuildContext context, {
    required VoidCallback onConsentGranted,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    // v10.5 (audit 8): the employee counts as signed in on this phone only once the notice is
    // accepted (before, sign-in set it first, so a killed app opened Home without consent)
    final VoidCallback inner = onConsentGranted;
    onConsentGranted = () {
      prefs.setBool(prefIsAuthenticated, true);
      // v10.5 (audit LOW): /config is read again now — before consent it answered 409, so Home
      // started with default shift / geofence values
      WfConfig.load(force: true);
      // v10.5: battery events for the employee who just signed in
      BatteryLifecycleWatcher.startFor(
          empId: prefs.getString('wf_employee_code') ?? '${prefs.get('emp_id') ?? ''}',
          empName: prefs.getString(prefUserName) ?? '',
          companyCode: prefs.getString(prefCompanyCode) ?? '');
      inner();
    };
    // Set by sign-in from the server's answer (consentRequired).
    final required = prefs.getBool('wf_consent_required') ?? true;
    if (!required) {
      await prefs.setBool(prefLocationConsentGiven, true);
      onConsentGranted();
      return true;
    }

    final notice = await WfApi.consentNotice();
    if (notice == null) {
      AppToast.getSnackbar('No connection', 'Could not load the consent notice. Check the internet and sign in again.',
          snackPosition: SnackPosition.BOTTOM);
      return false; // stay on the sign-in screen
    }
    if (notice['accepted'] == true) {
      await _markAccepted(prefs);
      onConsentGranted();
      return true;
    }

    if (!context.mounted) return false;
    _showNotice(context, notice, onConsentGranted: onConsentGranted);
    return true;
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
                child: Text(_text(notice), style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary)),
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
                  SizedBox(height: 12),
                  Text('Consent required'),
                ],
              ),
              content: Text(
                // v10.10 (spec X8)
                'Without your consent you cannot clock in. You can keep using the app '
                'and agree later — the notice will be shown again.\n\n'
                'Do you want to agree now?',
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
                          // v10.10 (spec X8): "Not now" — the dialog closes, the app stays usable,
                          // clock-in stays blocked (see [isAccepted]/[ensureAccepted]) until accepted.
                          // POST {accepted:false} is NOT sent here: the server ends the sign-in on it.
                          setState(() => busy = true);
                          await _notNow();
                          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                          onConsentGranted(); // enters the app; consent still not marked accepted
                        },
                  child: const Text('Not now'), // v10.10 (spec X8): was 'Exit App'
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
  /// The token is removed here too, so the app is signed out even when offline.
  // v10.10 (spec X8): no longer called by the dialog ("Not now" replaces "Exit App"); kept for a
  // future explicit "Withdraw consent" action.
  // ignore: unused_element
  static Future<void> _refuse(Map<String, dynamic> notice) async {
    await WfApi.answerConsent(notice['version'].toString(), false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefLocationConsentGiven, false);
    await prefs.setBool('wf_consent_required', true);
    await WfAuth.clearToken();
  }

  // v10.10 (spec X8): "Not now" keeps the employee signed in, consent stays pending.
  static Future<void> _notNow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefLocationConsentGiven, false);
    await prefs.setBool('wf_consent_required', true);
  }

  /// v10.10 (spec X8): true when the current notice was accepted on this phone.
  static Future<bool> isAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getBool(prefLocationConsentGiven) ?? false) &&
        !(prefs.getBool('wf_consent_required') ?? false);
  }

  /// v10.10 (spec X8): gate for clock-in. Returns true when consent is accepted;
  /// otherwise shows the notice again and returns true only if accepted now.
  static Future<bool> ensureAccepted(BuildContext context) async {
    if (await isAccepted()) return true;
    if (!context.mounted) return false;
    final done = Completer<bool>();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('wf_consent_required', true);
    if (!context.mounted) return false;
    final shown = await show(context, onConsentGranted: () async {
      if (!done.isCompleted) done.complete(await isAccepted());
    });
    if (!shown && !done.isCompleted) return false;
    return done.future;
  }

  static Future<void> _markAccepted(SharedPreferences prefs) async {
    await prefs.setBool(prefLocationConsentGiven, true);
    await prefs.setBool('wf_consent_required', false);
  }
}
