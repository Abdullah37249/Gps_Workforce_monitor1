import 'package:get/get.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'remote_config_service.dart';
import 'session_beacon_service.dart';
import 'wf_saved_login.dart';

/// Result of POST /company (Mobile API v1 §4.1).
class WfCompanyResult {
  final int status;                      // 0 = real network failure
  final String code;                     // server error code, e.g. COMPANY_NOT_FOUND
  final String message;                  // text to show the user
  final Map<String, dynamic>? company;   // present on 200

  const WfCompanyResult(this.status, this.code, this.message, [this.company]);

  bool get ok => status == 200 && company != null;
}

class WfCompanyCheck {
  /// Headers required on every request (Mobile API v1 §3.1).
  /// X-App-Build is the real versionCode from the installed APK.
  static Future<Map<String, String>> headers() async {
    final info = await PackageInfo.fromPlatform();
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'X-App-Build': info.buildNumber,
      'X-App-Version': info.version,
      'X-Install-Id': await SessionBeaconService.installId(),
      // v10.5 (audit LOW): server messages in the app's language
      'Accept-Language': Get.locale?.languageCode ?? 'en',
    };
  }

  /// POST /company { "companyCode": "<CODE>" } — never GET.
  static Future<WfCompanyResult> check(String companyCode) async {
    final code = companyCode.trim().toUpperCase();
    http.Response r;
    try {
      r = await http
          .post(
            Uri.parse(RemoteConfigService.getCompanyValidationUrl(code)),
            headers: await headers(),
            body: jsonEncode({'companyCode': code}),
          )
          .timeout(const Duration(seconds: 30));
    } on HandshakeException catch (e) {
      debugPrint('❌ [COMPANY] SSL handshake failed: $e');
      return const WfCompanyResult(0, 'NETWORK_SSL',
          'Server unreachable: secure connection (SSL certificate) failed.');
    } on TimeoutException catch (e) {
      debugPrint('❌ [COMPANY] Timeout: $e');
      return const WfCompanyResult(0, 'NETWORK_TIMEOUT',
          'Server unreachable: the server did not answer in 30 seconds.');
    } on SocketException catch (e) {
      debugPrint('❌ [COMPANY] Socket error: $e');
      return WfCompanyResult(0, 'NETWORK_SOCKET',
          'Can\'t reach the server. Check your internet and try again.');
    } on http.ClientException catch (e) {
      debugPrint('❌ [COMPANY] Client error: $e');
      return WfCompanyResult(0, 'NETWORK_CLIENT',
          'Can\'t reach the server. Check your internet and try again.');
    }
    debugPrint('📡 [COMPANY] POST ${r.request?.url} → ${r.statusCode}');   // v10.5: no body in the log

    dynamic data;
    try {
      data = r.body.isEmpty ? null : jsonDecode(r.body);
    } catch (_) {
      data = null;
    }

    if (r.statusCode == 200 && data is Map && data['company'] is Map) {
      // v9.6 (D-96): the company's sign-in choices; a switched-off option removes the stored secret
      try { await WfSignInPolicy.apply(data['signIn'] is Map ? data['signIn'] as Map : null); } catch (_) {}
      return WfCompanyResult(200, 'OK', '',
          Map<String, dynamic>.from(data['company'] as Map));
    }

    final errCode = (data is Map && data['code'] is String) ? data['code'] as String : 'ERROR';
    final serverMsg = (data is Map && data['message'] is String) ? data['message'] as String : null;

    // Error table, Mobile API v1 §3.2
    switch (r.statusCode) {
      case 404:
        return WfCompanyResult(404, errCode,
            'Company code "$code" was not found. Use the short company code from HR — not the tenant ID (like T-00001).');
      case 401:
        return WfCompanyResult(401, errCode, 'Please sign in again.');
      case 426:
        return WfCompanyResult(426, errCode,
            serverMsg ?? 'Please update the app to continue.');
      case 429:
        return WfCompanyResult(429, errCode,
            serverMsg ?? 'Too many attempts. Please try again later.');
      default:
        if (r.statusCode >= 500) {
          return WfCompanyResult(r.statusCode, errCode,
              'The server had a problem. Please try again later.');
        }
        return WfCompanyResult(r.statusCode, errCode,
            serverMsg ?? 'Something went wrong. Please try again.');
    }
  }
}
