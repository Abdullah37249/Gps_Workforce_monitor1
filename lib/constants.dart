
///firebase
import 'package:flutter/material.dart';

// Colors
const kPrimaryColor = Colors.blue;
const kPrimaryLightColor = Colors.white;
final Color darkText = const Color(0xFF0F1F1B);
final Color subText = const Color(0xFF0F1F1B).withValues(alpha: 0.5);
final Color bgColor = const Color(0xFFF8F9FA);


// Shared Preferences Keys
const String prefCompanyCode = 'companyCode';
const String prefCompanyName = 'companyName';
const String prefWorkspaceName = 'workspaceName';
const String prefUserId = 'userId';
const String prefUserName = 'userName';
const String prefUserDesignation = 'userDesignation';
const String prefUserCity = 'userCity';
const String prefIsAuthenticated = 'isAuthenticated';
const String prefRememberMe = 'rememberMe';
const String prefSavedUserId = 'savedUserId';
const String prefIsClockedIn = 'isClockedIn';
const String prefClockInTime = 'clockInTime';
const String prefAttendanceId = 'attendanceId';
const String prefTotalDistance = 'totalDistance';
const String prefSecondsPassed = 'secondsPassed';
const String prefIsTimekeeper = 'isTimekeeper';

// Role-based routes
const String routeLogin = '/login';
const String routeHome = '/home';
const String routeCodeScreen = '/CodeScreen';
const String routePermissions = '/permissions';
const String routeCameraScreen = '/cameraScreen';
const String routeLocationScreen = '/locationScreen';
const String routeNotificationScreen = '/notificationScreen';

// Version
// v8.1: the app version comes from PackageInfo (pubspec) — no hard-coded copy.

// ⚠️ ApiManager class REMOVED
// The ApiManager class with hardcoded URLs has been removed.
// Please use RemoteConfigService for all API URL generation.