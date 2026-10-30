import '../../ui/app_ui.dart';
import '../../Services/wf_permission_request.dart';


///responsive
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../AppColors.dart';
import '../../ui/auth_flow.dart';
import '../../Services/background_location_permission.dart';

import '../../ui/app_toast.dart';
import 'permission_flow.dart';
class LocationScreen extends StatelessWidget {
  final VoidCallback? onNext;

  const LocationScreen({super.key, this.onNext});

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isSmallScreen = size.height < 680;

    return AuthBackdrop(
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          const AuthHero(
            stepIndex: 1,
            title: 'Location access',
            subtitle: 'Verifies attendance location and on-duty route',
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: AuthHero.gap),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 64),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: AppColors.cardBg,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: AppColors.divider),
                      boxShadow: AppUi.liftShadow,
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        28,
                        isSmallScreen ? 24 : 30,
                        24,
                        26,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // Professional icon (replaces the thin accent line)
                          Container(
                            width: 68,
                            height: 68,
                            decoration: BoxDecoration(
                              gradient: AppColors.brandGradient,
                              borderRadius: BorderRadius.circular(22),
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.bannerEnd.withOpacity(0.30),
                                  blurRadius: 18,
                                  spreadRadius: -6,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: const Icon(Icons.location_on_rounded, size: 32, color: Colors.white),
                          ),

                          const SizedBox(height: 16),
                          Text(
                            'Why we need your location',
                            style: TextStyle(
                              fontSize: isSmallScreen ? 19 : 20,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 16),
                          
                          // owner (19 Oct, MASVS privacy): the clocked-out line says what is still noted
                          const PermissionReasons(items: [(Icons.login_rounded, 'Clock-in & clock-out place'), (Icons.route_rounded, 'Route only while clocked in'), (Icons.location_off_rounded, 'Clocked out: only date, time and location access changes')]),
                          const SizedBox(height: 24),

                          // Allow Button
                          SizedBox(
                            width: double.infinity,
                            height: 56,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: AppColors.brandGradient,
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.bannerEnd.withOpacity(0.40),
                                    spreadRadius: -8,
                                    blurRadius: 22,
                                    offset: const Offset(0, 8),
                                  ),
                                ],
                              ),
                              child: ElevatedButton(
                                onPressed: () async {
                                  // First request regular location
                                  PermissionStatus status = await Permission.location.requestOnce();

                                  if (status.isGranted) {
                                    // v9.5: "Allow all the time" only when the company uses tracking,
                                    // after a clear explanation (BackgroundLocationPermission). Before
                                    // sign-in the company is not known yet: Home asks after sign-in.
                                    if (!await BackgroundLocationPermission.needed()) {
                                      onNext?.call();
                                      return;
                                    }
                                    final bool always = await BackgroundLocationPermission.ensure(force: true);
                                    final PermissionStatus alwaysStatus =
                                    always ? PermissionStatus.granted : await Permission.locationAlways.status;

                                    if (alwaysStatus.isGranted) {
                                      onNext?.call();
                                    } else if (alwaysStatus.isPermanentlyDenied) {
                                      AppToast.getSnackbar(
                                        'Permission denied',
                                        'Please allow "Always" location from Settings.',
                                        snackPosition: SnackPosition.BOTTOM,
                                        backgroundColor: AppColors.error,
                                        colorText: Colors.white,
                                        duration: const Duration(seconds: 4),
                                      );
                                      // Audit (15 Oct): checked again on return from Settings
                                      if (await openSettingsAndRecheck(Permission.locationAlways)) onNext?.call();
                                    } else {
                                      // Audit (15 Oct): plain denial was silent — say what to do
                                      AppToast.getSnackbar(
                                        'Permission required',
                                        defaultTargetPlatform == TargetPlatform.iOS   // iPhone test (30 Oct)
                                            ? 'Choose "Always" for location. Tap the button to try again.'
                                            : 'Choose "Allow all the time". Tap the button to try again.',
                                        snackPosition: SnackPosition.BOTTOM,
                                        backgroundColor: AppColors.warning,
                                        colorText: Colors.white,
                                      );
                                    }
                                  } else if (status.isPermanentlyDenied || status.isRestricted) {
                                    // Audit (15 Oct): the system no longer asks — only Settings can give it
                                    AppToast.getSnackbar(
                                      'Permission denied',
                                      'Please allow Location from Settings.',
                                      snackPosition: SnackPosition.BOTTOM,
                                      backgroundColor: AppColors.error,
                                      colorText: Colors.white,
                                      duration: const Duration(seconds: 4),
                                    );
                                    if (await openSettingsAndRecheck(Permission.location)) onNext?.call();
                                  } else {
                                    AppToast.getSnackbar(
                                      'Permission required',
                                      'Location access is required for tracking. Tap the button again and choose "Allow".',
                                      snackPosition: SnackPosition.BOTTOM,
                                      backgroundColor: AppColors.error,
                                      colorText: Colors.white,
                                    );
                                  }
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  shadowColor: Colors.transparent,
                                  foregroundColor: Colors.white,
                                  shape: const StadiumBorder(),
                                ),
                                child: const Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      'Allow Location Access',
                                      style: TextStyle(
                                        fontSize: 16.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.4,
                                      ),
                                    ),
                                    SizedBox(width: 10),
                                    Icon(Icons.arrow_forward_rounded, size: 20),
                                  ],
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(height: 20),

                          // Security Note
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.lock_outline_rounded,
                                size: 14,
                                color: AppColors.textSecondary.withOpacity(0.6),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Secured & encrypted',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: AppColors.textSecondary.withOpacity(0.6),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ));
  }
}