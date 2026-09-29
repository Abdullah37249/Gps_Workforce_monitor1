//
// import '../../AppColors.dart';
// import 'package:flutter/material.dart';
import '../../ui/app_ui.dart';
// import 'package:get/get.dart';
// import 'package:permission_handler/permission_handler.dart';
// import '../../constants.dart';
//
// class LocationScreen extends StatelessWidget {
//   final VoidCallback? onNext;
//
//   const LocationScreen({super.key, this.onNext});
//
//   @override
//   Widget build(BuildContext context) {
//     return Scaffold(
//       body: Stack(
//         children: [
//           // ── Full-screen gradient background ──────────────────────────
//           Container(
//             decoration: const BoxDecoration(
//               gradient: LinearGradient(
//                 colors: [AppColors.cyan, AppColors.greenTeal],
//                 begin: Alignment.topLeft,
//                 end: Alignment.bottomRight,
//               ),
//             ),
//           ),
//
//           // ── Subtle circle decorations on background ──────────────────
//           Positioned(
//             top: -80,
//             left: -80,
//             child: Container(
//               width: 260,
//               height: 260,
//               decoration: BoxDecoration(
//                 shape: BoxShape.circle,
//                 color: Colors.white.withOpacity(0.07),
//               ),
//             ),
//           ),
//           Positioned(
//             bottom: 60,
//             right: -60,
//             child: Container(
//               width: 200,
//               height: 200,
//               decoration: BoxDecoration(
//                 shape: BoxShape.circle,
//                 color: Colors.white.withOpacity(0.06),
//               ),
//             ),
//           ),
//           Positioned(
//             top: 160,
//             right: 30,
//             child: Container(
//               width: 60,
//               height: 60,
//               decoration: BoxDecoration(
//                 shape: BoxShape.circle,
//                 color: Colors.white.withOpacity(0.10),
//               ),
//             ),
//           ),
//
//           // ── Main content ─────────────────────────────────────────────
//           SafeArea(
//             child: Column(
//               children: [
//                 // ── Top header area ─────────────────────────────────
//                 Expanded(
//                   flex: 3,
//                   child: Column(
//                     crossAxisAlignment: CrossAxisAlignment.stretch,
//                     children: [
//                       // ── Icon + Title centered in gradient area ───
//                       Expanded(
//                         child: Column(
//                           mainAxisAlignment: MainAxisAlignment.center,
//                           children: [
//                             Container(
//                               padding: const EdgeInsets.all(28),
//                               decoration: BoxDecoration(
//                                 color: Colors.white.withOpacity(0.20),
//                                 shape: BoxShape.circle,
//                                 border: Border.all(
//                                     color: Colors.white.withOpacity(0.40),
//                                     width: 2.5),
//                                 boxShadow: [
//                                   BoxShadow(
//                                     color: Colors.black.withOpacity(0.12),
//                                     blurRadius: 24,
//                                     offset: const Offset(0, 10),
//                                   ),
//                                 ],
//                               ),
//                               child: const Icon(
//                                 Icons.location_on_rounded,
//                                 size: 64,
//                                 color: Colors.white,
//                               ),
//                             ),
//                             const SizedBox(height: 20),
//                             const Text(
//                               'Location Permission',
//                               style: TextStyle(
//                                 fontSize: 25,
//                                 fontWeight: FontWeight.w700,
//                                 color: Colors.white,
//                                 letterSpacing: 0.2,
//                               ),
//                             ),
//                             const SizedBox(height: 4),
//                             Text(
//                               'Grant access to continue',
//                               style: TextStyle(
//                                 fontSize: 13,
//                                 color: Colors.white.withOpacity(0.75),
//                                 fontWeight: FontWeight.w400,
//                               ),
//                             ),
//                           ],
//                         ),
//                       ),
//                     ],
//                   ),
//                 ),
//
//                 // ── White bottom sheet card ─────────────────────────
//                 Expanded(
//                   flex: 4,
//                   child: Container(
//                     width: double.infinity,
//                     decoration: const BoxDecoration(
//                       color: Colors.white,
//                       borderRadius:
//                       BorderRadius.vertical(top: Radius.circular(32)),
//                     ),
//                     child: SingleChildScrollView(
//                       padding: const EdgeInsets.fromLTRB(28, 32, 28, 24),
//                       child: Column(
//                         crossAxisAlignment: CrossAxisAlignment.center,
//                         children: [
//                           const Text(
//                             'Allow Location Access',
//                             style: TextStyle(
//                               fontSize: 22,
//                               fontWeight: FontWeight.w800,
//                               color: AppColors.textPrimary,
//                             ),
//                           ),
//                           const SizedBox(height: 6),
//
//                           // ── Accent divider ──────────────────────────
//                           Container(
//                             width: 32,
//                             height: 3,
//                             decoration: BoxDecoration(
//                               color: AppColors.cyan,
//                               borderRadius: BorderRadius.circular(2),
//                             ),
//                           ),
//
//                           const SizedBox(height: 14),
//
//                           Center(
//                             child: Text(
//                               'This app collects location data to enable tracking even when the app is closed.',
//                               textAlign: TextAlign.center, // text bhi center align ho jaye
//                               style: TextStyle(
//                                 fontSize: 14,
//                                 color: AppColors.textSecondary.withOpacity(0.8),
//                                 height: 1.6,
//                               ),
//                             ),
//                           ),
//
//                            SizedBox(height: 36),
//
//                           // ── Allow Button ────────────────────────────
//                           SizedBox(
//                             width: double.infinity,
//                             height: 54,
//                             child: DecoratedBox(
//                               decoration: BoxDecoration(
//                                 gradient: AppColors.brandGradient,
//                                 borderRadius: BorderRadius.circular(14),
//                                 boxShadow: [
//                                   BoxShadow(
//                                     color: AppColors.cyan.withOpacity(0.40),
//                                     blurRadius: 18,
//                                     offset: const Offset(0, 6),
//                                   ),
//                                 ],
//                               ),
//                               child: ElevatedButton(
//                                 onPressed: () async {
//                                   PermissionStatus status =
//                                   await Permission.location.request();
//                                   if (status.isGranted) {
//                                     PermissionStatus always =
//                                     await Permission.locationAlways
//                                         .request();
//                                     if (always.isGranted) {
//                                       onNext?.call();
//                                     }
//                                   } else {
//                                     Get.snackbar(
//                                       'Permission Required',
//                                       'Location permission is required.',
//                                       snackPosition: SnackPosition.BOTTOM,
//                                       backgroundColor: AppColors.error,
//                                       colorText: Colors.white,
//                                     );
//                                   }
//                                 },
//                                 style: ElevatedButton.styleFrom(
//                                   backgroundColor: Colors.transparent,
//                                   shadowColor: Colors.transparent,
//                                   foregroundColor: Colors.white,
//                                   shape: RoundedRectangleBorder(
//                                     borderRadius: BorderRadius.circular(14),
//                                   ),
//                                 ),
//                                 child: const Row(
//                                   mainAxisAlignment: MainAxisAlignment.center,
//                                   children: [
//                                     Text(
//                                       'Allow',
//                                       style: TextStyle(
//                                         fontSize: 16,
//                                         fontWeight: FontWeight.w700,
//                                         letterSpacing: 0.3,
//                                       ),
//                                     ),
//                                     SizedBox(width: 8),
//                                     Icon(Icons.arrow_forward_rounded, size: 18),
//                                   ],
//                                 ),
//                               ),
//                             ),
//                           ),
//
//                           const SizedBox(height: 16),
//
//                           // ── Footer ───────────────────────────────────
//                           Row(
//                             mainAxisAlignment: MainAxisAlignment.center,
//                             children: [
//                               Icon(Icons.lock_outline_rounded,
//                                   size: 12,
//                                   color:
//                                   AppColors.textSecondary.withOpacity(0.5)),
//                               const SizedBox(width: 5),
//                               Text(
//                                 'Secured & Encrypted Connection',
//                                 style: TextStyle(
//                                   fontSize: 11,
//                                   color:
//                                   AppColors.textSecondary.withOpacity(0.5),
//                                 ),
//                               ),
//                             ],
//                           ),
//                         ],
//                       ),
//                     ),
//                   ),
//                 ),
//               ],
//             ),
//           ),
//         ],
//       ),
//     );
//   }
// }


///responsive
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../AppColors.dart';
import '../../constants.dart';

class LocationScreen extends StatelessWidget {
  final VoidCallback? onNext;

  const LocationScreen({super.key, this.onNext});

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isSmallScreen = size.height < 680;

    return Scaffold(
      backgroundColor: AppColors.surface,
      body: Column(
        children: [
          const AppBanner(
            eyebrow: 'Permissions · Location',
            title: 'Location access',
            subtitle: 'Verifies attendance location and on-duty route',
          ),
          Expanded(
            child: Transform.translate(
              offset: const Offset(0, -36),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                  child: Container(
                    width: double.infinity,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(40),
                      ),
                    ),
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        28,
                        isSmallScreen ? 28 : 36,
                        28,
                        32,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Text(
                            'Allow Location Access',
                            style: TextStyle(
                              fontSize: isSmallScreen ? 21 : 23,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Professional icon (replaces the thin accent line)
                          Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: AppColors.tealSurface,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: AppColors.tealTint, width: 1.5),
                            ),
                            child: Icon(Icons.location_on_rounded, size: 28, color: AppColors.tealLight),
                          ),

                          const SizedBox(height: 20),

                          // Improved Description
                          Text(
                            'This app needs location access to track attendance and monitor workforce movement even when the app is in background.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14.5,
                              height: 1.65,
                              color: AppColors.textSecondary.withOpacity(0.85),
                            ),
                          ),

                          const SizedBox(height: 40),

                          // Allow Button
                          SizedBox(
                            width: double.infinity,
                            height: 56,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: AppColors.brandGradient,
                                borderRadius: BorderRadius.circular(16),
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.cyan.withOpacity(0.45),
                                    blurRadius: 22,
                                    offset: const Offset(0, 8),
                                  ),
                                ],
                              ),
                              child: ElevatedButton(
                                onPressed: () async {
                                  // First request regular location
                                  PermissionStatus status = await Permission.location.request();

                                  if (status.isGranted) {
                                    // Then request "Always" permission (important for background tracking)
                                    PermissionStatus alwaysStatus =
                                    await Permission.locationAlways.request();

                                    if (alwaysStatus.isGranted) {
                                      onNext?.call();
                                    } else if (alwaysStatus.isPermanentlyDenied) {
                                      Get.snackbar(
                                        'Permission denied',
                                        'Please allow "Always" location from Settings.',
                                        snackPosition: SnackPosition.BOTTOM,
                                        backgroundColor: AppColors.error,
                                        colorText: Colors.white,
                                        duration: const Duration(seconds: 4),
                                      );
                                      await openAppSettings();
                                    }
                                  } else {
                                    Get.snackbar(
                                      'Permission required',
                                      'Location access is required for tracking.',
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
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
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
    );
  }
}