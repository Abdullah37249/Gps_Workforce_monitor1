// // //
// // //
// // // import 'dart:convert';
// // // import 'dart:io';
// // // import 'package:flutter/foundation.dart';
// // // import 'package:flutter/services.dart';
// // // import 'package:get/get.dart';
// // // import 'package:http/http.dart' as http;
// // // import 'package:http/io_client.dart';
// // // import 'package:shared_preferences/shared_preferences.dart';
// // // import 'package:device_info_plus/device_info_plus.dart';
// // // import 'package:permission_handler/permission_handler.dart';
// // // import '../../Models/LoginModels/login_models.dart';
// // // import '../../Services/biometric_service.dart';
// // // import '../../Services/remote_config_service.dart';
// // // import '../../ViewModels/attendance_out_view_model.dart';
// // // import '../../constants.dart';
// // // import '../../Screens/code_screen.dart'; // ← NAYA IMPORT
// // //
// // // class LoginRepository extends GetxService {
// // //
// // //   static const String prefCachedEndTime = 'cached_end_time';
// // //   static const String prefCachedOvertime = 'cached_overtime';
// // //   static const String prefCachedShift = 'cached_shift';
// // //   static const String prefCachedImageUrl = 'cached_image_url';
// // //   static const String prefCachedDepId = 'cached_dep_id';
// // //   static const String prefCachedAllowCheckInBeforeShift = 'cached_allow_check_in_before_shift';
// // //   static const String prefCachedEntryTime = 'cached_entry_time';
// // //   static const String prefCachedShiftType = 'cached_shift_type'; // 🌙 Night/Day shift
// // //   static const String prefCachedWagers = 'cached_wagers'; // 📦 Offline wager-detail cache
// // //   static const String prefCachedShiftSchedule = 'cached_shift_schedule'; // ✅ Day-wise shift schedule
// // //   static const String currentAppVersion = "2.5";
// // //
// // //   final DeviceInfoPlugin _deviceInfo = DeviceInfoPlugin();
// // //
// // //   Future<String> _getDeviceModel() async {
// // //     try {
// // //       if (defaultTargetPlatform == TargetPlatform.android) {
// // //         final androidInfo = await _deviceInfo.androidInfo;
// // //         return androidInfo.model;
// // //       } else if (defaultTargetPlatform == TargetPlatform.iOS) {
// // //         final iosInfo = await _deviceInfo.iosInfo;
// // //         return iosInfo.model;
// // //       }
// // //     } catch (e) {
// // //       debugPrint('⚠️ Could not get device model: $e');
// // //     }
// // //     return 'unknown';
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // DEVICE TOKEN — Single Device Login
// // //   // Generated once from device hardware IDs and cached in SharedPreferences.
// // //   // Android: androidInfo.id + model + brand combination
// // //   // iOS: identifierForVendor
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   Future<String> _getDeviceToken() async {
// // //     final prefs = await SharedPreferences.getInstance();
// // //     String? token = prefs.getString('local_device_token');
// // //     if (token == null || token.isEmpty) {
// // //       try {
// // //         if (defaultTargetPlatform == TargetPlatform.android) {
// // //           final androidInfo = await _deviceInfo.androidInfo;
// // //           token = '${androidInfo.id}_${androidInfo.model}_${androidInfo.brand}';
// // //         } else if (defaultTargetPlatform == TargetPlatform.iOS) {
// // //           final iosInfo = await _deviceInfo.iosInfo;
// // //           token = iosInfo.identifierForVendor ?? 'ios_unknown';
// // //         } else {
// // //           token = 'unknown_device';
// // //         }
// // //       } catch (e) {
// // //         debugPrint('⚠️ [DEVICE TOKEN] Could not generate: $e');
// // //         token = 'unknown_device';
// // //       }
// // //       await prefs.setString('local_device_token', token!);
// // //       debugPrint('🔑 [DEVICE TOKEN] Generated & cached: $token');
// // //     } else {
// // //       debugPrint('🔑 [DEVICE TOKEN] Loaded from cache: $token');
// // //     }
// // //     return token!;
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // NIGHT / DAY SHIFT DETECTION HELPERS
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //
// // //   /// Parses "HH:mm", "HH:mm:ss", "H:mm AM/PM" → [hour24, minute] or null.
// // //   List<int>? _parseTimeLR(String raw) {
// // //     try {
// // //       final String upper   = raw.trim().toUpperCase();
// // //       final bool isPM      = upper.contains('PM');
// // //       final bool isAM      = upper.contains('AM');
// // //       final String cleaned = upper
// // //           .replaceAll('PM', '')
// // //           .replaceAll('AM', '')
// // //           .trim();
// // //       final List<String> parts = cleaned.split(':');
// // //       if (parts.length < 2) return null;
// // //       int? hour   = int.tryParse(parts[0].trim());
// // //       int? minute = int.tryParse(parts[1].trim().split(RegExp(r'\s+'))[0]);
// // //       if (hour == null || minute == null) return null;
// // //       if (isPM && hour != 12) hour += 12;
// // //       if (isAM && hour == 12) hour  = 0;
// // //       return [hour, minute];
// // //     } catch (e) {
// // //       debugPrint('⚠️ [PARSE TIME LR] Error: $e  raw="$raw"');
// // //       return null;
// // //     }
// // //   }
// // //
// // //   /// Returns 'Night Shift' when end_time falls BEFORE entry_time
// // //   /// (i.e. the shift crosses midnight), otherwise returns 'Day Shift'.
// // //   ///
// // //   /// Examples:
// // //   ///   entry=09:00  end=17:00  → Day Shift  ☀️
// // //   ///   entry=22:00  end=06:00  → Night Shift 🌙  (end < entry → crosses midnight)
// // //   ///   entry=18:00  end=02:00  → Night Shift 🌙
// // //   String _detectShiftType(String? entryTime, String? endTime) {
// // //     debugPrint('');
// // //     debugPrint('══════════════════════════════════════════════════════');
// // //     debugPrint('🌙 [SHIFT DETECT] ===== START =====');
// // //     debugPrint('🌙 [SHIFT DETECT] entry_time raw = "$entryTime"');
// // //     debugPrint('🌙 [SHIFT DETECT] end_time   raw = "$endTime"');
// // //
// // //     if (entryTime == null || entryTime.isEmpty ||
// // //         endTime   == null || endTime.isEmpty) {
// // //       debugPrint('🌙 [SHIFT DETECT] ⚠️ One or both times missing → defaulting to Day Shift ☀️');
// // //       debugPrint('══════════════════════════════════════════════════════');
// // //       debugPrint('');
// // //       return 'Day Shift';
// // //     }
// // //
// // //     final List<int>? ep  = _parseTimeLR(entryTime);
// // //     final List<int>? endp = _parseTimeLR(endTime);
// // //
// // //     if (ep == null || endp == null) {
// // //       debugPrint('🌙 [SHIFT DETECT] ⚠️ Could not parse times → defaulting to Day Shift ☀️');
// // //       debugPrint('══════════════════════════════════════════════════════');
// // //       debugPrint('');
// // //       return 'Day Shift';
// // //     }
// // //
// // //     final int entryTotalMin = ep[0]   * 60 + ep[1];
// // //     final int endTotalMin   = endp[0] * 60 + endp[1];
// // //     final bool isNight      = endTotalMin <= entryTotalMin;
// // //
// // //     debugPrint('🌙 [SHIFT DETECT] entry parsed → ${ep[0]}h ${ep[1]}m  (totalMin=$entryTotalMin)');
// // //     debugPrint('🌙 [SHIFT DETECT] end   parsed → ${endp[0]}h ${endp[1]}m  (totalMin=$endTotalMin)');
// // //     debugPrint('🌙 [SHIFT DETECT] endMin <= entryMin ? $isNight (crosses midnight = night shift)');
// // //     debugPrint('🌙 [SHIFT DETECT] ✅ RESULT → ${isNight ? "NIGHT SHIFT 🌙" : "DAY SHIFT ☀️"}');
// // //     debugPrint('══════════════════════════════════════════════════════');
// // //     debugPrint('');
// // //
// // //     return isNight ? 'Night Shift' : 'Day Shift';
// // //   }
// // //
// // //   Future<VersionCheckResult> isCompanyVersionValid(String companyCode) async {
// // //     try {
// // //       final apiUrl = RemoteConfigService.getCompanyValidationUrl(companyCode);
// // //       debugPrint('📡 [VERSION CHECK] URL: $apiUrl');
// // //
// // //       final response = await http
// // //           .get(Uri.parse(apiUrl))
// // //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //       if (response.statusCode != 200) {
// // //         return VersionCheckResult.error('Server error. Please try again.');
// // //       }
// // //
// // //       final Map<String, dynamic> data = json.decode(response.body);
// // //       final List<dynamic> items = data['items'] ?? [];
// // //
// // //       if (items.isEmpty) {
// // //         return VersionCheckResult.error('Company "$companyCode" not found.');
// // //       }
// // //
// // //       Map<String, dynamic>? companyData;
// // //       for (var item in items) {
// // //         final map = item as Map<String, dynamic>;
// // //         if (map['company_code'] == companyCode) {
// // //           companyData = map;
// // //           break;
// // //         }
// // //       }
// // //
// // //       if (companyData == null) {
// // //         return VersionCheckResult.error('Company not found.');
// // //       }
// // //
// // //       dynamic versionValue = companyData['version'];
// // //       String companyVersion = versionValue?.toString() ?? '';
// // //
// // //       if (companyVersion.endsWith('.0')) {
// // //         companyVersion = companyVersion.substring(0, companyVersion.length - 2);
// // //       }
// // //
// // //       final isValid = (companyVersion == currentAppVersion);
// // //
// // //       if (isValid) {
// // //         return VersionCheckResult.valid();
// // //       } else {
// // //         return VersionCheckResult.mismatch(
// // //           appVersion: currentAppVersion,
// // //           requiredVersion: companyVersion,
// // //         );
// // //       }
// // //     } catch (e) {
// // //       return VersionCheckResult.error('Could not verify app version.');
// // //     }
// // //   }
// // //
// // //   Future<bool> fetchAndCacheEmployeesForCompany(String companyCode) async {
// // //     try {
// // //       final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// // //       debugPrint('📡 [EMPLOYEE CACHE] Fetching: $apiUrl');
// // //
// // //       final response = await http
// // //           .get(Uri.parse(apiUrl))
// // //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //       if (response.statusCode != 200) {
// // //         return false;
// // //       }
// // //
// // //       final Map<String, dynamic> data = json.decode(response.body);
// // //       final List<dynamic> items = data['items'] ?? [];
// // //
// // //       final prefs = await SharedPreferences.getInstance();
// // //       await prefs.setString('cached_employees_$companyCode', jsonEncode(items));
// // //       await prefs.setString('cached_employees_company', companyCode);
// // //
// // //       return true;
// // //     } catch (e) {
// // //       debugPrint('❌ [EMPLOYEE CACHE] Error: $e');
// // //       return false;
// // //     }
// // //   }
// // //
// // //   Future<LoginResult> getUserByCredentials(String userId, String password) async {
// // //     try {
// // //       final prefs = await SharedPreferences.getInstance();
// // //       final savedCompanyCode = prefs.getString(prefCompanyCode) ?? '';
// // //
// // //       if (savedCompanyCode.isEmpty) {
// // //         return LoginResult.noCompany();
// // //       }
// // //
// // //       final versionCheck = await isCompanyVersionValid(savedCompanyCode);
// // //       if (!versionCheck.isValid) {
// // //         return LoginResult.versionMismatch(versionCheck.message);
// // //       }
// // //
// // //       List<dynamic> items = [];
// // //
// // //       try {
// // //         final apiUrl = RemoteConfigService.getLoginApiUrl(savedCompanyCode);
// // //         final response = await http
// // //             .get(Uri.parse(apiUrl))
// // //             .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //         if (response.statusCode == 200) {
// // //           final Map<String, dynamic> data = json.decode(response.body);
// // //           items = data['items'] ?? [];
// // //           await prefs.setString('cached_employees_$savedCompanyCode', jsonEncode(items));
// // //           debugPrint('🌐 [LOGIN] Live data fetched from API');
// // //         } else {
// // //           throw Exception('Non-200 status: ${response.statusCode}');
// // //         }
// // //       } catch (_) {
// // //         final cached = prefs.getString('cached_employees_$savedCompanyCode');
// // //         if (cached != null && cached.isNotEmpty) {
// // //           items = jsonDecode(cached) as List<dynamic>;
// // //           debugPrint('📦 [LOGIN] Offline — using cached employee data');
// // //         } else {
// // //           return LoginResult.networkError();
// // //         }
// // //       }
// // //
// // //       final int? userIdInt = int.tryParse(userId);
// // //
// // //       for (var item in items) {
// // //         final map = item as Map<String, dynamic>;
// // //         final user = LoginModels.fromJson(map);
// // //
// // //         final bool idMatches = userIdInt != null
// // //             ? user.emp_id == userIdInt
// // //             : user.emp_id.toString() == userId;
// // //
// // //         if (!idMatches) continue;
// // //
// // //         final String storedPassword = map['portal_password']?.toString() ?? '';
// // //         if (storedPassword != password) {
// // //           return LoginResult.wrongPassword();
// // //         }
// // //
// // //         // ── Single Device Login: Device Token Check ───────────────────────
// // //         final String localToken   = await _getDeviceToken();
// // //         final String? serverToken = user.device_token;
// // //         debugPrint('🔑 [DEVICE CHECK] Local  token: $localToken');
// // //         debugPrint('🔑 [DEVICE CHECK] Server token: $serverToken');
// // //
// // //         if (serverToken != null &&
// // //             serverToken.isNotEmpty &&
// // //             serverToken != localToken) {
// // //           debugPrint('❌ [DEVICE CHECK] Token mismatch — login rejected');
// // //           return LoginResult.deviceConflict();
// // //         }
// // //         debugPrint('✅ [DEVICE CHECK] Token OK — proceeding with login');
// // //         // ─────────────────────────────────────────────────────────────────
// // //
// // //         if (user.end_time != null && user.end_time!.isNotEmpty) {
// // //           await prefs.setString(prefCachedEndTime, user.end_time!);
// // //         }
// // //         await prefs.setString(
// // //           prefCachedOvertime,
// // //           (user.over_time != null && user.over_time!.isNotEmpty)
// // //               ? user.over_time!
// // //               : 'no',
// // //         );
// // //         if (user.shift != null && user.shift!.isNotEmpty) {
// // //           await prefs.setString(prefCachedShift, user.shift!);
// // //         }
// // //         if (user.image_url != null && user.image_url!.isNotEmpty) {
// // //           await prefs.setString(prefCachedImageUrl, user.image_url!);
// // //         }
// // //         if (user.dep_id != null && user.dep_id!.isNotEmpty) {
// // //           await prefs.setString(prefCachedDepId, user.dep_id!);
// // //         }
// // //         await prefs.setString(
// // //           prefCachedAllowCheckInBeforeShift,
// // //           user.allow_check_in_before_shift ?? 'no',
// // //         );
// // //         debugPrint('📦 [LOGIN] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
// // //         if (user.entry_time != null && user.entry_time!.isNotEmpty) {
// // //           await prefs.setString(prefCachedEntryTime, user.entry_time!);
// // //         }
// // //         debugPrint('📦 [LOGIN] entry_time: ${user.entry_time}');
// // //
// // //         // ── Night / Day Shift Detection ───────────────────────────────────
// // //         final String shiftType = _detectShiftType(user.entry_time, user.end_time);
// // //         await prefs.setString(prefCachedShiftType, shiftType);
// // //         debugPrint('🌙 [LOGIN] Shift type cached: $shiftType');
// // //         // ─────────────────────────────────────────────────────────────────
// // //
// // //         postSignInDetails(
// // //           empId: userId,
// // //           empName: user.emp_name ?? '',
// // //           companyCode: savedCompanyCode,
// // //           deviceToken: localToken,
// // //         );
// // //
// // //         // ── Refresh location cache at every successful login ──────────────────
// // //         // Ensures cached_locations is always fresh so that even if the live
// // //         // geofence fetch later returns 403, the fallback cache has current data.
// // //         fetchAndCacheLocations(userId, savedCompanyCode);
// // //         _fetchAndCacheShiftSchedule(userId, savedCompanyCode); // ✅ Day-wise shift schedule
// // //
// // //         return LoginResult.success(user);
// // //       }
// // //
// // //       return LoginResult.notInCompany(savedCompanyCode);
// // //     } catch (e) {
// // //       return LoginResult.networkError();
// // //     }
// // //   }
// // //
// // //   Future<void> postSignInDetails({
// // //     required String empId,
// // //     required String empName,
// // //     required String companyCode,
// // //     String deviceToken = '',
// // //   }) async {
// // //     final signInEndpoint = RemoteConfigService.getSignInUrl();
// // //
// // //     final deviceModel = await _getDeviceModel();
// // //
// // //     String androidVersion = 'unknown';
// // //     String deviceId = 'unknown';
// // //     String simInfo = 'unknown';
// // //
// // //     try {
// // //       if (defaultTargetPlatform == TargetPlatform.android) {
// // //         final androidInfo = await _deviceInfo.androidInfo;
// // //         androidVersion = androidInfo.version.release;
// // //         deviceId = androidInfo.id;
// // //
// // //         try {
// // //           final status = await Permission.phone.request();
// // //           if (status.isGranted) {
// // //             const simChannel = MethodChannel('sim_info_channel');
// // //             final String? result = await simChannel.invokeMethod<String>('getSimInfo');
// // //             simInfo = result ?? 'No SIM';
// // //           } else {
// // //             simInfo = 'permission_denied';
// // //             debugPrint('⚠️ [SIM INFO] Phone permission denied');
// // //           }
// // //         } catch (e) {
// // //           debugPrint('⚠️ Could not get SIM info: $e');
// // //           simInfo = 'unavailable';
// // //         }
// // //       }
// // //     } catch (e) {
// // //       debugPrint('⚠️ Could not get Android version/Device ID: $e');
// // //     }
// // //
// // //     final body = jsonEncode({
// // //       'emp_id':          empId,
// // //       'emp_name':        empName,
// // //       'company_code':    companyCode,
// // //       'app_version':     2.5,
// // //       'timestamp':       DateTime.now().toIso8601String(),
// // //       'device_info':     deviceModel,
// // //       'android_version': androidVersion,
// // //       'device_id':       deviceId,
// // //       'sim_info':        simInfo,
// // //       'device_token':    deviceToken,   // ← Single Device Login token
// // //     });
// // //
// // //     try {
// // //       final response = await http
// // //           .post(
// // //         Uri.parse(signInEndpoint),
// // //         headers: {'Content-Type': 'application/json'},
// // //         body: body,
// // //       )
// // //           .timeout(const Duration(seconds: 15));
// // //       debugPrint('📤 [SIGN-IN LOG] Status: ${response.statusCode}');
// // //       debugPrint('📱 [SIGN-IN LOG] Device model: $deviceModel');
// // //       debugPrint('📶 [SIGN-IN LOG] SIM info: $simInfo');
// // //     } catch (e) {
// // //       debugPrint('⚠️ [SIGN-IN LOG] Failed: $e');
// // //     }
// // //   }
// // //
// // //   Future<void> fetchAndCacheLocations(String empId, String companyCode) async {
// // //     try {
// // //       final locationUrl = RemoteConfigService.getGeofenceUrl(empId, companyCode);
// // //
// // //       final response = await http.get(
// // //         Uri.parse(locationUrl),
// // //         headers: {'Content-Type': 'application/json'},
// // //       ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //       if (response.statusCode == 200) {
// // //         final data = jsonDecode(response.body) as Map<String, dynamic>;
// // //         final items = (data['items'] ?? []) as List<dynamic>;
// // //         final prefs = await SharedPreferences.getInstance();
// // //         await prefs.setString('cached_locations', jsonEncode(items));
// // //         await prefs.setString('cached_locations_emp_id', empId);
// // //       }
// // //     } catch (e) {
// // //       debugPrint('⚠️ [LOCATION CACHE] Failed: $e');
// // //     }
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // WAGER DETAIL — fetched + cached at login time so the Wagers Detail screen
// // //   // can show data offline. Cache key is scoped per emp_id + company_code.
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   String wagerCacheKey(String empId, String companyCode) =>
// // //       '${prefCachedWagers}_${empId}_$companyCode';
// // //
// // //   Future<bool> fetchAndCacheWagers(String empId, String companyCode) async {
// // //     try {
// // //       final uri = Uri.parse(
// // //         'http://oracle.metaxperts.net/ords/gps_workforce/wagerdetail/get',
// // //       ).replace(queryParameters: {
// // //         'emp_id': empId,
// // //         'company_code': companyCode,
// // //       });
// // //
// // //       debugPrint('📡 [WAGER CACHE] Fetching: $uri');
// // //
// // //       final httpClient = HttpClient()
// // //         ..badCertificateCallback = (cert, host, port) => true;
// // //       final ioClient = IOClient(httpClient);
// // //
// // //       final response = await ioClient
// // //           .get(uri, headers: {'Content-Type': 'application/json'})
// // //           .timeout(const Duration(seconds: 15));
// // //
// // //       if (response.statusCode != 200) {
// // //         debugPrint('⚠️ [WAGER CACHE] Non-200: ${response.statusCode}');
// // //         return false;
// // //       }
// // //
// // //       final decoded = jsonDecode(response.body) as Map<String, dynamic>;
// // //       final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];
// // //
// // //       final prefs = await SharedPreferences.getInstance();
// // //       await prefs.setString(wagerCacheKey(empId, companyCode), jsonEncode(items));
// // //
// // //       debugPrint('✅ [WAGER CACHE] Cached ${items.length} wager record(s) for emp=$empId');
// // //       return true;
// // //     } catch (e) {
// // //       debugPrint('⚠️ [WAGER CACHE] Failed (offline?): $e');
// // //       return false;
// // //     }
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // DAY-WISE SHIFT SCHEDULE
// // //   // Endpoint: shiftdetails/get/?emp_id=&company_code=
// // //   // Response: 7-row items array (one row per day of week)
// // //   // Converts rows → { "Monday": { working, start_time, end_time, spans_midnight }, ... }
// // //   // If API returns empty (no shift assigned for this emp) → old cached_entry_time /
// // //   // cached_end_time stay untouched (automatic fallback, no extra logic needed).
// // //   // DAY_OF_WEEK "MON"→"Monday" etc., START/END_TIME stored as "HH:mm" (24h).
// // //   // SPANS_MIDNIGHT "Yes"/"No" → used by _applyTodayScheduleToCache() to set
// // //   // cached_shift_type without recalculating.
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   /// BreakViewModel calls this to silently refresh cached_shift_schedule
// // //   /// for already-logged-in users who have old cache without break fields.
// // //   Future<void> refreshShiftSchedule(String empId, String companyCode) =>
// // //       _fetchAndCacheShiftSchedule(empId, companyCode);
// // //
// // //   // ── Break field extractor helper ─────────────────────────────────────────
// // //   // map ke andar multiple possible column names mein se pehla non-empty value dhundta hai
// // //   String _extractFirstNonEmpty(Map<String, dynamic> map, List<String> keys) {
// // //     for (final k in keys) {
// // //       final v = map[k]?.toString().trim() ?? '';
// // //       if (v.isNotEmpty && v != 'null') return v;
// // //     }
// // //     return '';
// // //   }
// // //
// // //   Future<void> _fetchAndCacheShiftSchedule(
// // //       String empId, String companyCode) async {
// // //     try {
// // //       final uri = Uri.parse(
// // //         'http://oracle.metaxperts.net/ords/gps_workforce/shiftdetails/get/',
// // //       ).replace(queryParameters: {
// // //         'emp_id':       empId,
// // //         'company_code': companyCode,
// // //       });
// // //
// // //       debugPrint('📡 [SHIFT SCHEDULE] Fetching: $uri');
// // //
// // //       final response = await http
// // //           .get(uri)
// // //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //       if (response.statusCode != 200) {
// // //         debugPrint('⚠️ [SHIFT SCHEDULE] Non-200: ${response.statusCode} — old times unchanged');
// // //         return;
// // //       }
// // //
// // //       final Map<String, dynamic> data  = json.decode(response.body);
// // //       final List<dynamic>        items = data['items'] ?? [];
// // //
// // //       if (items.isEmpty) {
// // //         // ✅ Fallback: no shift assigned — old cached_entry_time/cached_end_time stay as-is
// // //         debugPrint('⚠️ [SHIFT SCHEDULE] No shift data for emp=$empId — using old flat times');
// // //         return;
// // //       }
// // //
// // //       // 3-letter abbreviation → full English day name
// // //       const Map<String, String> dayMap = {
// // //         'MON': 'Monday',   'TUE': 'Tuesday',  'WED': 'Wednesday',
// // //         'THU': 'Thursday', 'FRI': 'Friday',   'SAT': 'Saturday',
// // //         'SUN': 'Sunday',
// // //       };
// // //
// // //       // Build keyed map: { "Monday": { working, start_time, end_time, spans_midnight, break_start, break_end } }
// // //       final Map<String, dynamic> scheduleMap = {};
// // //
// // //       debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
// // //       debugPrint('[SHIFT SCHEDULE] 🔍 Raw API keys (first row): ${items.isNotEmpty ? (items[0] as Map).keys.toList() : "N/A"}');
// // //
// // //       for (final item in items) {
// // //         final map        = item as Map<String, dynamic>;
// // //         final String raw = (map['DAY_OF_WEEK']  ?? map['day_of_week']  ?? '')
// // //             .toString().toUpperCase().trim();
// // //         final String day = dayMap[raw] ?? raw;
// // //         if (day.isEmpty) continue;
// // //
// // //         // shift_day_detail columns: break_start, break_end
// // //         // ORDS lowercases Oracle column names → 'break_start' / 'break_end'
// // //         // UPPERCASE fallback in case ORDS config differs
// // //         final String bStart = _extractFirstNonEmpty(map, const [
// // //           'break_start', 'BREAK_START',
// // //         ]);
// // //         final String bEnd = _extractFirstNonEmpty(map, const [
// // //           'break_end', 'BREAK_END',
// // //         ]);
// // //
// // //         scheduleMap[day] = {
// // //           'working':        (map['IS_WORKING_DAY'] ?? map['is_working_day'] ?? 'Yes').toString(),
// // //           'start_time':     (map['START_TIME']      ?? map['start_time']     ?? '').toString(),
// // //           'end_time':       (map['END_TIME']        ?? map['end_time']       ?? '').toString(),
// // //           'spans_midnight': (map['SPANS_MIDNIGHT']  ?? map['spans_midnight'] ?? 'No').toString(),
// // //           // ── Break window per day ────────────────────────────────────────
// // //           'break_start': bStart,
// // //           'break_end':   bEnd,
// // //           // ────────────────────────────────────────────────────────────────
// // //         };
// // //
// // //         debugPrint('[SHIFT SCHEDULE] 📅 $day'
// // //             ' | shift: ${scheduleMap[day]!['start_time']}–${scheduleMap[day]!['end_time']}'
// // //             ' | break: ${bStart.isNotEmpty ? bStart : "N/A"}–${bEnd.isNotEmpty ? bEnd : "N/A"}'
// // //             ' | working: ${scheduleMap[day]!['working']}');
// // //       }
// // //       debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
// // //
// // //       final prefs = await SharedPreferences.getInstance();
// // //       await prefs.setString(prefCachedShiftSchedule, jsonEncode(scheduleMap));
// // //       debugPrint('✅ [SHIFT SCHEDULE] Cached ${scheduleMap.length} days for emp=$empId');
// // //       debugPrint('[SHIFT SCHEDULE] 🗓️ Full cached schedule: ${jsonEncode(scheduleMap)}');
// // //     } catch (e) {
// // //       debugPrint('⚠️ [SHIFT SCHEDULE] Failed (offline?): $e');
// // //     }
// // //   }
// // //
// // //   Future<String?> getCachedDepId() async {
// // //     final prefs = await SharedPreferences.getInstance();
// // //     return prefs.getString(prefCachedDepId);
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // FULL EMPLOYEE DATA LIVE REFRESH
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   Future<void> refreshEmployeeDataIfOnline(String userId, String companyCode) async {
// // //     try {
// // //       final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// // //       debugPrint('📡 [EMP REFRESH] Fetching: $apiUrl');
// // //
// // //       final response = await http
// // //           .get(Uri.parse(apiUrl))
// // //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //       if (response.statusCode != 200) {
// // //         debugPrint('⚠️ [EMP REFRESH] Non-200: ${response.statusCode}');
// // //         return;
// // //       }
// // //
// // //       final Map<String, dynamic> data = json.decode(response.body);
// // //       final List<dynamic> items = data['items'] ?? [];
// // //       final int? userIdInt = int.tryParse(userId);
// // //
// // //       for (var item in items) {
// // //         final map = item as Map<String, dynamic>;
// // //         final user = LoginModels.fromJson(map);
// // //
// // //         final bool idMatches = userIdInt != null
// // //             ? user.emp_id == userIdInt
// // //             : user.emp_id.toString() == userId;
// // //
// // //         if (!idMatches) continue;
// // //
// // //         final prefs = await SharedPreferences.getInstance();
// // //
// // //         if (user.end_time != null && user.end_time!.isNotEmpty) {
// // //           await prefs.setString(prefCachedEndTime, user.end_time!);
// // //         }
// // //         await prefs.setString(
// // //           prefCachedOvertime,
// // //           (user.over_time != null && user.over_time!.isNotEmpty)
// // //               ? user.over_time!
// // //               : 'no',
// // //         );
// // //         if (user.shift != null && user.shift!.isNotEmpty) {
// // //           await prefs.setString(prefCachedShift, user.shift!);
// // //         }
// // //         if (user.image_url != null && user.image_url!.isNotEmpty) {
// // //           await prefs.setString(prefCachedImageUrl, user.image_url!);
// // //         }
// // //         if (user.dep_id != null && user.dep_id!.isNotEmpty) {
// // //           await prefs.setString(prefCachedDepId, user.dep_id!);
// // //         }
// // //         await prefs.setString(
// // //           prefCachedAllowCheckInBeforeShift,
// // //           user.allow_check_in_before_shift ?? 'no',
// // //         );
// // //         debugPrint('📦 [EMP REFRESH] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
// // //         if (user.entry_time != null && user.entry_time!.isNotEmpty) {
// // //           await prefs.setString(prefCachedEntryTime, user.entry_time!);
// // //         }
// // //         debugPrint('📦 [EMP REFRESH] entry_time: ${user.entry_time}');
// // //
// // //         // ── Night / Day Shift Detection ───────────────────────────────────
// // //         // ✅ Shift type ab sirf LOGIN pe detect + save hoti hai (upar getUserByCredentials
// // //         // mein). Ye periodic (har 5s) refresh function hai isliye yahan se shift type
// // //         // recalculate/overwrite karna hata diya — duration-based (timer) trigger na ho.
// // //         // cached_shift_type login ke waqt jo save hua wahi rehta hai.
// // //         // ─────────────────────────────────────────────────────────────────
// // //
// // //         debugPrint('✅ [EMP REFRESH] All fields updated for emp=$userId');
// // //         // ✅ Day-wise shift schedule
// // //         return;
// // //       }
// // //
// // //       debugPrint('⚠️ [EMP REFRESH] Employee $userId not found in response');
// // //     } catch (e) {
// // //       debugPrint('⚠️ [EMP REFRESH] Failed (offline?): $e');
// // //     }
// // //   }
// // //
// // //   Future<String?> refreshOvertimeIfOnline(String userId, String companyCode) async {
// // //     try {
// // //       final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// // //       debugPrint('📡 [OVERTIME REFRESH] Fetching: $apiUrl');
// // //
// // //       final response = await http
// // //           .get(Uri.parse(apiUrl))
// // //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// // //
// // //       if (response.statusCode != 200) {
// // //         debugPrint('⚠️ [OVERTIME REFRESH] Non-200 status: ${response.statusCode}');
// // //         return null;
// // //       }
// // //
// // //       final Map<String, dynamic> data = json.decode(response.body);
// // //       final List<dynamic> items = data['items'] ?? [];
// // //       final int? userIdInt = int.tryParse(userId);
// // //
// // //       for (var item in items) {
// // //         final map = item as Map<String, dynamic>;
// // //         final user = LoginModels.fromJson(map);
// // //
// // //         final bool idMatches = userIdInt != null
// // //             ? user.emp_id == userIdInt
// // //             : user.emp_id.toString() == userId;
// // //
// // //         if (!idMatches) continue;
// // //
// // //         final String newOvertime =
// // //         (user.over_time != null && user.over_time!.isNotEmpty)
// // //             ? user.over_time!
// // //             : 'no';
// // //
// // //         final prefs = await SharedPreferences.getInstance();
// // //         await prefs.setString(prefCachedOvertime, newOvertime);
// // //         debugPrint('✅ [OVERTIME REFRESH] Saved latest overtime: $newOvertime');
// // //         return newOvertime;
// // //       }
// // //
// // //       debugPrint('⚠️ [OVERTIME REFRESH] Employee $userId not found in API response');
// // //       return null;
// // //     } catch (e) {
// // //       debugPrint('⚠️ [OVERTIME REFRESH] Failed (offline?): $e');
// // //       return null;
// // //     }
// // //   }
// // //
// // //   Future<void> checkServerLogout(String empId, String companyCode) async {
// // //     try {
// // //       final uri = Uri.parse(
// // //         RemoteConfigService.getLogoutCheckUrl(empId, companyCode),
// // //       );
// // //
// // //       // debugPrint('📡 [LOGOUT CHECK] Calling: $uri');
// // //
// // //       final response = await http
// // //           .get(uri)
// // //           .timeout(const Duration(seconds: 10));
// // //
// // //       // debugPrint('📡 [LOGOUT CHECK] Status code: ${response.statusCode}');
// // //       // debugPrint('📡 [LOGOUT CHECK] Raw body: ${response.body}');
// // //
// // //       if (response.statusCode != 200) {
// // //         debugPrint('⚠️ [LOGOUT CHECK] Non-200 — skipping');
// // //         return;
// // //       }
// // //
// // //       final Map<String, dynamic> data = json.decode(response.body);
// // //       final List<dynamic> items = data['items'] ?? [];
// // //
// // //       debugPrint('📡 [LOGOUT CHECK] Items count: ${items.length}');
// // //
// // //       if (items.isEmpty) {
// // //         debugPrint('📡 [LOGOUT CHECK] No records found — no logout');
// // //         return;
// // //       }
// // //
// // //       for (var item in items) {
// // //         final map = item as Map<String, dynamic>;
// // //         debugPrint('📡 [LOGOUT CHECK] Record: $map');
// // //       }
// // //
// // //       // Sab se latest record dhundo REQUEST_TIMESTAMP ke basis par
// // //       Map<String, dynamic>? latestRecord;
// // //       DateTime? latestTimestamp;
// // //
// // //       for (var item in items) {
// // //         final map = item as Map<String, dynamic>;
// // //         final tsRaw = (map['REQUEST_TIMESTAMP'] ?? map['request_timestamp'] ?? '').toString().trim();
// // //         if (tsRaw.isEmpty) continue;
// // //         try {
// // //           final ts = DateTime.parse(tsRaw);
// // //           if (latestTimestamp == null || ts.isAfter(latestTimestamp)) {
// // //             latestTimestamp = ts;
// // //             latestRecord = map;
// // //           }
// // //         } catch (_) {
// // //           debugPrint('⚠️ [LOGOUT CHECK] Could not parse timestamp: $tsRaw');
// // //         }
// // //       }
// // //
// // //       if (latestRecord == null) {
// // //         debugPrint('⚠️ [LOGOUT CHECK] No valid timestamp found — no logout');
// // //         return;
// // //       }
// // //
// // //       final latestStatus = (latestRecord['STATUS'] ?? latestRecord['status'] ?? '').toString().trim().toLowerCase();
// // //       debugPrint('📡 [LOGOUT CHECK] Latest REQUEST_TIMESTAMP: $latestTimestamp');
// // //       debugPrint('📡 [LOGOUT CHECK] Latest STATUS value: "$latestStatus"');
// // //
// // //       if (latestStatus == 'requested') {
// // //         debugPrint('🔒 [LOGOUT CHECK] Latest STATUS=Requested — logging out emp=$empId');
// // //         // PUT API call — latest record ki STATUS aur ACTUAL_TIMESTAMP update karo
// // //         await _updateLogoutRecord(latestRecord);
// // //         // Auto clock-out if user is currently clocked in (admin-requested logout only)
// // //         await _autoClockOutForAdminLogout();
// // //         await _performForcedLogout();
// // //       } else {
// // //         debugPrint('📡 [LOGOUT CHECK] Latest STATUS is not Requested — no logout');
// // //       }
// // //     } catch (e) {
// // //       debugPrint('⚠️ [LOGOUT CHECK] Exception: $e');
// // //     }
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // PUT API — Latest logout record ki STATUS=Completed aur ACTUAL_TIMESTAMP update karo
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   Future<void> _updateLogoutRecord(Map<String, dynamic> record) async {
// // //     try {
// // //       final id = record['ID'] ?? record['id'];
// // //       final companyCode = record['COMPANY_CODE'] ?? record['company_code'];
// // //       if (id == null) {
// // //         debugPrint('⚠️ [LOGOUT UPDATE] ID not found in record — skipping PUT');
// // //         return;
// // //       }
// // //
// // //       final uri = Uri.parse(
// // //         RemoteConfigService.getLogoutUpdateUrl(),
// // //       );
// // //
// // //       final body = jsonEncode({
// // //         'id': id,
// // //         'status': 'Completed',
// // //         'company_code': companyCode,
// // //       });
// // //
// // //       debugPrint('📡 [LOGOUT UPDATE] PUT calling: $uri');
// // //       debugPrint('📡 [LOGOUT UPDATE] Body: $body');
// // //
// // //       final response = await http
// // //           .put(
// // //         uri,
// // //         headers: {'Content-Type': 'application/json'},
// // //         body: body,
// // //       )
// // //           .timeout(const Duration(seconds: 10));
// // //
// // //       debugPrint('📡 [LOGOUT UPDATE] Response code: ${response.statusCode}');
// // //       debugPrint('📡 [LOGOUT UPDATE] Response body: ${response.body}');
// // //
// // //       if (response.statusCode == 200 || response.statusCode == 204) {
// // //         debugPrint('✅ [LOGOUT UPDATE] STATUS=Completed aur ACTUAL_TIMESTAMP updated for ID=$id');
// // //       } else {
// // //         debugPrint('⚠️ [LOGOUT UPDATE] Failed — status: ${response.statusCode}');
// // //       }
// // //     } catch (e) {
// // //       debugPrint('⚠️ [LOGOUT UPDATE] Exception: $e');
// // //     }
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // ADMIN-REQUESTED LOGOUT — Auto Clock-Out
// // //   // Called ONLY when status = "Requested" from server logout check.
// // //   // If user is currently clocked in, performs auto clock-out (trigger = 0)
// // //   // and posts clock-out data exactly as the normal auto clock-out flow does,
// // //   // BEFORE the forced logout clears SharedPreferences.
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   Future<void> _autoClockOutForAdminLogout() async {
// // //     try {
// // //       final prefs = await SharedPreferences.getInstance();
// // //       final bool isClockedIn = prefs.getBool('isClockedIn') ?? false;
// // //
// // //       if (!isClockedIn) {
// // //         debugPrint('🔒 [ADMIN LOGOUT] User not clocked in — skipping auto clock-out');
// // //         return;
// // //       }
// // //
// // //       debugPrint('🔒 [ADMIN LOGOUT] User is clocked in — performing auto clock-out before forced logout');
// // //
// // //       // Read empId — stored as int by login_view_model, so use get() for dynamic access
// // //       final String empId = prefs.get('emp_id')?.toString() ?? '';
// // //       final DateTime clockOutTime = DateTime.now();
// // //       const String reason = 'auto clockout admin logout';
// // //
// // //       // Set trigger = 0 (mark as clocked out in SharedPreferences)
// // //       await prefs.setBool('isClockedIn', false);
// // //
// // //       // Save clock-out data exactly as the normal auto clock-out flow does
// // //       await prefs.setString('fastClockOutTime', clockOutTime.toIso8601String());
// // //       await prefs.setDouble('fastClockOutDistance', 0.0);
// // //       await prefs.setString('fastClockOutReason', reason);
// // //       await prefs.setBool('hasFastClockOutData', true);
// // //       await prefs.setBool('clockOutPending', true);
// // //
// // //       // Post via AttendanceOutViewModel — same call as timer_card._handleAutoClockOut
// // //       try {
// // //         final attendanceOutVM = Get.find<AttendanceOutViewModel>();
// // //         await attendanceOutVM.fastSaveAttendanceOut(
// // //           empId:         empId,
// // //           clockOutTime:  clockOutTime,
// // //           totalDistance: 0.0,
// // //           isAuto:        true,
// // //           reason:        reason,
// // //         );
// // //         debugPrint('✅ [ADMIN LOGOUT] Auto clock-out posted successfully for emp=$empId');
// // //       } catch (e) {
// // //         debugPrint('⚠️ [ADMIN LOGOUT] Could not post clock-out via ViewModel: $e');
// // //       }
// // //     } catch (e) {
// // //       debugPrint('⚠️ [ADMIN LOGOUT] Auto clock-out exception: $e');
// // //     }
// // //   }
// // //
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   // FORCED LOGOUT HELPER
// // //   // Biometric keys preserve karta hai, baqi sab clear karta hai.
// // //   // ─────────────────────────────────────────────────────────────────────────
// // //   Future<void> _performForcedLogout() async {
// // //     final prefs = await SharedPreferences.getInstance();
// // //
// // //     // Biometric keys save karo
// // //     final biometricEnabled  = prefs.getBool(prefBiometricEnabled);
// // //     final biometricUserId   = prefs.getString(prefBiometricUserId);
// // //     final biometricPassword = prefs.getString(prefBiometricPassword);
// // //
// // //     await prefs.clear();
// // //
// // //     if (biometricEnabled == true &&
// // //         biometricUserId   != null &&
// // //         biometricPassword != null) {
// // //       await prefs.setBool(prefBiometricEnabled,   true);
// // //       await prefs.setString(prefBiometricUserId,   biometricUserId);
// // //       await prefs.setString(prefBiometricPassword, biometricPassword);
// // //     }
// // //
// // //     Get.offAll(() => const CodeScreen());
// // //   }
// // // }
// // //
// // // enum LoginStatus { success, notInCompany, wrongPassword, noCompany, networkError, versionMismatch, deviceConflict }
// // //
// // // class LoginResult {
// // //   final LoginStatus status;
// // //   final LoginModels? user;
// // //   final String? companyCode;
// // //   final String? errorMessage;
// // //
// // //   LoginResult._({required this.status, this.user, this.companyCode, this.errorMessage});
// // //
// // //   factory LoginResult.success(LoginModels user) =>
// // //       LoginResult._(status: LoginStatus.success, user: user);
// // //
// // //   factory LoginResult.notInCompany(String code) =>
// // //       LoginResult._(status: LoginStatus.notInCompany, companyCode: code);
// // //
// // //   factory LoginResult.wrongPassword() =>
// // //       LoginResult._(status: LoginStatus.wrongPassword);
// // //
// // //   factory LoginResult.noCompany() =>
// // //       LoginResult._(status: LoginStatus.noCompany);
// // //
// // //   factory LoginResult.networkError() =>
// // //       LoginResult._(status: LoginStatus.networkError);
// // //
// // //   factory LoginResult.versionMismatch([String? message]) =>
// // //       LoginResult._(status: LoginStatus.versionMismatch, errorMessage: message);
// // //
// // //   factory LoginResult.deviceConflict() =>
// // //       LoginResult._(status: LoginStatus.deviceConflict);
// // //
// // //   bool get isSuccess => status == LoginStatus.success;
// // // }
// // //
// // // class VersionCheckResult {
// // //   final bool isValid;
// // //   final String message;
// // //
// // //   VersionCheckResult._({required this.isValid, required this.message});
// // //
// // //   factory VersionCheckResult.valid() =>
// // //       VersionCheckResult._(isValid: true, message: '');
// // //
// // //   factory VersionCheckResult.mismatch({
// // //     required String appVersion,
// // //     required String requiredVersion,
// // //   }) =>
// // //       VersionCheckResult._(
// // //         isValid: false,
// // //         message: 'App version mismatch. Please update the app.',
// // //       );
// // //
// // //   factory VersionCheckResult.error(String reason) =>
// // //       VersionCheckResult._(isValid: false, message: reason);
// // // }
// //
// //
// // import 'dart:async';
// // import 'dart:convert';
// // import 'dart:io';
// // import 'package:flutter/foundation.dart';
// // import 'package:flutter/services.dart';
// // import 'package:get/get.dart';
// // import 'package:http/http.dart' as http;
// // import 'package:http/io_client.dart';
// // import 'package:shared_preferences/shared_preferences.dart';
// // import 'package:device_info_plus/device_info_plus.dart';
// // import 'package:permission_handler/permission_handler.dart';
// // import '../../Models/LoginModels/login_models.dart';
// // import '../../Services/biometric_service.dart';
// // import '../../Services/remote_config_service.dart';
// // import '../../ViewModels/attendance_out_view_model.dart';
// // import '../../constants.dart';
// // import '../../Screens/code_screen.dart'; // ← NAYA IMPORT
// //
// // class LoginRepository extends GetxService {
// //
// //   static const String prefCachedEndTime = 'cached_end_time';
// //   static const String prefCachedOvertime = 'cached_overtime';
// //   static const String prefCachedShift = 'cached_shift';
// //   static const String prefCachedImageUrl = 'cached_image_url';
// //   static const String prefCachedDepId = 'cached_dep_id';
// //   static const String prefCachedAllowCheckInBeforeShift = 'cached_allow_check_in_before_shift';
// //   static const String prefCachedEntryTime = 'cached_entry_time';
// //   static const String prefCachedShiftType = 'cached_shift_type'; // 🌙 Night/Day shift
// //   static const String prefCachedWagers = 'cached_wagers'; // 📦 Offline wager-detail cache
// //   static const String prefCachedShiftSchedule = 'cached_shift_schedule'; // ✅ Day-wise shift schedule
// //   static const String currentAppVersion = "2.5";
// //
// //   final DeviceInfoPlugin _deviceInfo = DeviceInfoPlugin();
// //
// //   Future<String> _getDeviceModel() async {
// //     try {
// //       if (defaultTargetPlatform == TargetPlatform.android) {
// //         final androidInfo = await _deviceInfo.androidInfo;
// //         return androidInfo.model;
// //       } else if (defaultTargetPlatform == TargetPlatform.iOS) {
// //         final iosInfo = await _deviceInfo.iosInfo;
// //         return iosInfo.model;
// //       }
// //     } catch (e) {
// //       debugPrint('⚠️ Could not get device model: $e');
// //     }
// //     return 'unknown';
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // DEVICE TOKEN — Single Device Login
// //   // Generated once from device hardware IDs and cached in SharedPreferences.
// //   // Android: androidInfo.id + model + brand combination
// //   // iOS: identifierForVendor
// //   // ─────────────────────────────────────────────────────────────────────────
// //   Future<String> _getDeviceToken() async {
// //     final prefs = await SharedPreferences.getInstance();
// //     String? token = prefs.getString('local_device_token');
// //     if (token == null || token.isEmpty) {
// //       try {
// //         if (defaultTargetPlatform == TargetPlatform.android) {
// //           final androidInfo = await _deviceInfo.androidInfo;
// //           token = '${androidInfo.id}_${androidInfo.model}_${androidInfo.brand}';
// //         } else if (defaultTargetPlatform == TargetPlatform.iOS) {
// //           final iosInfo = await _deviceInfo.iosInfo;
// //           token = iosInfo.identifierForVendor ?? 'ios_unknown';
// //         } else {
// //           token = 'unknown_device';
// //         }
// //       } catch (e) {
// //         debugPrint('⚠️ [DEVICE TOKEN] Could not generate: $e');
// //         token = 'unknown_device';
// //       }
// //       await prefs.setString('local_device_token', token!);
// //       debugPrint('🔑 [DEVICE TOKEN] Generated & cached: $token');
// //     } else {
// //       debugPrint('🔑 [DEVICE TOKEN] Loaded from cache: $token');
// //     }
// //     return token!;
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // NIGHT / DAY SHIFT DETECTION HELPERS
// //   // ─────────────────────────────────────────────────────────────────────────
// //
// //   /// Parses "HH:mm", "HH:mm:ss", "H:mm AM/PM" → [hour24, minute] or null.
// //   List<int>? _parseTimeLR(String raw) {
// //     try {
// //       final String upper   = raw.trim().toUpperCase();
// //       final bool isPM      = upper.contains('PM');
// //       final bool isAM      = upper.contains('AM');
// //       final String cleaned = upper
// //           .replaceAll('PM', '')
// //           .replaceAll('AM', '')
// //           .trim();
// //       final List<String> parts = cleaned.split(':');
// //       if (parts.length < 2) return null;
// //       int? hour   = int.tryParse(parts[0].trim());
// //       int? minute = int.tryParse(parts[1].trim().split(RegExp(r'\s+'))[0]);
// //       if (hour == null || minute == null) return null;
// //       if (isPM && hour != 12) hour += 12;
// //       if (isAM && hour == 12) hour  = 0;
// //       return [hour, minute];
// //     } catch (e) {
// //       debugPrint('⚠️ [PARSE TIME LR] Error: $e  raw="$raw"');
// //       return null;
// //     }
// //   }
// //
// //   /// Returns 'Night Shift' when end_time falls BEFORE entry_time
// //   /// (i.e. the shift crosses midnight), otherwise returns 'Day Shift'.
// //   ///
// //   /// Examples:
// //   ///   entry=09:00  end=17:00  → Day Shift  ☀️
// //   ///   entry=22:00  end=06:00  → Night Shift 🌙  (end < entry → crosses midnight)
// //   ///   entry=18:00  end=02:00  → Night Shift 🌙
// //   String _detectShiftType(String? entryTime, String? endTime) {
// //     debugPrint('');
// //     debugPrint('══════════════════════════════════════════════════════');
// //     debugPrint('🌙 [SHIFT DETECT] ===== START =====');
// //     debugPrint('🌙 [SHIFT DETECT] entry_time raw = "$entryTime"');
// //     debugPrint('🌙 [SHIFT DETECT] end_time   raw = "$endTime"');
// //
// //     if (entryTime == null || entryTime.isEmpty ||
// //         endTime   == null || endTime.isEmpty) {
// //       debugPrint('🌙 [SHIFT DETECT] ⚠️ One or both times missing → defaulting to Day Shift ☀️');
// //       debugPrint('══════════════════════════════════════════════════════');
// //       debugPrint('');
// //       return 'Day Shift';
// //     }
// //
// //     final List<int>? ep  = _parseTimeLR(entryTime);
// //     final List<int>? endp = _parseTimeLR(endTime);
// //
// //     if (ep == null || endp == null) {
// //       debugPrint('🌙 [SHIFT DETECT] ⚠️ Could not parse times → defaulting to Day Shift ☀️');
// //       debugPrint('══════════════════════════════════════════════════════');
// //       debugPrint('');
// //       return 'Day Shift';
// //     }
// //
// //     final int entryTotalMin = ep[0]   * 60 + ep[1];
// //     final int endTotalMin   = endp[0] * 60 + endp[1];
// //     final bool isNight      = endTotalMin <= entryTotalMin;
// //
// //     debugPrint('🌙 [SHIFT DETECT] entry parsed → ${ep[0]}h ${ep[1]}m  (totalMin=$entryTotalMin)');
// //     debugPrint('🌙 [SHIFT DETECT] end   parsed → ${endp[0]}h ${endp[1]}m  (totalMin=$endTotalMin)');
// //     debugPrint('🌙 [SHIFT DETECT] endMin <= entryMin ? $isNight (crosses midnight = night shift)');
// //     debugPrint('🌙 [SHIFT DETECT] ✅ RESULT → ${isNight ? "NIGHT SHIFT 🌙" : "DAY SHIFT ☀️"}');
// //     debugPrint('══════════════════════════════════════════════════════');
// //     debugPrint('');
// //
// //     return isNight ? 'Night Shift' : 'Day Shift';
// //   }
// //
// //   Future<VersionCheckResult> isCompanyVersionValid(String companyCode) async {
// //     try {
// //       final apiUrl = RemoteConfigService.getCompanyValidationUrl(companyCode);
// //       debugPrint('📡 [VERSION CHECK] URL: $apiUrl');
// //
// //       final response = await http
// //           .get(Uri.parse(apiUrl))
// //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //       if (response.statusCode != 200) {
// //         return VersionCheckResult.error('Server error. Please try again.');
// //       }
// //
// //       final Map<String, dynamic> data = json.decode(response.body);
// //       final List<dynamic> items = data['items'] ?? [];
// //
// //       if (items.isEmpty) {
// //         return VersionCheckResult.error('Company "$companyCode" not found.');
// //       }
// //
// //       Map<String, dynamic>? companyData;
// //       for (var item in items) {
// //         final map = item as Map<String, dynamic>;
// //         if (map['company_code'] == companyCode) {
// //           companyData = map;
// //           break;
// //         }
// //       }
// //
// //       if (companyData == null) {
// //         return VersionCheckResult.error('Company not found.');
// //       }
// //
// //       dynamic versionValue = companyData['version'];
// //       String companyVersion = versionValue?.toString() ?? '';
// //
// //       if (companyVersion.endsWith('.0')) {
// //         companyVersion = companyVersion.substring(0, companyVersion.length - 2);
// //       }
// //
// //       final isValid = (companyVersion == currentAppVersion);
// //
// //       if (isValid) {
// //         return VersionCheckResult.valid();
// //       } else {
// //         return VersionCheckResult.mismatch(
// //           appVersion: currentAppVersion,
// //           requiredVersion: companyVersion,
// //         );
// //       }
// //     } catch (e) {
// //       return VersionCheckResult.error('Could not verify app version.');
// //     }
// //   }
// //
// //   Future<bool> fetchAndCacheEmployeesForCompany(String companyCode) async {
// //     try {
// //       final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// //       debugPrint('📡 [EMPLOYEE CACHE] Fetching: $apiUrl');
// //
// //       final response = await http
// //           .get(Uri.parse(apiUrl))
// //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //       if (response.statusCode != 200) {
// //         return false;
// //       }
// //
// //       final Map<String, dynamic> data = json.decode(response.body);
// //       final List<dynamic> items = data['items'] ?? [];
// //
// //       final prefs = await SharedPreferences.getInstance();
// //       await prefs.setString('cached_employees_$companyCode', jsonEncode(items));
// //       await prefs.setString('cached_employees_company', companyCode);
// //
// //       return true;
// //     } catch (e) {
// //       debugPrint('❌ [EMPLOYEE CACHE] Error: $e');
// //       return false;
// //     }
// //   }
// //
// //   Future<LoginResult> getUserByCredentials(String userId, String password) async {
// //     try {
// //       final prefs = await SharedPreferences.getInstance();
// //       final savedCompanyCode = prefs.getString(prefCompanyCode) ?? '';
// //
// //       if (savedCompanyCode.isEmpty) {
// //         return LoginResult.noCompany();
// //       }
// //
// //       final versionCheck = await isCompanyVersionValid(savedCompanyCode);
// //       if (!versionCheck.isValid) {
// //         return LoginResult.versionMismatch(versionCheck.message);
// //       }
// //
// //       List<dynamic> items = [];
// //
// //       try {
// //         final apiUrl = RemoteConfigService.getLoginApiUrl(savedCompanyCode);
// //         final response = await http
// //             .get(Uri.parse(apiUrl))
// //             .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //         if (response.statusCode == 200) {
// //           final Map<String, dynamic> data = json.decode(response.body);
// //           items = data['items'] ?? [];
// //           await prefs.setString('cached_employees_$savedCompanyCode', jsonEncode(items));
// //           debugPrint('🌐 [LOGIN] Live data fetched from API');
// //         } else {
// //           throw Exception('Non-200 status: ${response.statusCode}');
// //         }
// //       } catch (_) {
// //         final cached = prefs.getString('cached_employees_$savedCompanyCode');
// //         if (cached != null && cached.isNotEmpty) {
// //           items = jsonDecode(cached) as List<dynamic>;
// //           debugPrint('📦 [LOGIN] Offline — using cached employee data');
// //         } else {
// //           return LoginResult.networkError();
// //         }
// //       }
// //
// //       final int? userIdInt = int.tryParse(userId);
// //
// //       for (var item in items) {
// //         final map = item as Map<String, dynamic>;
// //         final user = LoginModels.fromJson(map);
// //
// //         final bool idMatches = userIdInt != null
// //             ? user.emp_id == userIdInt
// //             : user.emp_id.toString() == userId;
// //
// //         if (!idMatches) continue;
// //
// //         final String storedPassword = map['portal_password']?.toString() ?? '';
// //         if (storedPassword != password) {
// //           return LoginResult.wrongPassword();
// //         }
// //
// //         // ── Single Device Login: Device Token Check ───────────────────────
// //         final String localToken   = await _getDeviceToken();
// //         final String? serverToken = user.device_token;
// //         debugPrint('🔑 [DEVICE CHECK] Local  token: $localToken');
// //         debugPrint('🔑 [DEVICE CHECK] Server token: $serverToken');
// //
// //         if (serverToken != null &&
// //             serverToken.isNotEmpty &&
// //             serverToken != localToken) {
// //           debugPrint('❌ [DEVICE CHECK] Token mismatch — login rejected');
// //           return LoginResult.deviceConflict();
// //         }
// //         debugPrint('✅ [DEVICE CHECK] Token OK — proceeding with login');
// //         // ─────────────────────────────────────────────────────────────────
// //
// //         if (user.end_time != null && user.end_time!.isNotEmpty) {
// //           await prefs.setString(prefCachedEndTime, user.end_time!);
// //         }
// //         await prefs.setString(
// //           prefCachedOvertime,
// //           (user.over_time != null && user.over_time!.isNotEmpty)
// //               ? user.over_time!
// //               : 'no',
// //         );
// //         if (user.shift != null && user.shift!.isNotEmpty) {
// //           await prefs.setString(prefCachedShift, user.shift!);
// //         }
// //         if (user.image_url != null && user.image_url!.isNotEmpty) {
// //           await prefs.setString(prefCachedImageUrl, user.image_url!);
// //         }
// //         if (user.dep_id != null && user.dep_id!.isNotEmpty) {
// //           await prefs.setString(prefCachedDepId, user.dep_id!);
// //         }
// //         await prefs.setString(
// //           prefCachedAllowCheckInBeforeShift,
// //           user.allow_check_in_before_shift ?? 'no',
// //         );
// //         debugPrint('📦 [LOGIN] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
// //         if (user.entry_time != null && user.entry_time!.isNotEmpty) {
// //           await prefs.setString(prefCachedEntryTime, user.entry_time!);
// //         }
// //         debugPrint('📦 [LOGIN] entry_time: ${user.entry_time}');
// //
// //         // ── Night / Day Shift Detection ───────────────────────────────────
// //         final String shiftType = _detectShiftType(user.entry_time, user.end_time);
// //         await prefs.setString(prefCachedShiftType, shiftType);
// //         debugPrint('🌙 [LOGIN] Shift type cached: $shiftType');
// //         // ─────────────────────────────────────────────────────────────────
// //
// //         postSignInDetails(
// //           empId: userId,
// //           empName: user.emp_name ?? '',
// //           companyCode: savedCompanyCode,
// //           deviceToken: localToken,
// //         );
// //
// //         // ── Refresh location cache at every successful login ──────────────────
// //         // Ensures cached_locations is always fresh so that even if the live
// //         // geofence fetch later returns 403, the fallback cache has current data.
// //         fetchAndCacheLocations(userId, savedCompanyCode);
// //         _fetchAndCacheShiftSchedule(userId, savedCompanyCode); // ✅ Day-wise shift schedule
// //
// //         // ── ✅ Prefetch Customers + Visits (+ Settings) for offline use ────────
// //         // Server par jo bhi data hai wo yahin (login ke waqt) SharedPreferences
// //         // mein cache ho jata hai, taake user baad mein offline ho to bhi
// //         // CRM/Visits ka data dikh sake.
// //         _prefetchOfflineData(userId, user.emp_name ?? '', savedCompanyCode);
// //
// //         return LoginResult.success(user);
// //       }
// //
// //       return LoginResult.notInCompany(savedCompanyCode);
// //     } catch (e) {
// //       return LoginResult.networkError();
// //     }
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // OFFLINE PREFETCH — Customers + Visits
// //   //
// //   // Login kamyab hote hi Customer aur Visit dono GET APIs call karke unka
// //   // data usi SharedPreferences key mein cache kar dete hain jo
// //   // CustomerViewModel / VisitViewModel already use karte hain
// //   // ('gps_customers_v1' / 'gps_visits_v1'). Isse jab CustomerViewModel ya
// //   // VisitViewModel banega (screen open hoga), agar us waqt internet na ho
// //   // to bhi yeh cache turant mil jayegi — fire-and-forget, login ko block
// //   // nahi karta.
// //   // ─────────────────────────────────────────────────────────────────────────
// //   static const String _customersPrefsKey = 'gps_customers_v1';
// //   static const String _visitsPrefsKey = 'gps_visits_v1';
// //
// //   static String _customersGetUrl(String empId, String companyCode) =>
// //       'http://oracle.metaxperts.net/ords/gps_workforce/customerget/get/$empId/$companyCode';
// //
// //   static String _visitsGetUrl(String empId, String companyCode) =>
// //       'http://oracle.metaxperts.net/ords/gps_workforce/cvvisitget/get/$empId/$companyCode';
// //
// //   void _prefetchOfflineData(String empId, String empName, String companyCode) {
// //     // Fire-and-forget — login flow ka wait nahi karta.
// //     unawaited(_prefetchCustomers(empId, empName, companyCode));
// //     unawaited(_prefetchVisits(empId, empName, companyCode));
// //   }
// //
// //   Future<void> _prefetchCustomers(String empId, String empName, String companyCode) async {
// //     try {
// //       final uri = Uri.parse(_customersGetUrl(empId, companyCode));
// //       debugPrint('📥 [PREFETCH] Customers GET: $uri');
// //
// //       final response = await http
// //           .get(uri, headers: {'Content-Type': 'application/json'})
// //           .timeout(const Duration(seconds: 15));
// //
// //       if (response.statusCode == 200) {
// //         final data = jsonDecode(response.body);
// //         final items = data['items'] as List? ?? data as List? ?? [];
// //
// //         final customersJson = items.map((e) {
// //           final j = e as Map<String, dynamic>;
// //           return {
// //             'id': j['customer_id']?.toString() ?? '',
// //             'empId': j['emp_id']?.toString() ?? empId,
// //             'empName': j['emp_name']?.toString() ?? empName,
// //             'companyCode': j['company_code']?.toString() ?? companyCode,
// //             'customerNo': j['customer_no']?.toString() ?? '',
// //             'name': j['customer_name']?.toString() ?? '',
// //             'mobile': j['mobile_number']?.toString() ?? '',
// //             'altMobile': j['alt_mobile']?.toString() ?? '',
// //             'email': j['email']?.toString() ?? '',
// //             'address': j['address']?.toString() ?? '',
// //             'city': j['city']?.toString() ?? '',
// //             'remarks': j['remarks']?.toString() ?? '',
// //             'posted': true,
// //           };
// //         }).toList();
// //
// //         final prefs = await SharedPreferences.getInstance();
// //         await prefs.setString(_customersPrefsKey, jsonEncode(customersJson));
// //         debugPrint('✅ [PREFETCH] ${customersJson.length} customers cached for offline use');
// //       } else {
// //         debugPrint('⚠️ [PREFETCH] Customers GET failed: ${response.statusCode}');
// //       }
// //     } catch (e) {
// //       debugPrint('❌ [PREFETCH] Customers prefetch error: $e');
// //     }
// //   }
// //
// //   Future<void> _prefetchVisits(String empId, String empName, String companyCode) async {
// //     try {
// //       final uri = Uri.parse(_visitsGetUrl(empId, companyCode));
// //       debugPrint('📥 [PREFETCH] Visits GET: $uri');
// //
// //       final response = await http
// //           .get(uri, headers: {'Content-Type': 'application/json'})
// //           .timeout(const Duration(seconds: 15));
// //
// //       if (response.statusCode == 200) {
// //         final data = jsonDecode(response.body);
// //         final items = data['items'] as List? ?? data as List? ?? [];
// //
// //         final visitsJson = items.map((e) {
// //           final j = e as Map<String, dynamic>;
// //           return {
// //             'id': j['visit_id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
// //             'visitNo': j['visit_no']?.toString() ?? '',
// //             'dbVisitId': j['visit_id']?.toString(),
// //             'companyCode': j['company_code']?.toString() ?? companyCode,
// //             'date': j['visit_date']?.toString() ?? '',
// //             'time': j['visit_time']?.toString() ?? '',
// //             'empId': j['emp_id']?.toString() ?? empId,
// //             'empName': j['emp_name']?.toString() ?? empName,
// //             'visitType': j['visit_type']?.toString() ?? 'Site Visit',
// //             'status': j['status']?.toString() ?? 'Planned',
// //             'customerId': j['customer_id']?.toString() ?? '',
// //             'customer': j['customer_name']?.toString() ?? '',
// //             'mobile': j['mobile']?.toString() ?? '',
// //             'email': j['email']?.toString() ?? '',
// //             'cnic': j['cnic']?.toString() ?? '',
// //             'address': j['address']?.toString() ?? '',
// //             'project': j['project_name']?.toString() ?? '',
// //             'propType': j['property_type']?.toString() ?? '',
// //             'location': j['pref_location']?.toString() ?? '',
// //             'propSize': j['property_size']?.toString() ?? '',
// //             'budgetFrom': (j['budget_from'] as num?)?.toDouble() ?? 0,
// //             'budgetTo': (j['budget_to'] as num?)?.toDouble() ?? 0,
// //             'timeline': j['timeline']?.toString() ?? '',
// //             'gpsStatus': j['gps_status']?.toString() ?? 'Not Captured',
// //             'gpsLat': (j['gps_lat'] as num?)?.toDouble(),
// //             'gpsLng': (j['gps_lng'] as num?)?.toDouble(),
// //             'gpsAcc': (j['gps_accuracy_m'] as num?)?.toDouble(),
// //             'response': j['response']?.toString() ?? '',
// //             'interest': j['interest_level']?.toString() ?? '',
// //             'outcome': j['outcome']?.toString() ?? '',
// //             'nextAction': j['next_action']?.toString() ?? '',
// //             'fuDate': j['next_fu_date']?.toString() ?? '',
// //             'fuTime': j['next_fu_time']?.toString() ?? '',
// //             'remarks': j['remarks']?.toString() ?? '',
// //             'photoBase64': null,
// //             'photoFileName': null,
// //             'hasSignature': (j['has_signature'] as int?) == 1,
// //             'converted': (j['is_converted'] as int?) == 1,
// //             'leadNo': j['lead_id']?.toString(),
// //             'posted': true,
// //           };
// //         }).toList();
// //
// //         final prefs = await SharedPreferences.getInstance();
// //         await prefs.setString(_visitsPrefsKey, jsonEncode(visitsJson));
// //         debugPrint('✅ [PREFETCH] ${visitsJson.length} visits cached for offline use');
// //       } else {
// //         debugPrint('⚠️ [PREFETCH] Visits GET failed: ${response.statusCode}');
// //       }
// //     } catch (e) {
// //       debugPrint('❌ [PREFETCH] Visits prefetch error: $e');
// //     }
// //   }
// //
// //   Future<void> postSignInDetails({
// //     required String empId,
// //     required String empName,
// //     required String companyCode,
// //     String deviceToken = '',
// //   }) async {
// //     final signInEndpoint = RemoteConfigService.getSignInUrl();
// //
// //     final deviceModel = await _getDeviceModel();
// //
// //     String androidVersion = 'unknown';
// //     String deviceId = 'unknown';
// //     String simInfo = 'unknown';
// //
// //     try {
// //       if (defaultTargetPlatform == TargetPlatform.android) {
// //         final androidInfo = await _deviceInfo.androidInfo;
// //         androidVersion = androidInfo.version.release;
// //         deviceId = androidInfo.id;
// //
// //         try {
// //           final status = await Permission.phone.request();
// //           if (status.isGranted) {
// //             const simChannel = MethodChannel('sim_info_channel');
// //             final String? result = await simChannel.invokeMethod<String>('getSimInfo');
// //             simInfo = result ?? 'No SIM';
// //           } else {
// //             simInfo = 'permission_denied';
// //             debugPrint('⚠️ [SIM INFO] Phone permission denied');
// //           }
// //         } catch (e) {
// //           debugPrint('⚠️ Could not get SIM info: $e');
// //           simInfo = 'unavailable';
// //         }
// //       }
// //     } catch (e) {
// //       debugPrint('⚠️ Could not get Android version/Device ID: $e');
// //     }
// //
// //     final body = jsonEncode({
// //       'emp_id':          empId,
// //       'emp_name':        empName,
// //       'company_code':    companyCode,
// //       'app_version':     2.5,
// //       'timestamp':       DateTime.now().toIso8601String(),
// //       'device_info':     deviceModel,
// //       'android_version': androidVersion,
// //       'device_id':       deviceId,
// //       'sim_info':        simInfo,
// //       'device_token':    deviceToken,   // ← Single Device Login token
// //     });
// //
// //     try {
// //       final response = await http
// //           .post(
// //         Uri.parse(signInEndpoint),
// //         headers: {'Content-Type': 'application/json'},
// //         body: body,
// //       )
// //           .timeout(const Duration(seconds: 15));
// //       debugPrint('📤 [SIGN-IN LOG] Status: ${response.statusCode}');
// //       debugPrint('📱 [SIGN-IN LOG] Device model: $deviceModel');
// //       debugPrint('📶 [SIGN-IN LOG] SIM info: $simInfo');
// //     } catch (e) {
// //       debugPrint('⚠️ [SIGN-IN LOG] Failed: $e');
// //     }
// //   }
// //
// //   Future<void> fetchAndCacheLocations(String empId, String companyCode) async {
// //     try {
// //       final locationUrl = RemoteConfigService.getGeofenceUrl(empId, companyCode);
// //
// //       final response = await http.get(
// //         Uri.parse(locationUrl),
// //         headers: {'Content-Type': 'application/json'},
// //       ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //       if (response.statusCode == 200) {
// //         final data = jsonDecode(response.body) as Map<String, dynamic>;
// //         final items = (data['items'] ?? []) as List<dynamic>;
// //         final prefs = await SharedPreferences.getInstance();
// //         await prefs.setString('cached_locations', jsonEncode(items));
// //         await prefs.setString('cached_locations_emp_id', empId);
// //       }
// //     } catch (e) {
// //       debugPrint('⚠️ [LOCATION CACHE] Failed: $e');
// //     }
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // WAGER DETAIL — fetched + cached at login time so the Wagers Detail screen
// //   // can show data offline. Cache key is scoped per emp_id + company_code.
// //   // ─────────────────────────────────────────────────────────────────────────
// //   String wagerCacheKey(String empId, String companyCode) =>
// //       '${prefCachedWagers}_${empId}_$companyCode';
// //
// //   Future<bool> fetchAndCacheWagers(String empId, String companyCode) async {
// //     try {
// //       final uri = Uri.parse(
// //         'http://oracle.metaxperts.net/ords/gps_workforce/wagerdetail/get',
// //       ).replace(queryParameters: {
// //         'emp_id': empId,
// //         'company_code': companyCode,
// //       });
// //
// //       debugPrint('📡 [WAGER CACHE] Fetching: $uri');
// //
// //       final httpClient = HttpClient()
// //         ..badCertificateCallback = (cert, host, port) => true;
// //       final ioClient = IOClient(httpClient);
// //
// //       final response = await ioClient
// //           .get(uri, headers: {'Content-Type': 'application/json'})
// //           .timeout(const Duration(seconds: 15));
// //
// //       if (response.statusCode != 200) {
// //         debugPrint('⚠️ [WAGER CACHE] Non-200: ${response.statusCode}');
// //         return false;
// //       }
// //
// //       final decoded = jsonDecode(response.body) as Map<String, dynamic>;
// //       final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];
// //
// //       final prefs = await SharedPreferences.getInstance();
// //       await prefs.setString(wagerCacheKey(empId, companyCode), jsonEncode(items));
// //
// //       debugPrint('✅ [WAGER CACHE] Cached ${items.length} wager record(s) for emp=$empId');
// //       return true;
// //     } catch (e) {
// //       debugPrint('⚠️ [WAGER CACHE] Failed (offline?): $e');
// //       return false;
// //     }
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // DAY-WISE SHIFT SCHEDULE
// //   // Endpoint: shiftdetails/get/?emp_id=&company_code=
// //   // Response: 7-row items array (one row per day of week)
// //   // Converts rows → { "Monday": { working, start_time, end_time, spans_midnight }, ... }
// //   // If API returns empty (no shift assigned for this emp) → old cached_entry_time /
// //   // cached_end_time stay untouched (automatic fallback, no extra logic needed).
// //   // DAY_OF_WEEK "MON"→"Monday" etc., START/END_TIME stored as "HH:mm" (24h).
// //   // SPANS_MIDNIGHT "Yes"/"No" → used by _applyTodayScheduleToCache() to set
// //   // cached_shift_type without recalculating.
// //   // ─────────────────────────────────────────────────────────────────────────
// //   /// BreakViewModel calls this to silently refresh cached_shift_schedule
// //   /// for already-logged-in users who have old cache without break fields.
// //   Future<void> refreshShiftSchedule(String empId, String companyCode) =>
// //       _fetchAndCacheShiftSchedule(empId, companyCode);
// //
// //   // ── Break field extractor helper ─────────────────────────────────────────
// //   // map ke andar multiple possible column names mein se pehla non-empty value dhundta hai
// //   String _extractFirstNonEmpty(Map<String, dynamic> map, List<String> keys) {
// //     for (final k in keys) {
// //       final v = map[k]?.toString().trim() ?? '';
// //       if (v.isNotEmpty && v != 'null') return v;
// //     }
// //     return '';
// //   }
// //
// //   Future<void> _fetchAndCacheShiftSchedule(
// //       String empId, String companyCode) async {
// //     try {
// //       final uri = Uri.parse(
// //         'http://oracle.metaxperts.net/ords/gps_workforce/shiftdetails/get/',
// //       ).replace(queryParameters: {
// //         'emp_id':       empId,
// //         'company_code': companyCode,
// //       });
// //
// //       debugPrint('📡 [SHIFT SCHEDULE] Fetching: $uri');
// //
// //       final response = await http
// //           .get(uri)
// //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //       if (response.statusCode != 200) {
// //         debugPrint('⚠️ [SHIFT SCHEDULE] Non-200: ${response.statusCode} — old times unchanged');
// //         return;
// //       }
// //
// //       final Map<String, dynamic> data  = json.decode(response.body);
// //       final List<dynamic>        items = data['items'] ?? [];
// //
// //       if (items.isEmpty) {
// //         // ✅ Fallback: no shift assigned — old cached_entry_time/cached_end_time stay as-is
// //         debugPrint('⚠️ [SHIFT SCHEDULE] No shift data for emp=$empId — using old flat times');
// //         return;
// //       }
// //
// //       // 3-letter abbreviation → full English day name
// //       const Map<String, String> dayMap = {
// //         'MON': 'Monday',   'TUE': 'Tuesday',  'WED': 'Wednesday',
// //         'THU': 'Thursday', 'FRI': 'Friday',   'SAT': 'Saturday',
// //         'SUN': 'Sunday',
// //       };
// //
// //       // Build keyed map: { "Monday": { working, start_time, end_time, spans_midnight, break_start, break_end } }
// //       final Map<String, dynamic> scheduleMap = {};
// //
// //       debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
// //       debugPrint('[SHIFT SCHEDULE] 🔍 Raw API keys (first row): ${items.isNotEmpty ? (items[0] as Map).keys.toList() : "N/A"}');
// //
// //       for (final item in items) {
// //         final map        = item as Map<String, dynamic>;
// //         final String raw = (map['DAY_OF_WEEK']  ?? map['day_of_week']  ?? '')
// //             .toString().toUpperCase().trim();
// //         final String day = dayMap[raw] ?? raw;
// //         if (day.isEmpty) continue;
// //
// //         // shift_day_detail columns: break_start, break_end
// //         // ORDS lowercases Oracle column names → 'break_start' / 'break_end'
// //         // UPPERCASE fallback in case ORDS config differs
// //         final String bStart = _extractFirstNonEmpty(map, const [
// //           'break_start', 'BREAK_START',
// //         ]);
// //         final String bEnd = _extractFirstNonEmpty(map, const [
// //           'break_end', 'BREAK_END',
// //         ]);
// //
// //         scheduleMap[day] = {
// //           'working':        (map['IS_WORKING_DAY'] ?? map['is_working_day'] ?? 'Yes').toString(),
// //           'start_time':     (map['START_TIME']      ?? map['start_time']     ?? '').toString(),
// //           'end_time':       (map['END_TIME']        ?? map['end_time']       ?? '').toString(),
// //           'spans_midnight': (map['SPANS_MIDNIGHT']  ?? map['spans_midnight'] ?? 'No').toString(),
// //           // ── Break window per day ────────────────────────────────────────
// //           'break_start': bStart,
// //           'break_end':   bEnd,
// //           // ────────────────────────────────────────────────────────────────
// //         };
// //
// //         debugPrint('[SHIFT SCHEDULE] 📅 $day'
// //             ' | shift: ${scheduleMap[day]!['start_time']}–${scheduleMap[day]!['end_time']}'
// //             ' | break: ${bStart.isNotEmpty ? bStart : "N/A"}–${bEnd.isNotEmpty ? bEnd : "N/A"}'
// //             ' | working: ${scheduleMap[day]!['working']}');
// //       }
// //       debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
// //
// //       final prefs = await SharedPreferences.getInstance();
// //       await prefs.setString(prefCachedShiftSchedule, jsonEncode(scheduleMap));
// //       debugPrint('✅ [SHIFT SCHEDULE] Cached ${scheduleMap.length} days for emp=$empId');
// //       debugPrint('[SHIFT SCHEDULE] 🗓️ Full cached schedule: ${jsonEncode(scheduleMap)}');
// //     } catch (e) {
// //       debugPrint('⚠️ [SHIFT SCHEDULE] Failed (offline?): $e');
// //     }
// //   }
// //
// //   Future<String?> getCachedDepId() async {
// //     final prefs = await SharedPreferences.getInstance();
// //     return prefs.getString(prefCachedDepId);
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // FULL EMPLOYEE DATA LIVE REFRESH
// //   // ─────────────────────────────────────────────────────────────────────────
// //   Future<void> refreshEmployeeDataIfOnline(String userId, String companyCode) async {
// //     try {
// //       final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// //       debugPrint('📡 [EMP REFRESH] Fetching: $apiUrl');
// //
// //       final response = await http
// //           .get(Uri.parse(apiUrl))
// //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //       if (response.statusCode != 200) {
// //         debugPrint('⚠️ [EMP REFRESH] Non-200: ${response.statusCode}');
// //         return;
// //       }
// //
// //       final Map<String, dynamic> data = json.decode(response.body);
// //       final List<dynamic> items = data['items'] ?? [];
// //       final int? userIdInt = int.tryParse(userId);
// //
// //       for (var item in items) {
// //         final map = item as Map<String, dynamic>;
// //         final user = LoginModels.fromJson(map);
// //
// //         final bool idMatches = userIdInt != null
// //             ? user.emp_id == userIdInt
// //             : user.emp_id.toString() == userId;
// //
// //         if (!idMatches) continue;
// //
// //         final prefs = await SharedPreferences.getInstance();
// //
// //         if (user.end_time != null && user.end_time!.isNotEmpty) {
// //           await prefs.setString(prefCachedEndTime, user.end_time!);
// //         }
// //         await prefs.setString(
// //           prefCachedOvertime,
// //           (user.over_time != null && user.over_time!.isNotEmpty)
// //               ? user.over_time!
// //               : 'no',
// //         );
// //         if (user.shift != null && user.shift!.isNotEmpty) {
// //           await prefs.setString(prefCachedShift, user.shift!);
// //         }
// //         if (user.image_url != null && user.image_url!.isNotEmpty) {
// //           await prefs.setString(prefCachedImageUrl, user.image_url!);
// //         }
// //         if (user.dep_id != null && user.dep_id!.isNotEmpty) {
// //           await prefs.setString(prefCachedDepId, user.dep_id!);
// //         }
// //         await prefs.setString(
// //           prefCachedAllowCheckInBeforeShift,
// //           user.allow_check_in_before_shift ?? 'no',
// //         );
// //         debugPrint('📦 [EMP REFRESH] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
// //         if (user.entry_time != null && user.entry_time!.isNotEmpty) {
// //           await prefs.setString(prefCachedEntryTime, user.entry_time!);
// //         }
// //         debugPrint('📦 [EMP REFRESH] entry_time: ${user.entry_time}');
// //
// //         // ── Night / Day Shift Detection ───────────────────────────────────
// //         // ✅ Shift type ab sirf LOGIN pe detect + save hoti hai (upar getUserByCredentials
// //         // mein). Ye periodic (har 5s) refresh function hai isliye yahan se shift type
// //         // recalculate/overwrite karna hata diya — duration-based (timer) trigger na ho.
// //         // cached_shift_type login ke waqt jo save hua wahi rehta hai.
// //         // ─────────────────────────────────────────────────────────────────
// //
// //         debugPrint('✅ [EMP REFRESH] All fields updated for emp=$userId');
// //         // ✅ Day-wise shift schedule
// //         return;
// //       }
// //
// //       debugPrint('⚠️ [EMP REFRESH] Employee $userId not found in response');
// //     } catch (e) {
// //       debugPrint('⚠️ [EMP REFRESH] Failed (offline?): $e');
// //     }
// //   }
// //
// //   Future<String?> refreshOvertimeIfOnline(String userId, String companyCode) async {
// //     try {
// //       final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// //       debugPrint('📡 [OVERTIME REFRESH] Fetching: $apiUrl');
// //
// //       final response = await http
// //           .get(Uri.parse(apiUrl))
// //           .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
// //
// //       if (response.statusCode != 200) {
// //         debugPrint('⚠️ [OVERTIME REFRESH] Non-200 status: ${response.statusCode}');
// //         return null;
// //       }
// //
// //       final Map<String, dynamic> data = json.decode(response.body);
// //       final List<dynamic> items = data['items'] ?? [];
// //       final int? userIdInt = int.tryParse(userId);
// //
// //       for (var item in items) {
// //         final map = item as Map<String, dynamic>;
// //         final user = LoginModels.fromJson(map);
// //
// //         final bool idMatches = userIdInt != null
// //             ? user.emp_id == userIdInt
// //             : user.emp_id.toString() == userId;
// //
// //         if (!idMatches) continue;
// //
// //         final String newOvertime =
// //         (user.over_time != null && user.over_time!.isNotEmpty)
// //             ? user.over_time!
// //             : 'no';
// //
// //         final prefs = await SharedPreferences.getInstance();
// //         await prefs.setString(prefCachedOvertime, newOvertime);
// //         debugPrint('✅ [OVERTIME REFRESH] Saved latest overtime: $newOvertime');
// //         return newOvertime;
// //       }
// //
// //       debugPrint('⚠️ [OVERTIME REFRESH] Employee $userId not found in API response');
// //       return null;
// //     } catch (e) {
// //       debugPrint('⚠️ [OVERTIME REFRESH] Failed (offline?): $e');
// //       return null;
// //     }
// //   }
// //
// //   Future<void> checkServerLogout(String empId, String companyCode) async {
// //     try {
// //       final uri = Uri.parse(
// //         RemoteConfigService.getLogoutCheckUrl(empId, companyCode),
// //       );
// //
// //       // debugPrint('📡 [LOGOUT CHECK] Calling: $uri');
// //
// //       final response = await http
// //           .get(uri)
// //           .timeout(const Duration(seconds: 10));
// //
// //       // debugPrint('📡 [LOGOUT CHECK] Status code: ${response.statusCode}');
// //       // debugPrint('📡 [LOGOUT CHECK] Raw body: ${response.body}');
// //
// //       if (response.statusCode != 200) {
// //         debugPrint('⚠️ [LOGOUT CHECK] Non-200 — skipping');
// //         return;
// //       }
// //
// //       final Map<String, dynamic> data = json.decode(response.body);
// //       final List<dynamic> items = data['items'] ?? [];
// //
// //       debugPrint('📡 [LOGOUT CHECK] Items count: ${items.length}');
// //
// //       if (items.isEmpty) {
// //         debugPrint('📡 [LOGOUT CHECK] No records found — no logout');
// //         return;
// //       }
// //
// //       for (var item in items) {
// //         final map = item as Map<String, dynamic>;
// //         debugPrint('📡 [LOGOUT CHECK] Record: $map');
// //       }
// //
// //       // Sab se latest record dhundo REQUEST_TIMESTAMP ke basis par
// //       Map<String, dynamic>? latestRecord;
// //       DateTime? latestTimestamp;
// //
// //       for (var item in items) {
// //         final map = item as Map<String, dynamic>;
// //         final tsRaw = (map['REQUEST_TIMESTAMP'] ?? map['request_timestamp'] ?? '').toString().trim();
// //         if (tsRaw.isEmpty) continue;
// //         try {
// //           final ts = DateTime.parse(tsRaw);
// //           if (latestTimestamp == null || ts.isAfter(latestTimestamp)) {
// //             latestTimestamp = ts;
// //             latestRecord = map;
// //           }
// //         } catch (_) {
// //           debugPrint('⚠️ [LOGOUT CHECK] Could not parse timestamp: $tsRaw');
// //         }
// //       }
// //
// //       if (latestRecord == null) {
// //         debugPrint('⚠️ [LOGOUT CHECK] No valid timestamp found — no logout');
// //         return;
// //       }
// //
// //       final latestStatus = (latestRecord['STATUS'] ?? latestRecord['status'] ?? '').toString().trim().toLowerCase();
// //       debugPrint('📡 [LOGOUT CHECK] Latest REQUEST_TIMESTAMP: $latestTimestamp');
// //       debugPrint('📡 [LOGOUT CHECK] Latest STATUS value: "$latestStatus"');
// //
// //       if (latestStatus == 'requested') {
// //         debugPrint('🔒 [LOGOUT CHECK] Latest STATUS=Requested — logging out emp=$empId');
// //         // PUT API call — latest record ki STATUS aur ACTUAL_TIMESTAMP update karo
// //         await _updateLogoutRecord(latestRecord);
// //         // Auto clock-out if user is currently clocked in (admin-requested logout only)
// //         await _autoClockOutForAdminLogout();
// //         await _performForcedLogout();
// //       } else {
// //         debugPrint('📡 [LOGOUT CHECK] Latest STATUS is not Requested — no logout');
// //       }
// //     } catch (e) {
// //       debugPrint('⚠️ [LOGOUT CHECK] Exception: $e');
// //     }
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // PUT API — Latest logout record ki STATUS=Completed aur ACTUAL_TIMESTAMP update karo
// //   // ─────────────────────────────────────────────────────────────────────────
// //   Future<void> _updateLogoutRecord(Map<String, dynamic> record) async {
// //     try {
// //       final id = record['ID'] ?? record['id'];
// //       final companyCode = record['COMPANY_CODE'] ?? record['company_code'];
// //       if (id == null) {
// //         debugPrint('⚠️ [LOGOUT UPDATE] ID not found in record — skipping PUT');
// //         return;
// //       }
// //
// //       final uri = Uri.parse(
// //         RemoteConfigService.getLogoutUpdateUrl(),
// //       );
// //
// //       final body = jsonEncode({
// //         'id': id,
// //         'status': 'Completed',
// //         'company_code': companyCode,
// //       });
// //
// //       debugPrint('📡 [LOGOUT UPDATE] PUT calling: $uri');
// //       debugPrint('📡 [LOGOUT UPDATE] Body: $body');
// //
// //       final response = await http
// //           .put(
// //         uri,
// //         headers: {'Content-Type': 'application/json'},
// //         body: body,
// //       )
// //           .timeout(const Duration(seconds: 10));
// //
// //       debugPrint('📡 [LOGOUT UPDATE] Response code: ${response.statusCode}');
// //       debugPrint('📡 [LOGOUT UPDATE] Response body: ${response.body}');
// //
// //       if (response.statusCode == 200 || response.statusCode == 204) {
// //         debugPrint('✅ [LOGOUT UPDATE] STATUS=Completed aur ACTUAL_TIMESTAMP updated for ID=$id');
// //       } else {
// //         debugPrint('⚠️ [LOGOUT UPDATE] Failed — status: ${response.statusCode}');
// //       }
// //     } catch (e) {
// //       debugPrint('⚠️ [LOGOUT UPDATE] Exception: $e');
// //     }
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // ADMIN-REQUESTED LOGOUT — Auto Clock-Out
// //   // Called ONLY when status = "Requested" from server logout check.
// //   // If user is currently clocked in, performs auto clock-out (trigger = 0)
// //   // and posts clock-out data exactly as the normal auto clock-out flow does,
// //   // BEFORE the forced logout clears SharedPreferences.
// //   // ─────────────────────────────────────────────────────────────────────────
// //   Future<void> _autoClockOutForAdminLogout() async {
// //     try {
// //       final prefs = await SharedPreferences.getInstance();
// //       final bool isClockedIn = prefs.getBool('isClockedIn') ?? false;
// //
// //       if (!isClockedIn) {
// //         debugPrint('🔒 [ADMIN LOGOUT] User not clocked in — skipping auto clock-out');
// //         return;
// //       }
// //
// //       debugPrint('🔒 [ADMIN LOGOUT] User is clocked in — performing auto clock-out before forced logout');
// //
// //       // Read empId — stored as int by login_view_model, so use get() for dynamic access
// //       final String empId = prefs.get('emp_id')?.toString() ?? '';
// //       final DateTime clockOutTime = DateTime.now();
// //       const String reason = 'auto clockout admin logout';
// //
// //       // Set trigger = 0 (mark as clocked out in SharedPreferences)
// //       await prefs.setBool('isClockedIn', false);
// //
// //       // Save clock-out data exactly as the normal auto clock-out flow does
// //       await prefs.setString('fastClockOutTime', clockOutTime.toIso8601String());
// //       await prefs.setDouble('fastClockOutDistance', 0.0);
// //       await prefs.setString('fastClockOutReason', reason);
// //       await prefs.setBool('hasFastClockOutData', true);
// //       await prefs.setBool('clockOutPending', true);
// //
// //       // Post via AttendanceOutViewModel — same call as timer_card._handleAutoClockOut
// //       try {
// //         final attendanceOutVM = Get.find<AttendanceOutViewModel>();
// //         await attendanceOutVM.fastSaveAttendanceOut(
// //           empId:         empId,
// //           clockOutTime:  clockOutTime,
// //           totalDistance: 0.0,
// //           isAuto:        true,
// //           reason:        reason,
// //         );
// //         debugPrint('✅ [ADMIN LOGOUT] Auto clock-out posted successfully for emp=$empId');
// //       } catch (e) {
// //         debugPrint('⚠️ [ADMIN LOGOUT] Could not post clock-out via ViewModel: $e');
// //       }
// //     } catch (e) {
// //       debugPrint('⚠️ [ADMIN LOGOUT] Auto clock-out exception: $e');
// //     }
// //   }
// //
// //   // ─────────────────────────────────────────────────────────────────────────
// //   // FORCED LOGOUT HELPER
// //   // Biometric keys preserve karta hai, baqi sab clear karta hai.
// //   // ─────────────────────────────────────────────────────────────────────────
// //   Future<void> _performForcedLogout() async {
// //     final prefs = await SharedPreferences.getInstance();
// //
// //     // Biometric keys save karo
// //     final biometricEnabled  = prefs.getBool(prefBiometricEnabled);
// //     final biometricUserId   = prefs.getString(prefBiometricUserId);
// //     final biometricPassword = prefs.getString(prefBiometricPassword);
// //
// //     await prefs.clear();
// //
// //     if (biometricEnabled == true &&
// //         biometricUserId   != null &&
// //         biometricPassword != null) {
// //       await prefs.setBool(prefBiometricEnabled,   true);
// //       await prefs.setString(prefBiometricUserId,   biometricUserId);
// //       await prefs.setString(prefBiometricPassword, biometricPassword);
// //     }
// //
// //     Get.offAll(() => const CodeScreen());
// //   }
// // }
// //
// // enum LoginStatus { success, notInCompany, wrongPassword, noCompany, networkError, versionMismatch, deviceConflict }
// //
// // class LoginResult {
// //   final LoginStatus status;
// //   final LoginModels? user;
// //   final String? companyCode;
// //   final String? errorMessage;
// //
// //   LoginResult._({required this.status, this.user, this.companyCode, this.errorMessage});
// //
// //   factory LoginResult.success(LoginModels user) =>
// //       LoginResult._(status: LoginStatus.success, user: user);
// //
// //   factory LoginResult.notInCompany(String code) =>
// //       LoginResult._(status: LoginStatus.notInCompany, companyCode: code);
// //
// //   factory LoginResult.wrongPassword() =>
// //       LoginResult._(status: LoginStatus.wrongPassword);
// //
// //   factory LoginResult.noCompany() =>
// //       LoginResult._(status: LoginStatus.noCompany);
// //
// //   factory LoginResult.networkError() =>
// //       LoginResult._(status: LoginStatus.networkError);
// //
// //   factory LoginResult.versionMismatch([String? message]) =>
// //       LoginResult._(status: LoginStatus.versionMismatch, errorMessage: message);
// //
// //   factory LoginResult.deviceConflict() =>
// //       LoginResult._(status: LoginStatus.deviceConflict);
// //
// //   bool get isSuccess => status == LoginStatus.success;
// // }
// //
// // class VersionCheckResult {
// //   final bool isValid;
// //   final String message;
// //
// //   VersionCheckResult._({required this.isValid, required this.message});
// //
// //   factory VersionCheckResult.valid() =>
// //       VersionCheckResult._(isValid: true, message: '');
// //
// //   factory VersionCheckResult.mismatch({
// //     required String appVersion,
// //     required String requiredVersion,
// //   }) =>
// //       VersionCheckResult._(
// //         isValid: false,
// //         message: 'App version mismatch. Please update the app.',
// //       );
// //
// //   factory VersionCheckResult.error(String reason) =>
// //       VersionCheckResult._(isValid: false, message: reason);
// // }
//
//
// // lib/Repositories/login_repository.dart
//
// import 'dart:async';
// import 'dart:convert';
// import 'dart:io';
// import 'package:flutter/foundation.dart';
// import 'package:flutter/services.dart';
// import 'package:get/get.dart';
// import 'package:http/http.dart' as http;
// import 'package:http/io_client.dart';
// import 'package:shared_preferences/shared_preferences.dart';
// import 'package:device_info_plus/device_info_plus.dart';
// import 'package:permission_handler/permission_handler.dart';
// import '../../Models/LoginModels/login_models.dart';
// import '../../Services/biometric_service.dart';
// import '../../Services/remote_config_service.dart';
// import '../../ViewModels/attendance_out_view_model.dart';
// import '../../constants.dart';
// import '../../Screens/code_screen.dart';
//
// class LoginRepository extends GetxService {
//
// static const String prefCachedEndTime = 'cached_end_time';
// static const String prefCachedOvertime = 'cached_overtime';
// static const String prefCachedShift = 'cached_shift';
// static const String prefCachedImageUrl = 'cached_image_url';
// static const String prefCachedDepId = 'cached_dep_id';
// static const String prefCachedAllowCheckInBeforeShift = 'cached_allow_check_in_before_shift';
// static const String prefCachedEntryTime = 'cached_entry_time';
// static const String prefCachedShiftType = 'cached_shift_type';
// static const String prefCachedWagers = 'cached_wagers';
// static const String prefCachedShiftSchedule = 'cached_shift_schedule';
// static const String currentAppVersion = "2.5";
//
// final DeviceInfoPlugin _deviceInfo = DeviceInfoPlugin();
//
// // ─────────────────────────────────────────────────────────────────────────
// // OFFLINE PREFETCH — Customers + Visits + Followups
// // ─────────────────────────────────────────────────────────────────────────
// static const String _customersPrefsKey = 'gps_customers_v1';
// static const String _visitsPrefsKey = 'gps_visits_v1';
// static const String _followupsPrefsKey = 'gps_followups_v1';
//
//   static String _customersGetUrl(String companyCode) =>
//       'http://oracle.metaxperts.net/ords/gps_workforce/customerget/get/$companyCode';
//
// static String _visitsGetUrl(String empId, String companyCode) =>
// 'http://oracle.metaxperts.net/ords/gps_workforce/cvvisitget/get/$empId/$companyCode';
//
// static String _followupsGetUrl(String empId, String companyCode) =>
// 'http://oracle.metaxperts.net/ords/gps_workforce/cvfollowupget/get/$empId/$companyCode';
//
// void _prefetchOfflineData(String empId, String empName, String companyCode) {
// unawaited(_prefetchCustomers(empId, empName, companyCode));
// unawaited(_prefetchVisits(empId, empName, companyCode));
// unawaited(_prefetchFollowups(empId, empName, companyCode));
// }
//
//   Future<void> _prefetchCustomers(String empId, String empName, String companyCode) async {
//     try {
//       // ✅ Updated: Only companyCode
//       final uri = Uri.parse(_customersGetUrl(companyCode));
//       debugPrint('📥 [PREFETCH] Customers GET: $uri');
//
//       final response = await http
//           .get(uri, headers: {'Content-Type': 'application/json'})
//           .timeout(const Duration(seconds: 15));
//
//       if (response.statusCode == 200) {
//         final data = jsonDecode(response.body);
//         final items = data['items'] as List? ?? data as List? ?? [];
//
//         final customersJson = items.map((e) {
//           final j = e as Map<String, dynamic>;
//           return {
//             'id': j['customer_id']?.toString() ?? '',
//             'empId': j['emp_id']?.toString() ?? empId,
//             'empName': j['emp_name']?.toString() ?? empName,
//             'companyCode': j['company_code']?.toString() ?? companyCode,
//             'customerNo': j['customer_no']?.toString() ?? '',
//             'name': j['customer_name']?.toString() ?? '',
//             'mobile': j['mobile_number']?.toString() ?? '',
//             'altMobile': j['alt_mobile']?.toString() ?? '',
//             'email': j['email']?.toString() ?? '',
//             'address': j['address']?.toString() ?? '',
//             'city': j['city']?.toString() ?? '',
//             'remarks': j['remarks']?.toString() ?? '',
//             'posted': true,
//           };
//         }).toList();
//
//         final prefs = await SharedPreferences.getInstance();
//         await prefs.setString(_customersPrefsKey, jsonEncode(customersJson));
//         debugPrint('✅ [PREFETCH] ${customersJson.length} customers cached for offline use');
//       } else {
//         debugPrint('⚠️ [PREFETCH] Customers GET failed: ${response.statusCode}');
//       }
//     } catch (e) {
//       debugPrint('❌ [PREFETCH] Customers prefetch error: $e');
//     }
//   }
//
// Future<void> _prefetchVisits(String empId, String empName, String companyCode) async {
// try {
// final uri = Uri.parse(_visitsGetUrl(empId, companyCode));
// debugPrint('📥 [PREFETCH] Visits GET: $uri');
//
// final response = await http
//     .get(uri, headers: {'Content-Type': 'application/json'})
//     .timeout(const Duration(seconds: 15));
//
// if (response.statusCode == 200) {
// final data = jsonDecode(response.body);
// final items = data['items'] as List? ?? data as List? ?? [];
//
// final visitsJson = items.map((e) {
// final j = e as Map<String, dynamic>;
// return {
// 'id': j['visit_id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
// 'visitNo': j['visit_no']?.toString() ?? '',
// 'dbVisitId': j['visit_id']?.toString(),
// 'companyCode': j['company_code']?.toString() ?? companyCode,
// 'date': j['visit_date']?.toString() ?? '',
// 'time': j['visit_time']?.toString() ?? '',
// 'empId': j['emp_id']?.toString() ?? empId,
// 'empName': j['emp_name']?.toString() ?? empName,
// 'visitType': j['visit_type']?.toString() ?? 'Site Visit',
// 'status': j['status']?.toString() ?? 'Planned',
// 'customerId': j['customer_id']?.toString() ?? '',
// 'customer': j['customer_name']?.toString() ?? '',
// 'mobile': j['mobile']?.toString() ?? '',
// 'email': j['email']?.toString() ?? '',
// 'cnic': j['cnic']?.toString() ?? '',
// 'address': j['address']?.toString() ?? '',
// 'project': j['project_name']?.toString() ?? '',
// 'propType': j['property_type']?.toString() ?? '',
// 'location': j['pref_location']?.toString() ?? '',
// 'propSize': j['property_size']?.toString() ?? '',
// 'budgetFrom': (j['budget_from'] as num?)?.toDouble() ?? 0,
// 'budgetTo': (j['budget_to'] as num?)?.toDouble() ?? 0,
// 'timeline': j['timeline']?.toString() ?? '',
// 'gpsStatus': j['gps_status']?.toString() ?? 'Not Captured',
// 'gpsLat': (j['gps_lat'] as num?)?.toDouble(),
// 'gpsLng': (j['gps_lng'] as num?)?.toDouble(),
// 'gpsAcc': (j['gps_accuracy_m'] as num?)?.toDouble(),
// 'response': j['response']?.toString() ?? '',
// 'interest': j['interest_level']?.toString() ?? '',
// 'outcome': j['outcome']?.toString() ?? '',
// 'nextAction': j['next_action']?.toString() ?? '',
// 'fuDate': j['next_fu_date']?.toString() ?? '',
// 'fuTime': j['next_fu_time']?.toString() ?? '',
// 'remarks': j['remarks']?.toString() ?? '',
// 'photoBase64': null,
// 'photoFileName': null,
// 'hasSignature': (j['has_signature'] as int?) == 1,
// 'converted': (j['is_converted'] as int?) == 1,
// 'leadNo': j['lead_id']?.toString(),
// 'posted': true,
// };
// }).toList();
//
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString(_visitsPrefsKey, jsonEncode(visitsJson));
// debugPrint('✅ [PREFETCH] ${visitsJson.length} visits cached for offline use');
// } else {
// debugPrint('⚠️ [PREFETCH] Visits GET failed: ${response.statusCode}');
// }
// } catch (e) {
// debugPrint('❌ [PREFETCH] Visits prefetch error: $e');
// }
// }
//
// Future<void> _prefetchFollowups(String empId, String empName, String companyCode) async {
// try {
// final uri = Uri.parse(_followupsGetUrl(empId, companyCode));
// debugPrint('📥 [PREFETCH] Followups GET: $uri');
//
// final response = await http
//     .get(uri, headers: {'Content-Type': 'application/json'})
//     .timeout(const Duration(seconds: 15));
//
// if (response.statusCode == 200) {
// final data = jsonDecode(response.body);
// final items = data['items'] as List? ?? data as List? ?? [];
//
// final followupsJson = items.map((e) {
// final j = e as Map<String, dynamic>;
// return {
// 'id': j['followup_id']?.toString() ?? '',
// 'fuNo': j['followup_no']?.toString() ?? '',
// 'companyCode': j['company_code']?.toString() ?? companyCode,
// 'visitNo': j['visit_no']?.toString(),
// 'visitId': j['visit_id']?.toString(),
// 'customer': j['customer_name']?.toString() ?? '',
// 'mobile': j['mobile']?.toString() ?? '',
// 'empId': j['emp_id']?.toString() ?? empId,
// 'empName': j['emp_name']?.toString() ?? empName,
// 'date': j['followup_date']?.toString() ?? '',
// 'time': j['followup_time']?.toString() ?? '',
// 'method': j['method']?.toString() ?? 'Phone Call',
// 'priority': j['priority']?.toString() ?? 'Medium',
// 'reminder': j['reminder']?.toString() ?? '1 Hour Before',
// 'purpose': j['purpose']?.toString() ?? '',
// 'notes': j['notes']?.toString() ?? '',
// 'status': j['status']?.toString() ?? 'Pending',
// 'result': j['result']?.toString(),
// 'resultResponse': j['result_response']?.toString(),
// 'resultRemarks': j['result_remarks']?.toString(),
// 'nextFuNo': j['next_fu_id']?.toString(),
// 'posted': true,
// };
// }).toList();
//
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString(_followupsPrefsKey, jsonEncode(followupsJson));
// debugPrint('✅ [PREFETCH] ${followupsJson.length} followups cached for offline use');
// } else {
// debugPrint('⚠️ [PREFETCH] Followups GET failed: ${response.statusCode}');
// }
// } catch (e) {
// debugPrint('❌ [PREFETCH] Followups prefetch error: $e');
// }
// }
//
// Future<String> _getDeviceModel() async {
// try {
// if (defaultTargetPlatform == TargetPlatform.android) {
// final androidInfo = await _deviceInfo.androidInfo;
// return androidInfo.model;
// } else if (defaultTargetPlatform == TargetPlatform.iOS) {
// final iosInfo = await _deviceInfo.iosInfo;
// return iosInfo.model;
// }
// } catch (e) {
// debugPrint('⚠️ Could not get device model: $e');
// }
// return 'unknown';
// }
//
// // ─────────────────────────────────────────────────────────────────────────
// // DEVICE TOKEN — Single Device Login
// // ─────────────────────────────────────────────────────────────────────────
// Future<String> _getDeviceToken() async {
// final prefs = await SharedPreferences.getInstance();
// String? token = prefs.getString('local_device_token');
// if (token == null || token.isEmpty) {
// try {
// if (defaultTargetPlatform == TargetPlatform.android) {
// final androidInfo = await _deviceInfo.androidInfo;
// token = '${androidInfo.id}_${androidInfo.model}_${androidInfo.brand}';
// } else if (defaultTargetPlatform == TargetPlatform.iOS) {
// final iosInfo = await _deviceInfo.iosInfo;
// token = iosInfo.identifierForVendor ?? 'ios_unknown';
// } else {
// token = 'unknown_device';
// }
// } catch (e) {
// debugPrint('⚠️ [DEVICE TOKEN] Could not generate: $e');
// token = 'unknown_device';
// }
// await prefs.setString('local_device_token', token!);
// debugPrint('🔑 [DEVICE TOKEN] Generated & cached: $token');
// } else {
// debugPrint('🔑 [DEVICE TOKEN] Loaded from cache: $token');
// }
// return token!;
// }
//
// // ─────────────────────────────────────────────────────────────────────────
// // NIGHT / DAY SHIFT DETECTION HELPERS
// // ─────────────────────────────────────────────────────────────────────────
// List<int>? _parseTimeLR(String raw) {
// try {
// final String upper = raw.trim().toUpperCase();
// final bool isPM = upper.contains('PM');
// final bool isAM = upper.contains('AM');
// final String cleaned = upper
//     .replaceAll('PM', '')
//     .replaceAll('AM', '')
//     .trim();
// final List<String> parts = cleaned.split(':');
// if (parts.length < 2) return null;
// int? hour = int.tryParse(parts[0].trim());
// int? minute = int.tryParse(parts[1].trim().split(RegExp(r'\s+'))[0]);
// if (hour == null || minute == null) return null;
// if (isPM && hour != 12) hour += 12;
// if (isAM && hour == 12) hour = 0;
// return [hour, minute];
// } catch (e) {
// debugPrint('⚠️ [PARSE TIME LR] Error: $e  raw="$raw"');
// return null;
// }
// }
//
// String _detectShiftType(String? entryTime, String? endTime) {
// debugPrint('');
// debugPrint('══════════════════════════════════════════════════════');
// debugPrint('🌙 [SHIFT DETECT] ===== START =====');
// debugPrint('🌙 [SHIFT DETECT] entry_time raw = "$entryTime"');
// debugPrint('🌙 [SHIFT DETECT] end_time   raw = "$endTime"');
//
// if (entryTime == null || entryTime.isEmpty ||
// endTime == null || endTime.isEmpty) {
// debugPrint('🌙 [SHIFT DETECT] ⚠️ One or both times missing → defaulting to Day Shift ☀️');
// debugPrint('══════════════════════════════════════════════════════');
// debugPrint('');
// return 'Day Shift';
// }
//
// final List<int>? ep = _parseTimeLR(entryTime);
// final List<int>? endp = _parseTimeLR(endTime);
//
// if (ep == null || endp == null) {
// debugPrint('🌙 [SHIFT DETECT] ⚠️ Could not parse times → defaulting to Day Shift ☀️');
// debugPrint('══════════════════════════════════════════════════════');
// debugPrint('');
// return 'Day Shift';
// }
//
// final int entryTotalMin = ep[0] * 60 + ep[1];
// final int endTotalMin = endp[0] * 60 + endp[1];
// final bool isNight = endTotalMin <= entryTotalMin;
//
// debugPrint('🌙 [SHIFT DETECT] entry parsed → ${ep[0]}h ${ep[1]}m  (totalMin=$entryTotalMin)');
// debugPrint('🌙 [SHIFT DETECT] end   parsed → ${endp[0]}h ${endp[1]}m  (totalMin=$endTotalMin)');
// debugPrint('🌙 [SHIFT DETECT] endMin <= entryMin ? $isNight (crosses midnight = night shift)');
// debugPrint('🌙 [SHIFT DETECT] ✅ RESULT → ${isNight ? "NIGHT SHIFT 🌙" : "DAY SHIFT ☀️"}');
// debugPrint('══════════════════════════════════════════════════════');
// debugPrint('');
//
// return isNight ? 'Night Shift' : 'Day Shift';
// }
//
// Future<VersionCheckResult> isCompanyVersionValid(String companyCode) async {
// try {
// final apiUrl = RemoteConfigService.getCompanyValidationUrl(companyCode);
// debugPrint('📡 [VERSION CHECK] URL: $apiUrl');
//
// final response = await http
//     .get(Uri.parse(apiUrl))
//     .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode != 200) {
// return VersionCheckResult.error('Server error. Please try again.');
// }
//
// final Map<String, dynamic> data = json.decode(response.body);
// final List<dynamic> items = data['items'] ?? [];
//
// if (items.isEmpty) {
// return VersionCheckResult.error('Company "$companyCode" not found.');
// }
//
// Map<String, dynamic>? companyData;
// for (var item in items) {
// final map = item as Map<String, dynamic>;
// if (map['company_code'] == companyCode) {
// companyData = map;
// break;
// }
// }
//
// if (companyData == null) {
// return VersionCheckResult.error('Company not found.');
// }
//
// dynamic versionValue = companyData['version'];
// String companyVersion = versionValue?.toString() ?? '';
//
// if (companyVersion.endsWith('.0')) {
// companyVersion = companyVersion.substring(0, companyVersion.length - 2);
// }
//
// final isValid = (companyVersion == currentAppVersion);
//
// if (isValid) {
// return VersionCheckResult.valid();
// } else {
// return VersionCheckResult.mismatch(
// appVersion: currentAppVersion,
// requiredVersion: companyVersion,
// );
// }
// } catch (e) {
// return VersionCheckResult.error('Could not verify app version.');
// }
// }
//
// Future<bool> fetchAndCacheEmployeesForCompany(String companyCode) async {
// try {
// final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// debugPrint('📡 [EMPLOYEE CACHE] Fetching: $apiUrl');
//
// final response = await http
//     .get(Uri.parse(apiUrl))
//     .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode != 200) {
// return false;
// }
//
// final Map<String, dynamic> data = json.decode(response.body);
// final List<dynamic> items = data['items'] ?? [];
//
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString('cached_employees_$companyCode', jsonEncode(items));
// await prefs.setString('cached_employees_company', companyCode);
//
// return true;
// } catch (e) {
// debugPrint('❌ [EMPLOYEE CACHE] Error: $e');
// return false;
// }
// }
//
// Future<LoginResult> getUserByCredentials(String userId, String password) async {
// try {
// final prefs = await SharedPreferences.getInstance();
// final savedCompanyCode = prefs.getString(prefCompanyCode) ?? '';
//
// if (savedCompanyCode.isEmpty) {
// return LoginResult.noCompany();
// }
//
// final versionCheck = await isCompanyVersionValid(savedCompanyCode);
// if (!versionCheck.isValid) {
// return LoginResult.versionMismatch(versionCheck.message);
// }
//
// List<dynamic> items = [];
//
// try {
// final apiUrl = RemoteConfigService.getLoginApiUrl(savedCompanyCode);
// final response = await http
//     .get(Uri.parse(apiUrl))
//     .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode == 200) {
// final Map<String, dynamic> data = json.decode(response.body);
// items = data['items'] ?? [];
// await prefs.setString('cached_employees_$savedCompanyCode', jsonEncode(items));
// debugPrint('🌐 [LOGIN] Live data fetched from API');
// } else {
// throw Exception('Non-200 status: ${response.statusCode}');
// }
// } catch (_) {
// final cached = prefs.getString('cached_employees_$savedCompanyCode');
// if (cached != null && cached.isNotEmpty) {
// items = jsonDecode(cached) as List<dynamic>;
// debugPrint('📦 [LOGIN] Offline — using cached employee data');
// } else {
// return LoginResult.networkError();
// }
// }
//
// final int? userIdInt = int.tryParse(userId);
//
// for (var item in items) {
// final map = item as Map<String, dynamic>;
// final user = LoginModels.fromJson(map);
//
// final bool idMatches = userIdInt != null
// ? user.emp_id == userIdInt
//     : user.emp_id.toString() == userId;
//
// if (!idMatches) continue;
//
// final String storedPassword = map['portal_password']?.toString() ?? '';
// if (storedPassword != password) {
// return LoginResult.wrongPassword();
// }
//
// // ── Single Device Login: Device Token Check ───────────────────────
// final String localToken = await _getDeviceToken();
// final String? serverToken = user.device_token;
// debugPrint('🔑 [DEVICE CHECK] Local  token: $localToken');
// debugPrint('🔑 [DEVICE CHECK] Server token: $serverToken');
//
// if (serverToken != null &&
// serverToken.isNotEmpty &&
// serverToken != localToken) {
// debugPrint('❌ [DEVICE CHECK] Token mismatch — login rejected');
// return LoginResult.deviceConflict();
// }
// debugPrint('✅ [DEVICE CHECK] Token OK — proceeding with login');
// // ─────────────────────────────────────────────────────────────────
//
// if (user.end_time != null && user.end_time!.isNotEmpty) {
// await prefs.setString(prefCachedEndTime, user.end_time!);
// }
// await prefs.setString(
// prefCachedOvertime,
// (user.over_time != null && user.over_time!.isNotEmpty)
// ? user.over_time!
//     : 'no',
// );
// if (user.shift != null && user.shift!.isNotEmpty) {
// await prefs.setString(prefCachedShift, user.shift!);
// }
// if (user.image_url != null && user.image_url!.isNotEmpty) {
// await prefs.setString(prefCachedImageUrl, user.image_url!);
// }
// if (user.dep_id != null && user.dep_id!.isNotEmpty) {
// await prefs.setString(prefCachedDepId, user.dep_id!);
// }
// await prefs.setString(
// prefCachedAllowCheckInBeforeShift,
// user.allow_check_in_before_shift ?? 'no',
// );
// debugPrint('📦 [LOGIN] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
// if (user.entry_time != null && user.entry_time!.isNotEmpty) {
// await prefs.setString(prefCachedEntryTime, user.entry_time!);
// }
// debugPrint('📦 [LOGIN] entry_time: ${user.entry_time}');
//
// // ── Night / Day Shift Detection ───────────────────────────────────
// final String shiftType = _detectShiftType(user.entry_time, user.end_time);
// await prefs.setString(prefCachedShiftType, shiftType);
// debugPrint('🌙 [LOGIN] Shift type cached: $shiftType');
// // ─────────────────────────────────────────────────────────────────
//
// postSignInDetails(
// empId: userId,
// empName: user.emp_name ?? '',
// companyCode: savedCompanyCode,
// deviceToken: localToken,
// );
//
// // ── Refresh location cache at every successful login ──────────────
// fetchAndCacheLocations(userId, savedCompanyCode);
// _fetchAndCacheShiftSchedule(userId, savedCompanyCode);
//
// // ── Prefetch Customers + Visits + Followups ──────────────────────
// _prefetchOfflineData(userId, user.emp_name ?? '', savedCompanyCode);
//
// return LoginResult.success(user);
// }
//
// return LoginResult.notInCompany(savedCompanyCode);
// } catch (e) {
// return LoginResult.networkError();
// }
// }
//
// Future<void> postSignInDetails({
// required String empId,
// required String empName,
// required String companyCode,
// String deviceToken = '',
// }) async {
// final signInEndpoint = RemoteConfigService.getSignInUrl();
//
// final deviceModel = await _getDeviceModel();
//
// String androidVersion = 'unknown';
// String deviceId = 'unknown';
// String simInfo = 'unknown';
//
// try {
// if (defaultTargetPlatform == TargetPlatform.android) {
// final androidInfo = await _deviceInfo.androidInfo;
// androidVersion = androidInfo.version.release;
// deviceId = androidInfo.id;
//
// try {
// final status = await Permission.phone.request();
// if (status.isGranted) {
// const simChannel = MethodChannel('sim_info_channel');
// final String? result = await simChannel.invokeMethod<String>('getSimInfo');
// simInfo = result ?? 'No SIM';
// } else {
// simInfo = 'permission_denied';
// debugPrint('⚠️ [SIM INFO] Phone permission denied');
// }
// } catch (e) {
// debugPrint('⚠️ Could not get SIM info: $e');
// simInfo = 'unavailable';
// }
// }
// } catch (e) {
// debugPrint('⚠️ Could not get Android version/Device ID: $e');
// }
//
// final body = jsonEncode({
// 'emp_id': empId,
// 'emp_name': empName,
// 'company_code': companyCode,
// 'app_version': 2.5,
// 'timestamp': DateTime.now().toIso8601String(),
// 'device_info': deviceModel,
// 'android_version': androidVersion,
// 'device_id': deviceId,
// 'sim_info': simInfo,
// 'device_token': deviceToken,
// });
//
// try {
// final response = await http
//     .post(
// Uri.parse(signInEndpoint),
// headers: {'Content-Type': 'application/json'},
// body: body,
// )
//     .timeout(const Duration(seconds: 15));
// debugPrint('📤 [SIGN-IN LOG] Status: ${response.statusCode}');
// debugPrint('📱 [SIGN-IN LOG] Device model: $deviceModel');
// debugPrint('📶 [SIGN-IN LOG] SIM info: $simInfo');
// } catch (e) {
// debugPrint('⚠️ [SIGN-IN LOG] Failed: $e');
// }
// }
//
// Future<void> fetchAndCacheLocations(String empId, String companyCode) async {
// try {
// final locationUrl = RemoteConfigService.getGeofenceUrl(empId, companyCode);
//
// final response = await http.get(
// Uri.parse(locationUrl),
// headers: {'Content-Type': 'application/json'},
// ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode == 200) {
// final data = jsonDecode(response.body) as Map<String, dynamic>;
// final items = (data['items'] ?? []) as List<dynamic>;
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString('cached_locations', jsonEncode(items));
// await prefs.setString('cached_locations_emp_id', empId);
// }
// } catch (e) {
// debugPrint('⚠️ [LOCATION CACHE] Failed: $e');
// }
// }
//
// // ─────────────────────────────────────────────────────────────────────────
// // WAGER DETAIL
// // ─────────────────────────────────────────────────────────────────────────
// String wagerCacheKey(String empId, String companyCode) =>
// '${prefCachedWagers}_${empId}_$companyCode';
//
// Future<bool> fetchAndCacheWagers(String empId, String companyCode) async {
// try {
// final uri = Uri.parse(
// 'http://oracle.metaxperts.net/ords/gps_workforce/wagerdetail/get',
// ).replace(queryParameters: {
// 'emp_id': empId,
// 'company_code': companyCode,
// });
//
// debugPrint('📡 [WAGER CACHE] Fetching: $uri');
//
// final httpClient = HttpClient()
// ..badCertificateCallback = (cert, host, port) => true;
// final ioClient = IOClient(httpClient);
//
// final response = await ioClient
//     .get(uri, headers: {'Content-Type': 'application/json'})
//     .timeout(const Duration(seconds: 15));
//
// if (response.statusCode != 200) {
// debugPrint('⚠️ [WAGER CACHE] Non-200: ${response.statusCode}');
// return false;
// }
//
// final decoded = jsonDecode(response.body) as Map<String, dynamic>;
// final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];
//
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString(wagerCacheKey(empId, companyCode), jsonEncode(items));
//
// debugPrint('✅ [WAGER CACHE] Cached ${items.length} wager record(s) for emp=$empId');
// return true;
// } catch (e) {
// debugPrint('⚠️ [WAGER CACHE] Failed (offline?): $e');
// return false;
// }
// }
//
// // ─────────────────────────────────────────────────────────────────────────
// // DAY-WISE SHIFT SCHEDULE
// // ─────────────────────────────────────────────────────────────────────────
// Future<void> refreshShiftSchedule(String empId, String companyCode) =>
// _fetchAndCacheShiftSchedule(empId, companyCode);
//
// String _extractFirstNonEmpty(Map<String, dynamic> map, List<String> keys) {
// for (final k in keys) {
// final v = map[k]?.toString().trim() ?? '';
// if (v.isNotEmpty && v != 'null') return v;
// }
// return '';
// }
//
// Future<void> _fetchAndCacheShiftSchedule(
// String empId, String companyCode) async {
// try {
// final uri = Uri.parse(
// 'http://oracle.metaxperts.net/ords/gps_workforce/shiftdetails/get/',
// ).replace(queryParameters: {
// 'emp_id': empId,
// 'company_code': companyCode,
// });
//
// debugPrint('📡 [SHIFT SCHEDULE] Fetching: $uri');
//
// final response = await http
//     .get(uri)
//     .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode != 200) {
// debugPrint('⚠️ [SHIFT SCHEDULE] Non-200: ${response.statusCode} — old times unchanged');
// return;
// }
//
// final Map<String, dynamic> data = json.decode(response.body);
// final List<dynamic> items = data['items'] ?? [];
//
// if (items.isEmpty) {
// debugPrint('⚠️ [SHIFT SCHEDULE] No shift data for emp=$empId — using old flat times');
// return;
// }
//
// const Map<String, String> dayMap = {
// 'MON': 'Monday', 'TUE': 'Tuesday', 'WED': 'Wednesday',
// 'THU': 'Thursday', 'FRI': 'Friday', 'SAT': 'Saturday',
// 'SUN': 'Sunday',
// };
//
// final Map<String, dynamic> scheduleMap = {};
//
// debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
// debugPrint('[SHIFT SCHEDULE] 🔍 Raw API keys (first row): ${items.isNotEmpty ? (items[0] as Map).keys.toList() : "N/A"}');
//
// for (final item in items) {
// final map = item as Map<String, dynamic>;
// final String raw = (map['DAY_OF_WEEK'] ?? map['day_of_week'] ?? '')
//     .toString().toUpperCase().trim();
// final String day = dayMap[raw] ?? raw;
// if (day.isEmpty) continue;
//
// final String bStart = _extractFirstNonEmpty(map, const [
// 'break_start', 'BREAK_START',
// ]);
// final String bEnd = _extractFirstNonEmpty(map, const [
// 'break_end', 'BREAK_END',
// ]);
//
// scheduleMap[day] = {
// 'working': (map['IS_WORKING_DAY'] ?? map['is_working_day'] ?? 'Yes').toString(),
// 'start_time': (map['START_TIME'] ?? map['start_time'] ?? '').toString(),
// 'end_time': (map['END_TIME'] ?? map['end_time'] ?? '').toString(),
// 'spans_midnight': (map['SPANS_MIDNIGHT'] ?? map['spans_midnight'] ?? 'No').toString(),
// 'break_start': bStart,
// 'break_end': bEnd,
// };
//
// debugPrint('[SHIFT SCHEDULE] 📅 $day'
// ' | shift: ${scheduleMap[day]!['start_time']}–${scheduleMap[day]!['end_time']}'
// ' | break: ${bStart.isNotEmpty ? bStart : "N/A"}–${bEnd.isNotEmpty ? bEnd : "N/A"}'
// ' | working: ${scheduleMap[day]!['working']}');
// }
// debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
//
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString(prefCachedShiftSchedule, jsonEncode(scheduleMap));
// debugPrint('✅ [SHIFT SCHEDULE] Cached ${scheduleMap.length} days for emp=$empId');
// debugPrint('[SHIFT SCHEDULE] 🗓️ Full cached schedule: ${jsonEncode(scheduleMap)}');
// } catch (e) {
// debugPrint('⚠️ [SHIFT SCHEDULE] Failed (offline?): $e');
// }
// }
//
// Future<String?> getCachedDepId() async {
// final prefs = await SharedPreferences.getInstance();
// return prefs.getString(prefCachedDepId);
// }
//
// // ─────────────────────────────────────────────────────────────────────────
// // FULL EMPLOYEE DATA LIVE REFRESH
// // ─────────────────────────────────────────────────────────────────────────
// Future<void> refreshEmployeeDataIfOnline(String userId, String companyCode) async {
// try {
// final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// debugPrint('📡 [EMP REFRESH] Fetching: $apiUrl');
//
// final response = await http
//     .get(Uri.parse(apiUrl))
//     .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode != 200) {
// debugPrint('⚠️ [EMP REFRESH] Non-200: ${response.statusCode}');
// return;
// }
//
// final Map<String, dynamic> data = json.decode(response.body);
// final List<dynamic> items = data['items'] ?? [];
// final int? userIdInt = int.tryParse(userId);
//
// for (var item in items) {
// final map = item as Map<String, dynamic>;
// final user = LoginModels.fromJson(map);
//
// final bool idMatches = userIdInt != null
// ? user.emp_id == userIdInt
//     : user.emp_id.toString() == userId;
//
// if (!idMatches) continue;
//
// final prefs = await SharedPreferences.getInstance();
//
// if (user.end_time != null && user.end_time!.isNotEmpty) {
// await prefs.setString(prefCachedEndTime, user.end_time!);
// }
// await prefs.setString(
// prefCachedOvertime,
// (user.over_time != null && user.over_time!.isNotEmpty)
// ? user.over_time!
//     : 'no',
// );
// if (user.shift != null && user.shift!.isNotEmpty) {
// await prefs.setString(prefCachedShift, user.shift!);
// }
// if (user.image_url != null && user.image_url!.isNotEmpty) {
// await prefs.setString(prefCachedImageUrl, user.image_url!);
// }
// if (user.dep_id != null && user.dep_id!.isNotEmpty) {
// await prefs.setString(prefCachedDepId, user.dep_id!);
// }
// await prefs.setString(
// prefCachedAllowCheckInBeforeShift,
// user.allow_check_in_before_shift ?? 'no',
// );
// debugPrint('📦 [EMP REFRESH] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
// if (user.entry_time != null && user.entry_time!.isNotEmpty) {
// await prefs.setString(prefCachedEntryTime, user.entry_time!);
// }
// debugPrint('📦 [EMP REFRESH] entry_time: ${user.entry_time}');
//
// debugPrint('✅ [EMP REFRESH] All fields updated for emp=$userId');
// return;
// }
//
// debugPrint('⚠️ [EMP REFRESH] Employee $userId not found in response');
// } catch (e) {
// debugPrint('⚠️ [EMP REFRESH] Failed (offline?): $e');
// }
// }
//
// Future<String?> refreshOvertimeIfOnline(String userId, String companyCode) async {
// try {
// final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
// debugPrint('📡 [OVERTIME REFRESH] Fetching: $apiUrl');
//
// final response = await http
//     .get(Uri.parse(apiUrl))
//     .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));
//
// if (response.statusCode != 200) {
// debugPrint('⚠️ [OVERTIME REFRESH] Non-200 status: ${response.statusCode}');
// return null;
// }
//
// final Map<String, dynamic> data = json.decode(response.body);
// final List<dynamic> items = data['items'] ?? [];
// final int? userIdInt = int.tryParse(userId);
//
// for (var item in items) {
// final map = item as Map<String, dynamic>;
// final user = LoginModels.fromJson(map);
//
// final bool idMatches = userIdInt != null
// ? user.emp_id == userIdInt
//     : user.emp_id.toString() == userId;
//
// if (!idMatches) continue;
//
// final String newOvertime =
// (user.over_time != null && user.over_time!.isNotEmpty)
// ? user.over_time!
//     : 'no';
//
// final prefs = await SharedPreferences.getInstance();
// await prefs.setString(prefCachedOvertime, newOvertime);
// debugPrint('✅ [OVERTIME REFRESH] Saved latest overtime: $newOvertime');
// return newOvertime;
// }
//
// debugPrint('⚠️ [OVERTIME REFRESH] Employee $userId not found in API response');
// return null;
// } catch (e) {
// debugPrint('⚠️ [OVERTIME REFRESH] Failed (offline?): $e');
// return null;
// }
// }
//
// Future<void> checkServerLogout(String empId, String companyCode) async {
// try {
// final uri = Uri.parse(
// RemoteConfigService.getLogoutCheckUrl(empId, companyCode),
// );
//
// final response = await http
//     .get(uri)
//     .timeout(const Duration(seconds: 10));
//
// if (response.statusCode != 200) {
// debugPrint('⚠️ [LOGOUT CHECK] Non-200 — skipping');
// return;
// }
//
// final Map<String, dynamic> data = json.decode(response.body);
// final List<dynamic> items = data['items'] ?? [];
//
// debugPrint('📡 [LOGOUT CHECK] Items count: ${items.length}');
//
// if (items.isEmpty) {
// debugPrint('📡 [LOGOUT CHECK] No records found — no logout');
// return;
// }
//
// for (var item in items) {
// final map = item as Map<String, dynamic>;
// debugPrint('📡 [LOGOUT CHECK] Record: $map');
// }
//
// Map<String, dynamic>? latestRecord;
// DateTime? latestTimestamp;
//
// for (var item in items) {
// final map = item as Map<String, dynamic>;
// final tsRaw = (map['REQUEST_TIMESTAMP'] ?? map['request_timestamp'] ?? '').toString().trim();
// if (tsRaw.isEmpty) continue;
// try {
// final ts = DateTime.parse(tsRaw);
// if (latestTimestamp == null || ts.isAfter(latestTimestamp)) {
// latestTimestamp = ts;
// latestRecord = map;
// }
// } catch (_) {
// debugPrint('⚠️ [LOGOUT CHECK] Could not parse timestamp: $tsRaw');
// }
// }
//
// if (latestRecord == null) {
// debugPrint('⚠️ [LOGOUT CHECK] No valid timestamp found — no logout');
// return;
// }
//
// final latestStatus = (latestRecord['STATUS'] ?? latestRecord['status'] ?? '').toString().trim().toLowerCase();
// debugPrint('📡 [LOGOUT CHECK] Latest REQUEST_TIMESTAMP: $latestTimestamp');
// debugPrint('📡 [LOGOUT CHECK] Latest STATUS value: "$latestStatus"');
//
// if (latestStatus == 'requested') {
// debugPrint('🔒 [LOGOUT CHECK] Latest STATUS=Requested — logging out emp=$empId');
// await _updateLogoutRecord(latestRecord);
// await _autoClockOutForAdminLogout();
// await _performForcedLogout();
// } else {
// debugPrint('📡 [LOGOUT CHECK] Latest STATUS is not Requested — no logout');
// }
// } catch (e) {
// debugPrint('⚠️ [LOGOUT CHECK] Exception: $e');
// }
// }
//
// Future<void> _updateLogoutRecord(Map<String, dynamic> record) async {
// try {
// final id = record['ID'] ?? record['id'];
// final companyCode = record['COMPANY_CODE'] ?? record['company_code'];
// if (id == null) {
// debugPrint('⚠️ [LOGOUT UPDATE] ID not found in record — skipping PUT');
// return;
// }
//
// final uri = Uri.parse(
// RemoteConfigService.getLogoutUpdateUrl(),
// );
//
// final body = jsonEncode({
// 'id': id,
// 'status': 'Completed',
// 'company_code': companyCode,
// });
//
// debugPrint('📡 [LOGOUT UPDATE] PUT calling: $uri');
// debugPrint('📡 [LOGOUT UPDATE] Body: $body');
//
// final response = await http
//     .put(
// uri,
// headers: {'Content-Type': 'application/json'},
// body: body,
// )
//     .timeout(const Duration(seconds: 10));
//
// debugPrint('📡 [LOGOUT UPDATE] Response code: ${response.statusCode}');
// debugPrint('📡 [LOGOUT UPDATE] Response body: ${response.body}');
//
// if (response.statusCode == 200 || response.statusCode == 204) {
// debugPrint('✅ [LOGOUT UPDATE] STATUS=Completed aur ACTUAL_TIMESTAMP updated for ID=$id');
// } else {
// debugPrint('⚠️ [LOGOUT UPDATE] Failed — status: ${response.statusCode}');
// }
// } catch (e) {
// debugPrint('⚠️ [LOGOUT UPDATE] Exception: $e');
// }
// }
//
// Future<void> _autoClockOutForAdminLogout() async {
// try {
// final prefs = await SharedPreferences.getInstance();
// final bool isClockedIn = prefs.getBool('isClockedIn') ?? false;
//
// if (!isClockedIn) {
// debugPrint('🔒 [ADMIN LOGOUT] User not clocked in — skipping auto clock-out');
// return;
// }
//
// debugPrint('🔒 [ADMIN LOGOUT] User is clocked in — performing auto clock-out before forced logout');
//
// final String empId = prefs.get('emp_id')?.toString() ?? '';
// final DateTime clockOutTime = DateTime.now();
// const String reason = 'auto clockout admin logout';
//
// await prefs.setBool('isClockedIn', false);
// await prefs.setString('fastClockOutTime', clockOutTime.toIso8601String());
// await prefs.setDouble('fastClockOutDistance', 0.0);
// await prefs.setString('fastClockOutReason', reason);
// await prefs.setBool('hasFastClockOutData', true);
// await prefs.setBool('clockOutPending', true);
//
// try {
// final attendanceOutVM = Get.find<AttendanceOutViewModel>();
// await attendanceOutVM.fastSaveAttendanceOut(
// empId: empId,
// clockOutTime: clockOutTime,
// totalDistance: 0.0,
// isAuto: true,
// reason: reason,
// );
// debugPrint('✅ [ADMIN LOGOUT] Auto clock-out posted successfully for emp=$empId');
// } catch (e) {
// debugPrint('⚠️ [ADMIN LOGOUT] Could not post clock-out via ViewModel: $e');
// }
// } catch (e) {
// debugPrint('⚠️ [ADMIN LOGOUT] Auto clock-out exception: $e');
// }
// }
//
// Future<void> _performForcedLogout() async {
// final prefs = await SharedPreferences.getInstance();
//
// final biometricEnabled = prefs.getBool(prefBiometricEnabled);
// final biometricUserId = prefs.getString(prefBiometricUserId);
// final biometricPassword = prefs.getString(prefBiometricPassword);
//
// await prefs.clear();
//
// if (biometricEnabled == true &&
// biometricUserId != null &&
// biometricPassword != null) {
// await prefs.setBool(prefBiometricEnabled, true);
// await prefs.setString(prefBiometricUserId, biometricUserId);
// await prefs.setString(prefBiometricPassword, biometricPassword);
// }
//
// Get.offAll(() => const CodeScreen());
// }
// }
//
// enum LoginStatus { success, notInCompany, wrongPassword, noCompany, networkError, versionMismatch, deviceConflict }
//
// class LoginResult {
// final LoginStatus status;
// final LoginModels? user;
// final String? companyCode;
// final String? errorMessage;
//
// LoginResult._({required this.status, this.user, this.companyCode, this.errorMessage});
//
// factory LoginResult.success(LoginModels user) =>
// LoginResult._(status: LoginStatus.success, user: user);
//
// factory LoginResult.notInCompany(String code) =>
// LoginResult._(status: LoginStatus.notInCompany, companyCode: code);
//
// factory LoginResult.wrongPassword() =>
// LoginResult._(status: LoginStatus.wrongPassword);
//
// factory LoginResult.noCompany() =>
// LoginResult._(status: LoginStatus.noCompany);
//
// factory LoginResult.networkError() =>
// LoginResult._(status: LoginStatus.networkError);
//
// factory LoginResult.versionMismatch([String? message]) =>
// LoginResult._(status: LoginStatus.versionMismatch, errorMessage: message);
//
// factory LoginResult.deviceConflict() =>
// LoginResult._(status: LoginStatus.deviceConflict);
//
// bool get isSuccess => status == LoginStatus.success;
// }
//
// class VersionCheckResult {
// final bool isValid;
// final String message;
//
// VersionCheckResult._({required this.isValid, required this.message});
//
// factory VersionCheckResult.valid() =>
// VersionCheckResult._(isValid: true, message: '');
//
// factory VersionCheckResult.mismatch({
// required String appVersion,
// required String requiredVersion,
// }) =>
// VersionCheckResult._(
// isValid: false,
// message: 'App version mismatch. Please update the app.',
// );
//
// factory VersionCheckResult.error(String reason) =>
// VersionCheckResult._(isValid: false, message: reason);
// }


// lib/Repositories/login_repository.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../Models/LoginModels/login_models.dart';
import '../../Services/biometric_service.dart';
import '../../Services/remote_config_service.dart';
import '../../ViewModels/attendance_out_view_model.dart';
import '../../constants.dart';
import '../../Screens/code_screen.dart';

class LoginRepository extends GetxService {

  static const String prefCachedEndTime = 'cached_end_time';
  static const String prefCachedOvertime = 'cached_overtime';
  static const String prefCachedShift = 'cached_shift';
  static const String prefCachedImageUrl = 'cached_image_url';
  static const String prefCachedDepId = 'cached_dep_id';
  static const String prefCachedAllowCheckInBeforeShift = 'cached_allow_check_in_before_shift';
  static const String prefCachedEntryTime = 'cached_entry_time';
  static const String prefCachedShiftType = 'cached_shift_type';
  static const String prefCachedWagers = 'cached_wagers';
  static const String prefCachedShiftSchedule = 'cached_shift_schedule';
  static const String currentAppVersion = "2.5";

  final DeviceInfoPlugin _deviceInfo = DeviceInfoPlugin();

  // ─────────────────────────────────────────────────────────────────────────
  // OFFLINE PREFETCH — Customers + Visits + Followups + Settings
  // ─────────────────────────────────────────────────────────────────────────
  static const String _customersPrefsKey = 'gps_customers_v1';
  static const String _visitsPrefsKey = 'gps_visits_v1';
  static const String _followupsPrefsKey = 'gps_followups_v1';
  static const String _settingsPrefsKey = 'gps_settings_v1';

  static String _customersGetUrl(String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/customerget/get/$companyCode';

  static String _visitsGetUrl(String empId, String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/cvvisitget/get/$empId/$companyCode';

  static String _followupsGetUrl(String empId, String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/cvfollowupget/get/$empId/$companyCode';

  static String _settingsGetUrl(String companyCode) =>
      'http://oracle.metaxperts.net/ords/gps_workforce/settings/get/$companyCode';

  void _prefetchOfflineData(String empId, String empName, String companyCode) {
    // Fire-and-forget — login flow ka wait nahi karta
    unawaited(_prefetchCustomers(empId, empName, companyCode));
    unawaited(_prefetchVisits(empId, empName, companyCode));
    unawaited(_prefetchFollowups(empId, empName, companyCode));
    unawaited(_prefetchSettings(companyCode));
  }

  /// ✅ Customers prefetch
  Future<void> _prefetchCustomers(String empId, String empName, String companyCode) async {
    try {
      final uri = Uri.parse(_customersGetUrl(companyCode));
      debugPrint('📥 [PREFETCH] Customers GET: $uri');

      final response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final items = data['items'] as List? ?? data as List? ?? [];

        final customersJson = items.map((e) {
          final j = e as Map<String, dynamic>;
          return {
            'id': j['customer_id']?.toString() ?? '',
            'empId': j['emp_id']?.toString() ?? empId,
            'empName': j['emp_name']?.toString() ?? empName,
            'companyCode': j['company_code']?.toString() ?? companyCode,
            'customerNo': j['customer_no']?.toString() ?? '',
            'name': j['customer_name']?.toString() ?? '',
            'mobile': j['mobile_number']?.toString() ?? '',
            'altMobile': j['alt_mobile']?.toString() ?? '',
            'email': j['email']?.toString() ?? '',
            'address': j['address']?.toString() ?? '',
            'city': j['city']?.toString() ?? '',
            'remarks': j['remarks']?.toString() ?? '',
            'posted': true,
          };
        }).toList();

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_customersPrefsKey, jsonEncode(customersJson));
        debugPrint('✅ [PREFETCH] ${customersJson.length} customers cached for offline use');
      } else {
        debugPrint('⚠️ [PREFETCH] Customers GET failed: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ [PREFETCH] Customers prefetch error: $e');
    }
  }

  /// ✅ Visits prefetch
  Future<void> _prefetchVisits(String empId, String empName, String companyCode) async {
    try {
      final uri = Uri.parse(_visitsGetUrl(empId, companyCode));
      debugPrint('📥 [PREFETCH] Visits GET: $uri');

      final response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final items = data['items'] as List? ?? data as List? ?? [];

        final visitsJson = items.map((e) {
          final j = e as Map<String, dynamic>;
          return {
            'id': j['visit_id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
            'visitNo': j['visit_no']?.toString() ?? '',
            'dbVisitId': j['visit_id']?.toString(),
            'companyCode': j['company_code']?.toString() ?? companyCode,
            'date': j['visit_date']?.toString() ?? '',
            'time': j['visit_time']?.toString() ?? '',
            'empId': j['emp_id']?.toString() ?? empId,
            'empName': j['emp_name']?.toString() ?? empName,
            'visitType': j['visit_type']?.toString() ?? 'Site Visit',
            'status': j['status']?.toString() ?? 'Planned',
            'customerId': j['customer_id']?.toString() ?? '',
            'customer': j['customer_name']?.toString() ?? '',
            'mobile': j['mobile']?.toString() ?? '',
            'email': j['email']?.toString() ?? '',
            'cnic': j['cnic']?.toString() ?? '',
            'address': j['address']?.toString() ?? '',
            'project': j['project_name']?.toString() ?? '',
            'propType': j['property_type']?.toString() ?? '',
            'location': j['pref_location']?.toString() ?? '',
            'propSize': j['property_size']?.toString() ?? '',
            'budgetFrom': (j['budget_from'] as num?)?.toDouble() ?? 0,
            'budgetTo': (j['budget_to'] as num?)?.toDouble() ?? 0,
            'timeline': j['timeline']?.toString() ?? '',
            'gpsStatus': j['gps_status']?.toString() ?? 'Not Captured',
            'gpsLat': (j['gps_lat'] as num?)?.toDouble(),
            'gpsLng': (j['gps_lng'] as num?)?.toDouble(),
            'gpsAcc': (j['gps_accuracy_m'] as num?)?.toDouble(),
            'response': j['response']?.toString() ?? '',
            'interest': j['interest_level']?.toString() ?? '',
            'outcome': j['outcome']?.toString() ?? '',
            'nextAction': j['next_action']?.toString() ?? '',
            'fuDate': j['next_fu_date']?.toString() ?? '',
            'fuTime': j['next_fu_time']?.toString() ?? '',
            'remarks': j['remarks']?.toString() ?? '',
            'photoBase64': null,
            'photoFileName': null,
            'hasSignature': (j['has_signature'] as int?) == 1,
            'converted': (j['is_converted'] as int?) == 1,
            'leadNo': j['lead_id']?.toString(),
            'posted': true,
          };
        }).toList();

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_visitsPrefsKey, jsonEncode(visitsJson));
        debugPrint('✅ [PREFETCH] ${visitsJson.length} visits cached for offline use');
      } else {
        debugPrint('⚠️ [PREFETCH] Visits GET failed: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ [PREFETCH] Visits prefetch error: $e');
    }
  }

  /// ✅ Followups prefetch
  Future<void> _prefetchFollowups(String empId, String empName, String companyCode) async {
    try {
      final uri = Uri.parse(_followupsGetUrl(empId, companyCode));
      debugPrint('📥 [PREFETCH] Followups GET: $uri');

      final response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final items = data['items'] as List? ?? data as List? ?? [];

        final followupsJson = items.map((e) {
          final j = e as Map<String, dynamic>;
          return {
            'id': j['followup_id']?.toString() ?? '',
            'fuNo': j['followup_no']?.toString() ?? '',
            'companyCode': j['company_code']?.toString() ?? companyCode,
            'visitNo': j['visit_no']?.toString(),
            'visitId': j['visit_id']?.toString(),
            'customer': j['customer_name']?.toString() ?? '',
            'mobile': j['mobile']?.toString() ?? '',
            'empId': j['emp_id']?.toString() ?? empId,
            'empName': j['emp_name']?.toString() ?? empName,
            'date': j['followup_date']?.toString() ?? '',
            'time': j['followup_time']?.toString() ?? '',
            'method': j['method']?.toString() ?? 'Phone Call',
            'priority': j['priority']?.toString() ?? 'Medium',
            'reminder': j['reminder']?.toString() ?? '1 Hour Before',
            'purpose': j['purpose']?.toString() ?? '',
            'notes': j['notes']?.toString() ?? '',
            'status': j['status']?.toString() ?? 'Pending',
            'result': j['result']?.toString(),
            'resultResponse': j['result_response']?.toString(),
            'resultRemarks': j['result_remarks']?.toString(),
            'nextFuNo': j['next_fu_id']?.toString(),
            'rating': j['rating']?.toString(),  // ✅ NEW
            'posted': true,
          };
        }).toList();

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_followupsPrefsKey, jsonEncode(followupsJson));
        debugPrint('✅ [PREFETCH] ${followupsJson.length} followups cached for offline use');
      } else {
        debugPrint('⚠️ [PREFETCH] Followups GET failed: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ [PREFETCH] Followups prefetch error: $e');
    }
  }

  /// ✅ Settings prefetch
  Future<void> _prefetchSettings(String companyCode) async {
    try {
      final uri = Uri.parse(_settingsGetUrl(companyCode));
      debugPrint('📥 [PREFETCH] Settings GET: $uri');

      final response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final items = data['items'] as List? ?? data as List? ?? [];

        // Parse settings into the format SettingsViewModel expects
        final allValues = <Map<String, dynamic>>[];
        final listKeys = ['projects', 'propTypes', 'visitTypes', 'categories', 'leadRatings', 'leadStatuses', 'memberships', 'packages', 'payTypes'];

        for (final item in items) {
          final j = item as Map<String, dynamic>;
          final key = j['LIST_KEY']?.toString() ?? j['list_key']?.toString() ?? '';
          final value = j['VALUE_TEXT']?.toString() ?? j['value_text']?.toString() ?? '';
          if (listKeys.contains(key) && value.isNotEmpty) {
            allValues.add({'list_key': key, 'value_text': value});
          }
        }

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_settingsPrefsKey, jsonEncode({'items': allValues}));
        debugPrint('✅ [PREFETCH] ${allValues.length} settings cached for offline use');
      } else {
        debugPrint('⚠️ [PREFETCH] Settings GET failed: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ [PREFETCH] Settings prefetch error: $e');
    }
  }

  Future<String> _getDeviceModel() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidInfo = await _deviceInfo.androidInfo;
        return androidInfo.model;
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        final iosInfo = await _deviceInfo.iosInfo;
        return iosInfo.model;
      }
    } catch (e) {
      debugPrint('⚠️ Could not get device model: $e');
    }
    return 'unknown';
  }

  // ─────────────────────────────────────────────────────────────────────────
  // DEVICE TOKEN — Single Device Login
  // ─────────────────────────────────────────────────────────────────────────
  Future<String> _getDeviceToken() async {
    final prefs = await SharedPreferences.getInstance();
    String? token = prefs.getString('local_device_token');
    if (token == null || token.isEmpty) {
      try {
        if (defaultTargetPlatform == TargetPlatform.android) {
          final androidInfo = await _deviceInfo.androidInfo;
          token = '${androidInfo.id}_${androidInfo.model}_${androidInfo.brand}';
        } else if (defaultTargetPlatform == TargetPlatform.iOS) {
          final iosInfo = await _deviceInfo.iosInfo;
          token = iosInfo.identifierForVendor ?? 'ios_unknown';
        } else {
          token = 'unknown_device';
        }
      } catch (e) {
        debugPrint('⚠️ [DEVICE TOKEN] Could not generate: $e');
        token = 'unknown_device';
      }
      await prefs.setString('local_device_token', token!);
      debugPrint('🔑 [DEVICE TOKEN] Generated & cached: $token');
    } else {
      debugPrint('🔑 [DEVICE TOKEN] Loaded from cache: $token');
    }
    return token!;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // NIGHT / DAY SHIFT DETECTION HELPERS
  // ─────────────────────────────────────────────────────────────────────────
  List<int>? _parseTimeLR(String raw) {
    try {
      final String upper = raw.trim().toUpperCase();
      final bool isPM = upper.contains('PM');
      final bool isAM = upper.contains('AM');
      final String cleaned = upper
          .replaceAll('PM', '')
          .replaceAll('AM', '')
          .trim();
      final List<String> parts = cleaned.split(':');
      if (parts.length < 2) return null;
      int? hour = int.tryParse(parts[0].trim());
      int? minute = int.tryParse(parts[1].trim().split(RegExp(r'\s+'))[0]);
      if (hour == null || minute == null) return null;
      if (isPM && hour != 12) hour += 12;
      if (isAM && hour == 12) hour = 0;
      return [hour, minute];
    } catch (e) {
      debugPrint('⚠️ [PARSE TIME LR] Error: $e  raw="$raw"');
      return null;
    }
  }

  String _detectShiftType(String? entryTime, String? endTime) {
    debugPrint('');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('🌙 [SHIFT DETECT] ===== START =====');
    debugPrint('🌙 [SHIFT DETECT] entry_time raw = "$entryTime"');
    debugPrint('🌙 [SHIFT DETECT] end_time   raw = "$endTime"');

    if (entryTime == null || entryTime.isEmpty ||
        endTime == null || endTime.isEmpty) {
      debugPrint('🌙 [SHIFT DETECT] ⚠️ One or both times missing → defaulting to Day Shift ☀️');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return 'Day Shift';
    }

    final List<int>? ep = _parseTimeLR(entryTime);
    final List<int>? endp = _parseTimeLR(endTime);

    if (ep == null || endp == null) {
      debugPrint('🌙 [SHIFT DETECT] ⚠️ Could not parse times → defaulting to Day Shift ☀️');
      debugPrint('══════════════════════════════════════════════════════');
      debugPrint('');
      return 'Day Shift';
    }

    final int entryTotalMin = ep[0] * 60 + ep[1];
    final int endTotalMin = endp[0] * 60 + endp[1];
    final bool isNight = endTotalMin <= entryTotalMin;

    debugPrint('🌙 [SHIFT DETECT] entry parsed → ${ep[0]}h ${ep[1]}m  (totalMin=$entryTotalMin)');
    debugPrint('🌙 [SHIFT DETECT] end   parsed → ${endp[0]}h ${endp[1]}m  (totalMin=$endTotalMin)');
    debugPrint('🌙 [SHIFT DETECT] endMin <= entryMin ? $isNight (crosses midnight = night shift)');
    debugPrint('🌙 [SHIFT DETECT] ✅ RESULT → ${isNight ? "NIGHT SHIFT 🌙" : "DAY SHIFT ☀️"}');
    debugPrint('══════════════════════════════════════════════════════');
    debugPrint('');

    return isNight ? 'Night Shift' : 'Day Shift';
  }

  Future<VersionCheckResult> isCompanyVersionValid(String companyCode) async {
    try {
      final apiUrl = RemoteConfigService.getCompanyValidationUrl(companyCode);
      debugPrint('📡 [VERSION CHECK] URL: $apiUrl');

      final response = await http
          .get(Uri.parse(apiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        return VersionCheckResult.error('Server error. Please try again.');
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];

      if (items.isEmpty) {
        return VersionCheckResult.error('Company "$companyCode" not found.');
      }

      Map<String, dynamic>? companyData;
      for (var item in items) {
        final map = item as Map<String, dynamic>;
        if (map['company_code'] == companyCode) {
          companyData = map;
          break;
        }
      }

      if (companyData == null) {
        return VersionCheckResult.error('Company not found.');
      }

      dynamic versionValue = companyData['version'];
      String companyVersion = versionValue?.toString() ?? '';

      if (companyVersion.endsWith('.0')) {
        companyVersion = companyVersion.substring(0, companyVersion.length - 2);
      }

      final isValid = (companyVersion == currentAppVersion);

      if (isValid) {
        return VersionCheckResult.valid();
      } else {
        return VersionCheckResult.mismatch(
          appVersion: currentAppVersion,
          requiredVersion: companyVersion,
        );
      }
    } catch (e) {
      return VersionCheckResult.error('Could not verify app version.');
    }
  }

  Future<bool> fetchAndCacheEmployeesForCompany(String companyCode) async {
    try {
      final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
      debugPrint('📡 [EMPLOYEE CACHE] Fetching: $apiUrl');

      final response = await http
          .get(Uri.parse(apiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        return false;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cached_employees_$companyCode', jsonEncode(items));
      await prefs.setString('cached_employees_company', companyCode);

      return true;
    } catch (e) {
      debugPrint('❌ [EMPLOYEE CACHE] Error: $e');
      return false;
    }
  }

  Future<LoginResult> getUserByCredentials(String userId, String password) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedCompanyCode = prefs.getString(prefCompanyCode) ?? '';

      if (savedCompanyCode.isEmpty) {
        return LoginResult.noCompany();
      }

      final versionCheck = await isCompanyVersionValid(savedCompanyCode);
      if (!versionCheck.isValid) {
        return LoginResult.versionMismatch(versionCheck.message);
      }

      List<dynamic> items = [];

      try {
        final apiUrl = RemoteConfigService.getLoginApiUrl(savedCompanyCode);
        final response = await http
            .get(Uri.parse(apiUrl))
            .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

        if (response.statusCode == 200) {
          final Map<String, dynamic> data = json.decode(response.body);
          items = data['items'] ?? [];
          await prefs.setString('cached_employees_$savedCompanyCode', jsonEncode(items));
          debugPrint('🌐 [LOGIN] Live data fetched from API');
        } else {
          throw Exception('Non-200 status: ${response.statusCode}');
        }
      } catch (_) {
        final cached = prefs.getString('cached_employees_$savedCompanyCode');
        if (cached != null && cached.isNotEmpty) {
          items = jsonDecode(cached) as List<dynamic>;
          debugPrint('📦 [LOGIN] Offline — using cached employee data');
        } else {
          return LoginResult.networkError();
        }
      }

      final int? userIdInt = int.tryParse(userId);

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final user = LoginModels.fromJson(map);

        final bool idMatches = userIdInt != null
            ? user.emp_id == userIdInt
            : user.emp_id.toString() == userId;

        if (!idMatches) continue;

        final String storedPassword = map['portal_password']?.toString() ?? '';
        if (storedPassword != password) {
          return LoginResult.wrongPassword();
        }

        // ── Single Device Login: Device Token Check ───────────────────────
        final String localToken = await _getDeviceToken();
        final String? serverToken = user.device_token;
        debugPrint('🔑 [DEVICE CHECK] Local  token: $localToken');
        debugPrint('🔑 [DEVICE CHECK] Server token: $serverToken');

        if (serverToken != null &&
            serverToken.isNotEmpty &&
            serverToken != localToken) {
          debugPrint('❌ [DEVICE CHECK] Token mismatch — login rejected');
          return LoginResult.deviceConflict();
        }
        debugPrint('✅ [DEVICE CHECK] Token OK — proceeding with login');
        // ─────────────────────────────────────────────────────────────────

        if (user.end_time != null && user.end_time!.isNotEmpty) {
          await prefs.setString(prefCachedEndTime, user.end_time!);
        }
        await prefs.setString(
          prefCachedOvertime,
          (user.over_time != null && user.over_time!.isNotEmpty)
              ? user.over_time!
              : 'no',
        );
        if (user.shift != null && user.shift!.isNotEmpty) {
          await prefs.setString(prefCachedShift, user.shift!);
        }
        if (user.image_url != null && user.image_url!.isNotEmpty) {
          await prefs.setString(prefCachedImageUrl, user.image_url!);
        }
        if (user.dep_id != null && user.dep_id!.isNotEmpty) {
          await prefs.setString(prefCachedDepId, user.dep_id!);
        }
        await prefs.setString(
          prefCachedAllowCheckInBeforeShift,
          user.allow_check_in_before_shift ?? 'no',
        );
        debugPrint('📦 [LOGIN] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
        if (user.entry_time != null && user.entry_time!.isNotEmpty) {
          await prefs.setString(prefCachedEntryTime, user.entry_time!);
        }
        debugPrint('📦 [LOGIN] entry_time: ${user.entry_time}');

        // ── Night / Day Shift Detection ───────────────────────────────────
        final String shiftType = _detectShiftType(user.entry_time, user.end_time);
        await prefs.setString(prefCachedShiftType, shiftType);
        debugPrint('🌙 [LOGIN] Shift type cached: $shiftType');
        // ─────────────────────────────────────────────────────────────────

        postSignInDetails(
          empId: userId,
          empName: user.emp_name ?? '',
          companyCode: savedCompanyCode,
          deviceToken: localToken,
        );

        // ── Refresh location cache at every successful login ──────────────
        fetchAndCacheLocations(userId, savedCompanyCode);
        _fetchAndCacheShiftSchedule(userId, savedCompanyCode);

        // ── ✅ Prefetch Customers + Visits + Followups + Settings ──────────
        _prefetchOfflineData(userId, user.emp_name ?? '', savedCompanyCode);

        return LoginResult.success(user);
      }

      return LoginResult.notInCompany(savedCompanyCode);
    } catch (e) {
      return LoginResult.networkError();
    }
  }

  Future<void> postSignInDetails({
    required String empId,
    required String empName,
    required String companyCode,
    String deviceToken = '',
  }) async {
    final signInEndpoint = RemoteConfigService.getSignInUrl();

    final deviceModel = await _getDeviceModel();

    String androidVersion = 'unknown';
    String deviceId = 'unknown';
    String simInfo = 'unknown';

    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidInfo = await _deviceInfo.androidInfo;
        androidVersion = androidInfo.version.release;
        deviceId = androidInfo.id;

        try {
          final status = await Permission.phone.request();
          if (status.isGranted) {
            const simChannel = MethodChannel('sim_info_channel');
            final String? result = await simChannel.invokeMethod<String>('getSimInfo');
            simInfo = result ?? 'No SIM';
          } else {
            simInfo = 'permission_denied';
            debugPrint('⚠️ [SIM INFO] Phone permission denied');
          }
        } catch (e) {
          debugPrint('⚠️ Could not get SIM info: $e');
          simInfo = 'unavailable';
        }
      }
    } catch (e) {
      debugPrint('⚠️ Could not get Android version/Device ID: $e');
    }

    final body = jsonEncode({
      'emp_id': empId,
      'emp_name': empName,
      'company_code': companyCode,
      'app_version': 2.5,
      'timestamp': DateTime.now().toIso8601String(),
      'device_info': deviceModel,
      'android_version': androidVersion,
      'device_id': deviceId,
      'sim_info': simInfo,
      'device_token': deviceToken,
    });

    try {
      final response = await http
          .post(
        Uri.parse(signInEndpoint),
        headers: {'Content-Type': 'application/json'},
        body: body,
      )
          .timeout(const Duration(seconds: 15));
      debugPrint('📤 [SIGN-IN LOG] Status: ${response.statusCode}');
      debugPrint('📱 [SIGN-IN LOG] Device model: $deviceModel');
      debugPrint('📶 [SIGN-IN LOG] SIM info: $simInfo');
    } catch (e) {
      debugPrint('⚠️ [SIGN-IN LOG] Failed: $e');
    }
  }

  Future<void> fetchAndCacheLocations(String empId, String companyCode) async {
    try {
      final locationUrl = RemoteConfigService.getGeofenceUrl(empId, companyCode);

      final response = await http.get(
        Uri.parse(locationUrl),
        headers: {'Content-Type': 'application/json'},
      ).timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final items = (data['items'] ?? []) as List<dynamic>;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('cached_locations', jsonEncode(items));
        await prefs.setString('cached_locations_emp_id', empId);
      }
    } catch (e) {
      debugPrint('⚠️ [LOCATION CACHE] Failed: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // WAGER DETAIL
  // ─────────────────────────────────────────────────────────────────────────
  String wagerCacheKey(String empId, String companyCode) =>
      '${prefCachedWagers}_${empId}_$companyCode';

  Future<bool> fetchAndCacheWagers(String empId, String companyCode) async {
    try {
      final uri = Uri.parse(
        'http://oracle.metaxperts.net/ords/gps_workforce/wagerdetail/get',
      ).replace(queryParameters: {
        'emp_id': empId,
        'company_code': companyCode,
      });

      debugPrint('📡 [WAGER CACHE] Fetching: $uri');

      final httpClient = HttpClient()
        ..badCertificateCallback = (cert, host, port) => true;
      final ioClient = IOClient(httpClient);

      final response = await ioClient
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [WAGER CACHE] Non-200: ${response.statusCode}');
        return false;
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final List<dynamic> items = decoded['items'] ?? decoded['data'] ?? [];

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(wagerCacheKey(empId, companyCode), jsonEncode(items));

      debugPrint('✅ [WAGER CACHE] Cached ${items.length} wager record(s) for emp=$empId');
      return true;
    } catch (e) {
      debugPrint('⚠️ [WAGER CACHE] Failed (offline?): $e');
      return false;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // DAY-WISE SHIFT SCHEDULE
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> refreshShiftSchedule(String empId, String companyCode) =>
      _fetchAndCacheShiftSchedule(empId, companyCode);

  String _extractFirstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k]?.toString().trim() ?? '';
      if (v.isNotEmpty && v != 'null') return v;
    }
    return '';
  }

  Future<void> _fetchAndCacheShiftSchedule(
      String empId, String companyCode) async {
    try {
      final uri = Uri.parse(
        'http://oracle.metaxperts.net/ords/gps_workforce/shiftdetails/get/',
      ).replace(queryParameters: {
        'emp_id': empId,
        'company_code': companyCode,
      });

      debugPrint('📡 [SHIFT SCHEDULE] Fetching: $uri');

      final response = await http
          .get(uri)
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [SHIFT SCHEDULE] Non-200: ${response.statusCode} — old times unchanged');
        return;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];

      if (items.isEmpty) {
        debugPrint('⚠️ [SHIFT SCHEDULE] No shift data for emp=$empId — using old flat times');
        return;
      }

      const Map<String, String> dayMap = {
        'MON': 'Monday', 'TUE': 'Tuesday', 'WED': 'Wednesday',
        'THU': 'Thursday', 'FRI': 'Friday', 'SAT': 'Saturday',
        'SUN': 'Sunday',
      };

      final Map<String, dynamic> scheduleMap = {};

      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      debugPrint('[SHIFT SCHEDULE] 🔍 Raw API keys (first row): ${items.isNotEmpty ? (items[0] as Map).keys.toList() : "N/A"}');

      for (final item in items) {
        final map = item as Map<String, dynamic>;
        final String raw = (map['DAY_OF_WEEK'] ?? map['day_of_week'] ?? '')
            .toString().toUpperCase().trim();
        final String day = dayMap[raw] ?? raw;
        if (day.isEmpty) continue;

        final String bStart = _extractFirstNonEmpty(map, const [
          'break_start', 'BREAK_START',
        ]);
        final String bEnd = _extractFirstNonEmpty(map, const [
          'break_end', 'BREAK_END',
        ]);

        scheduleMap[day] = {
          'working': (map['IS_WORKING_DAY'] ?? map['is_working_day'] ?? 'Yes').toString(),
          'start_time': (map['START_TIME'] ?? map['start_time'] ?? '').toString(),
          'end_time': (map['END_TIME'] ?? map['end_time'] ?? '').toString(),
          'spans_midnight': (map['SPANS_MIDNIGHT'] ?? map['spans_midnight'] ?? 'No').toString(),
          'break_start': bStart,
          'break_end': bEnd,
        };

        debugPrint('[SHIFT SCHEDULE] 📅 $day'
            ' | shift: ${scheduleMap[day]!['start_time']}–${scheduleMap[day]!['end_time']}'
            ' | break: ${bStart.isNotEmpty ? bStart : "N/A"}–${bEnd.isNotEmpty ? bEnd : "N/A"}'
            ' | working: ${scheduleMap[day]!['working']}');
      }
      debugPrint('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefCachedShiftSchedule, jsonEncode(scheduleMap));
      debugPrint('✅ [SHIFT SCHEDULE] Cached ${scheduleMap.length} days for emp=$empId');
      debugPrint('[SHIFT SCHEDULE] 🗓️ Full cached schedule: ${jsonEncode(scheduleMap)}');
    } catch (e) {
      debugPrint('⚠️ [SHIFT SCHEDULE] Failed (offline?): $e');
    }
  }

  Future<String?> getCachedDepId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(prefCachedDepId);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // FULL EMPLOYEE DATA LIVE REFRESH
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> refreshEmployeeDataIfOnline(String userId, String companyCode) async {
    try {
      final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
      debugPrint('📡 [EMP REFRESH] Fetching: $apiUrl');

      final response = await http
          .get(Uri.parse(apiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [EMP REFRESH] Non-200: ${response.statusCode}');
        return;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];
      final int? userIdInt = int.tryParse(userId);

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final user = LoginModels.fromJson(map);

        final bool idMatches = userIdInt != null
            ? user.emp_id == userIdInt
            : user.emp_id.toString() == userId;

        if (!idMatches) continue;

        final prefs = await SharedPreferences.getInstance();

        if (user.end_time != null && user.end_time!.isNotEmpty) {
          await prefs.setString(prefCachedEndTime, user.end_time!);
        }
        await prefs.setString(
          prefCachedOvertime,
          (user.over_time != null && user.over_time!.isNotEmpty)
              ? user.over_time!
              : 'no',
        );
        if (user.shift != null && user.shift!.isNotEmpty) {
          await prefs.setString(prefCachedShift, user.shift!);
        }
        if (user.image_url != null && user.image_url!.isNotEmpty) {
          await prefs.setString(prefCachedImageUrl, user.image_url!);
        }
        if (user.dep_id != null && user.dep_id!.isNotEmpty) {
          await prefs.setString(prefCachedDepId, user.dep_id!);
        }
        await prefs.setString(
          prefCachedAllowCheckInBeforeShift,
          user.allow_check_in_before_shift ?? 'no',
        );
        debugPrint('📦 [EMP REFRESH] allow_check_in_before_shift: ${user.allow_check_in_before_shift}');
        if (user.entry_time != null && user.entry_time!.isNotEmpty) {
          await prefs.setString(prefCachedEntryTime, user.entry_time!);
        }
        debugPrint('📦 [EMP REFRESH] entry_time: ${user.entry_time}');

        debugPrint('✅ [EMP REFRESH] All fields updated for emp=$userId');
        return;
      }

      debugPrint('⚠️ [EMP REFRESH] Employee $userId not found in response');
    } catch (e) {
      debugPrint('⚠️ [EMP REFRESH] Failed (offline?): $e');
    }
  }

  Future<String?> refreshOvertimeIfOnline(String userId, String companyCode) async {
    try {
      final apiUrl = RemoteConfigService.getLoginApiUrl(companyCode);
      debugPrint('📡 [OVERTIME REFRESH] Fetching: $apiUrl');

      final response = await http
          .get(Uri.parse(apiUrl))
          .timeout(Duration(seconds: RemoteConfigService.getApiTimeout()));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [OVERTIME REFRESH] Non-200 status: ${response.statusCode}');
        return null;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];
      final int? userIdInt = int.tryParse(userId);

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final user = LoginModels.fromJson(map);

        final bool idMatches = userIdInt != null
            ? user.emp_id == userIdInt
            : user.emp_id.toString() == userId;

        if (!idMatches) continue;

        final String newOvertime =
        (user.over_time != null && user.over_time!.isNotEmpty)
            ? user.over_time!
            : 'no';

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(prefCachedOvertime, newOvertime);
        debugPrint('✅ [OVERTIME REFRESH] Saved latest overtime: $newOvertime');
        return newOvertime;
      }

      debugPrint('⚠️ [OVERTIME REFRESH] Employee $userId not found in API response');
      return null;
    } catch (e) {
      debugPrint('⚠️ [OVERTIME REFRESH] Failed (offline?): $e');
      return null;
    }
  }

  Future<void> checkServerLogout(String empId, String companyCode) async {
    try {
      final uri = Uri.parse(
        RemoteConfigService.getLogoutCheckUrl(empId, companyCode),
      );

      final response = await http
          .get(uri)
          .timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) {
        debugPrint('⚠️ [LOGOUT CHECK] Non-200 — skipping');
        return;
      }

      final Map<String, dynamic> data = json.decode(response.body);
      final List<dynamic> items = data['items'] ?? [];

      debugPrint('📡 [LOGOUT CHECK] Items count: ${items.length}');

      if (items.isEmpty) {
        debugPrint('📡 [LOGOUT CHECK] No records found — no logout');
        return;
      }

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        debugPrint('📡 [LOGOUT CHECK] Record: $map');
      }

      Map<String, dynamic>? latestRecord;
      DateTime? latestTimestamp;

      for (var item in items) {
        final map = item as Map<String, dynamic>;
        final tsRaw = (map['REQUEST_TIMESTAMP'] ?? map['request_timestamp'] ?? '').toString().trim();
        if (tsRaw.isEmpty) continue;
        try {
          final ts = DateTime.parse(tsRaw);
          if (latestTimestamp == null || ts.isAfter(latestTimestamp)) {
            latestTimestamp = ts;
            latestRecord = map;
          }
        } catch (_) {
          debugPrint('⚠️ [LOGOUT CHECK] Could not parse timestamp: $tsRaw');
        }
      }

      if (latestRecord == null) {
        debugPrint('⚠️ [LOGOUT CHECK] No valid timestamp found — no logout');
        return;
      }

      final latestStatus = (latestRecord['STATUS'] ?? latestRecord['status'] ?? '').toString().trim().toLowerCase();
      debugPrint('📡 [LOGOUT CHECK] Latest REQUEST_TIMESTAMP: $latestTimestamp');
      debugPrint('📡 [LOGOUT CHECK] Latest STATUS value: "$latestStatus"');

      if (latestStatus == 'requested') {
        debugPrint('🔒 [LOGOUT CHECK] Latest STATUS=Requested — logging out emp=$empId');
        await _updateLogoutRecord(latestRecord);
        await _autoClockOutForAdminLogout();
        await _performForcedLogout();
      } else {
        debugPrint('📡 [LOGOUT CHECK] Latest STATUS is not Requested — no logout');
      }
    } catch (e) {
      debugPrint('⚠️ [LOGOUT CHECK] Exception: $e');
    }
  }

  Future<void> _updateLogoutRecord(Map<String, dynamic> record) async {
    try {
      final id = record['ID'] ?? record['id'];
      final companyCode = record['COMPANY_CODE'] ?? record['company_code'];
      if (id == null) {
        debugPrint('⚠️ [LOGOUT UPDATE] ID not found in record — skipping PUT');
        return;
      }

      final uri = Uri.parse(
        RemoteConfigService.getLogoutUpdateUrl(),
      );

      final body = jsonEncode({
        'id': id,
        'status': 'Completed',
        'company_code': companyCode,
      });

      debugPrint('📡 [LOGOUT UPDATE] PUT calling: $uri');
      debugPrint('📡 [LOGOUT UPDATE] Body: $body');

      final response = await http
          .put(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: body,
      )
          .timeout(const Duration(seconds: 10));

      debugPrint('📡 [LOGOUT UPDATE] Response code: ${response.statusCode}');
      debugPrint('📡 [LOGOUT UPDATE] Response body: ${response.body}');

      if (response.statusCode == 200 || response.statusCode == 204) {
        debugPrint('✅ [LOGOUT UPDATE] STATUS=Completed aur ACTUAL_TIMESTAMP updated for ID=$id');
      } else {
        debugPrint('⚠️ [LOGOUT UPDATE] Failed — status: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('⚠️ [LOGOUT UPDATE] Exception: $e');
    }
  }

  Future<void> _autoClockOutForAdminLogout() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final bool isClockedIn = prefs.getBool('isClockedIn') ?? false;

      if (!isClockedIn) {
        debugPrint('🔒 [ADMIN LOGOUT] User not clocked in — skipping auto clock-out');
        return;
      }

      debugPrint('🔒 [ADMIN LOGOUT] User is clocked in — performing auto clock-out before forced logout');

      final String empId = prefs.get('emp_id')?.toString() ?? '';
      final DateTime clockOutTime = DateTime.now();
      const String reason = 'auto clockout admin logout';

      await prefs.setBool('isClockedIn', false);
      await prefs.setString('fastClockOutTime', clockOutTime.toIso8601String());
      await prefs.setDouble('fastClockOutDistance', 0.0);
      await prefs.setString('fastClockOutReason', reason);
      await prefs.setBool('hasFastClockOutData', true);
      await prefs.setBool('clockOutPending', true);

      try {
        final attendanceOutVM = Get.find<AttendanceOutViewModel>();
        await attendanceOutVM.fastSaveAttendanceOut(
          empId: empId,
          clockOutTime: clockOutTime,
          totalDistance: 0.0,
          isAuto: true,
          reason: reason,
        );
        debugPrint('✅ [ADMIN LOGOUT] Auto clock-out posted successfully for emp=$empId');
      } catch (e) {
        debugPrint('⚠️ [ADMIN LOGOUT] Could not post clock-out via ViewModel: $e');
      }
    } catch (e) {
      debugPrint('⚠️ [ADMIN LOGOUT] Auto clock-out exception: $e');
    }
  }

  Future<void> _performForcedLogout() async {
    final prefs = await SharedPreferences.getInstance();

    final biometricEnabled = prefs.getBool(prefBiometricEnabled);
    final biometricUserId = prefs.getString(prefBiometricUserId);
    final biometricPassword = prefs.getString(prefBiometricPassword);

    await prefs.clear();

    if (biometricEnabled == true &&
        biometricUserId != null &&
        biometricPassword != null) {
      await prefs.setBool(prefBiometricEnabled, true);
      await prefs.setString(prefBiometricUserId, biometricUserId);
      await prefs.setString(prefBiometricPassword, biometricPassword);
    }

    Get.offAll(() => const CodeScreen());
  }
}

enum LoginStatus { success, notInCompany, wrongPassword, noCompany, networkError, versionMismatch, deviceConflict }

class LoginResult {
  final LoginStatus status;
  final LoginModels? user;
  final String? companyCode;
  final String? errorMessage;

  LoginResult._({required this.status, this.user, this.companyCode, this.errorMessage});

  factory LoginResult.success(LoginModels user) =>
      LoginResult._(status: LoginStatus.success, user: user);

  factory LoginResult.notInCompany(String code) =>
      LoginResult._(status: LoginStatus.notInCompany, companyCode: code);

  factory LoginResult.wrongPassword() =>
      LoginResult._(status: LoginStatus.wrongPassword);

  factory LoginResult.noCompany() =>
      LoginResult._(status: LoginStatus.noCompany);

  factory LoginResult.networkError() =>
      LoginResult._(status: LoginStatus.networkError);

  factory LoginResult.versionMismatch([String? message]) =>
      LoginResult._(status: LoginStatus.versionMismatch, errorMessage: message);

  factory LoginResult.deviceConflict() =>
      LoginResult._(status: LoginStatus.deviceConflict);

  bool get isSuccess => status == LoginStatus.success;
}

class VersionCheckResult {
  final bool isValid;
  final String message;

  VersionCheckResult._({required this.isValid, required this.message});

  factory VersionCheckResult.valid() =>
      VersionCheckResult._(isValid: true, message: '');

  factory VersionCheckResult.mismatch({
    required String appVersion,
    required String requiredVersion,
  }) =>
      VersionCheckResult._(
        isValid: false,
        message: 'App version mismatch. Please update the app.',
      );

  factory VersionCheckResult.error(String reason) =>
      VersionCheckResult._(isValid: false, message: reason);
}