import 'dart:async';



import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';
import 'camera_screen.dart';
import 'location_screen.dart';
import 'notification_screen.dart';

class PermissionsFlow extends StatefulWidget {
  const PermissionsFlow({super.key});

  @override
  State<PermissionsFlow> createState() => _PermissionsFlowState();
}

class _PermissionsFlowState extends State<PermissionsFlow> {
  int _currentIndex = 0;
  late PageController _pageController;

  static const int _pages = 3;   // v10.5: location, camera, notifications (the unused widget list is gone)

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _nextPage() {
    if (_currentIndex < _pages - 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    } else {
      // All permissions done, go to login
      Get.offAllNamed('/login');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          PageView(
            controller: _pageController,
            onPageChanged: (index) {
              setState(() {
                _currentIndex = index;
              });
            },
            children: [
              LocationScreen(onNext: _nextPage),
              CameraScreen(onNext: _nextPage),
              NotificationScreen(onNext: _nextPage),
            ],
          ),
        ],
      ),
    );
  }
}

/// Audit (15 Oct): a permanently denied permission can only be given in Settings — open them and,
/// when the employee comes back to the app, check again (true = given).
Future<bool> openSettingsAndRecheck(Permission permission) async {
  final back = Completer<void>();
  final listener = AppLifecycleListener(onResume: () {
    if (!back.isCompleted) back.complete();
  });
  try {
    if (!await openAppSettings()) return false;
    await back.future.timeout(const Duration(minutes: 10), onTimeout: () {});
    return await permission.status.isGranted;
  } finally {
    listener.dispose();
  }
}
