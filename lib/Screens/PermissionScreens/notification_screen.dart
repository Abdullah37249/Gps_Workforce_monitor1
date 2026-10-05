//
//
// import '../../AppColors.dart';
// import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';


///responsive
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../AppColors.dart';
import '../../ui/auth_flow.dart';
import '../../constants.dart';

import '../../ui/app_toast.dart';
class NotificationScreen extends StatelessWidget {
  final VoidCallback? onNext;

  const NotificationScreen({super.key, this.onNext});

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
            stepIndex: 3,
            title: 'Alerts',
            subtitle: 'Reminders and decisions without opening the app',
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
                            child: const Icon(Icons.notifications_active_rounded, size: 32, color: Colors.white),
                          ),

                          const SizedBox(height: 16),
                          Text(
                            'Stay up to date',
                            style: TextStyle(
                              fontSize: isSmallScreen ? 19 : 20,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 16),
                          
                          const PermissionReasons(items: [(Icons.task_alt_rounded, 'Task & request decisions'), (Icons.alarm_rounded, 'Selfie & break reminders'), (Icons.campaign_rounded, 'Company announcements')]),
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
                                  final status = await Permission.notification.request();

                                  if (status.isGranted) {
                                    onNext?.call();
                                  } else if (status.isPermanentlyDenied) {
                                    AppToast.getSnackbar(
                                      'Permission denied',
                                      'Please enable notifications from Settings.',
                                      snackPosition: SnackPosition.BOTTOM,
                                      backgroundColor: AppColors.error,
                                      colorText: Colors.white,
                                      duration: const Duration(seconds: 4),
                                    );
                                    await openAppSettings();
                                    onNext?.call();   // v10.5: never a dead end
                                  } else {
                                    AppToast.getSnackbar(
                                      'Notifications are off',
                                      'You can turn them on later in Settings. Continuing…',
                                      snackPosition: SnackPosition.BOTTOM,
                                      backgroundColor: AppColors.warning,
                                      colorText: Colors.white,
                                    );
                                    // v10.5 (audit HIGH): refusing notifications must not lock the
                                    // employee out of sign-in — continue without them
                                    onNext?.call();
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
                                      'Allow Notifications',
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