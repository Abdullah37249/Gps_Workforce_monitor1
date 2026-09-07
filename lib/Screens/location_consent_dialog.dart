import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants.dart';
import '../AppColors.dart';

/// Handles the one-time "Location Consent" flow shown the first time a user
/// logs in.
///
/// Flow:
/// 1. [show] is called right after a successful login (before navigating to
///    the home screen). If consent was already given in a previous session,
///    it calls [onConsentGranted] immediately and does nothing else.
/// 2. Otherwise it shows the initial consent dialog with two buttons:
///      - "I Agree"        -> consent is persisted, [onConsentGranted] runs.
///      - "I Do Not Agree" -> a second (final warning) dialog is shown.
/// 3. The final warning dialog has two buttons:
///      - "I Agree"   -> same as agreeing above.
///      - "Exit App"  -> the user is sent back to the Company Code screen,
///                       since force-killing the app process isn't reliable
///                       (and isn't allowed at all on iOS).
///
/// Both dialogs are non-dismissible (no tap-outside-to-close, no back-button
/// dismiss) so the user can't bypass the consent decision.
const String prefLocationConsentGiven = 'location_consent_given';
class LocationConsentDialog {
  LocationConsentDialog._();

  static Future<void> show(
    BuildContext context, {
    required VoidCallback onConsentGranted,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final alreadyConsented = prefs.getBool(prefLocationConsentGiven) ?? false;

    if (alreadyConsented) {
      onConsentGranted();
      return;
    }

    if (!context.mounted) return;
    _showInitialDialog(context, onConsentGranted: onConsentGranted);
  }

  // ── Step 1: Initial consent dialog ────────────────────────────────────────
  static void _showInitialDialog(
    BuildContext context, {
    required VoidCallback onConsentGranted,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return PopScope(
          canPop: false,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Icon(Icons.location_on_rounded, color: AppColors.cyan),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('Location Consent', style: TextStyle(fontSize: 18)),
                ),
              ],
            ),
            content: const Text(
              "This app uses your device's GPS location to enable workforce "
              "monitoring during work hours. Your location data will be "
              "shared with your employer/organization for tracking "
              "work-related activity.\n\n"
              'By tapping "I Agree", you consent to allow this app to access '
              'and share your device location for GPS workforce monitoring '
              'purposes.',
              style: TextStyle(fontSize: 14, height: 1.4),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            actionsAlignment: MainAxisAlignment.spaceBetween,
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  _showFinalWarningDialog(context, onConsentGranted: onConsentGranted);
                },
                child: Text(
                  'I Do Not Agree',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.cyan,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  await _persistConsent();
                  Navigator.of(dialogContext).pop();
                  onConsentGranted();
                },
                child: const Text('I Agree'),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Step 2: Final warning dialog (shown after "I Do Not Agree") ───────────
  static void _showFinalWarningDialog(
    BuildContext context, {
    required VoidCallback onConsentGranted,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return PopScope(
          canPop: false,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(
                  child: Text('Consent Required', style: TextStyle(fontSize: 18)),
                ),
              ],
            ),
            content: const Text(
              'This app requires location access for GPS workforce '
              'monitoring, and cannot be used without your consent.\n\n'
              'Do you want to agree now, or exit the app?',
              style: TextStyle(fontSize: 14, height: 1.4),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            actionsAlignment: MainAxisAlignment.spaceBetween,
            actions: [
              TextButton(
                onPressed: () => _exitApp(dialogContext),
                child: const Text('Exit App', style: TextStyle(color: Colors.red)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.cyan,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  await _persistConsent();
                  Navigator.of(dialogContext).pop();
                  onConsentGranted();
                },
                child: const Text('I Agree'),
              ),
            ],
          ),
        );
      },
    );
  }

  static Future<void> _persistConsent() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefLocationConsentGiven, true);
  }

  /// "Exit App" -> send the user back to the Company Code screen.
  /// (Programmatically force-quitting the app is unreliable on Android and
  /// not permitted at all on iOS, so returning to the entry screen is the
  /// safe, cross-platform equivalent.)
  static void _exitApp(BuildContext dialogContext) {
    Navigator.of(dialogContext).pop();
    Get.offAllNamed(routeCodeScreen);
  }
}
