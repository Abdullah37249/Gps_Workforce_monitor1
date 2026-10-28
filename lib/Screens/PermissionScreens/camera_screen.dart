import '../../ui/app_ui.dart';
import '../../Services/wf_permission_request.dart';

////responsive
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../AppColors.dart';
import '../../ui/auth_flow.dart';

import '../../ui/app_toast.dart';
import 'permission_flow.dart';
class CameraScreen extends StatelessWidget {
  final VoidCallback? onNext;

  const CameraScreen({super.key, this.onNext});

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
            stepIndex: 2,
            title: 'Camera access',
            subtitle: 'Selfie verification and photo attachments',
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
                            child: const Icon(Icons.photo_camera_rounded, size: 32, color: Colors.white),
                          ),

                          const SizedBox(height: 16),
                          Text(
                            'Why we need your camera',
                            style: TextStyle(
                              fontSize: isSmallScreen ? 19 : 20,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 16),
                          
                          const PermissionReasons(items: [(Icons.face_rounded, 'Attendance selfie check'), (Icons.storefront_rounded, 'Shop and visit photos'), (Icons.attach_file_rounded, 'Photos on your requests')]),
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
                                  final status = await Permission.camera.requestOnce();

                                  if (status.isGranted) {
                                    onNext?.call();
                                  } else if (status.isPermanentlyDenied) {
                                    AppToast.getSnackbar(
                                      'Permission denied',
                                      'Please enable Camera permission from Settings.',
                                      snackPosition: SnackPosition.BOTTOM,
                                      backgroundColor: AppColors.error,
                                      colorText: Colors.white,
                                      duration: const Duration(seconds: 4),
                                    );
                                    // Audit (15 Oct): checked again on return from Settings
                                    if (await openSettingsAndRecheck(Permission.camera)) onNext?.call();
                                  } else {
                                    AppToast.getSnackbar(
                                      'Permission required',
                                      'Camera access is needed to continue. Tap the button again and choose "Allow".',
                                      snackPosition: SnackPosition.BOTTOM,
                                      backgroundColor: AppColors.warning,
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
                                      'Allow Camera Access',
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