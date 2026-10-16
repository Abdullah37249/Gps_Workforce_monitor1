// MOBILE_API (16 Oct): the company logo on the sign-in screen. POST /company gives `logoUrl`
// (null = no logo); GET /company/:code/logo is public (no token), PNG / JPEG, 404 when none.
// The bytes are kept on the phone so the logo also shows offline; refreshed at most hourly.
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_network.dart';

class WfCompanyLogo {
  WfCompanyLogo._();

  static const String kUrl = 'wf_company_logo_url';    // '' = the company has no logo
  static const String kBytes = 'wf_company_logo_b64';
  static const String kAt = 'wf_company_logo_at';

  /// From the POST /company reply (called on the company-code screen).
  static Future<void> noteCompany(Map<String, dynamic> company, String code) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = company['logoUrl'] ?? company['logo'];   // Audit 2: `logoUrl` is the server's name
    final url = raw == null ? '' : '$raw'.trim();
    final full = url.isEmpty ? '' : (logoIsAbsolute(url) ? url : '${WfNetwork.base}/company/${Uri.encodeComponent(code)}/logo');
    if (prefs.getString(kUrl) != full) {
      await prefs.remove(kBytes);
      await prefs.remove(kAt);
    }
    await prefs.setString(kUrl, full);
  }

  /// Audit 2: only an https address is fetched as given; anything else uses the public route.
  static bool logoIsAbsolute(String url) => Uri.tryParse(url)?.scheme == 'https';

  /// The logo bytes (cached; downloaded when missing or older than an hour). Null = no logo.
  static Future<List<int>?> bytes() async {
    final prefs = await SharedPreferences.getInstance();
    // a company chosen before this build: no logoUrl kept yet → the public route by its code
    final code = prefs.getString('company_code') ?? prefs.getString('companyCode') ?? '';
    final url = prefs.getString(kUrl) ??
        (code.isEmpty ? '' : '${WfNetwork.base}/company/${Uri.encodeComponent(code)}/logo');
    if (url.isEmpty) return null;
    final b64 = prefs.getString(kBytes);
    final at = DateTime.tryParse(prefs.getString(kAt) ?? '');
    final fresh = at != null && DateTime.now().difference(at) < const Duration(hours: 1);
    if (b64 != null && fresh) return base64Decode(b64);
    try {
      final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
      final type = r.headers['content-type'] ?? '';
      if (r.statusCode == 200 && type.startsWith('image/') && r.bodyBytes.isNotEmpty) {
        await prefs.setString(kBytes, base64Encode(r.bodyBytes));
        await prefs.setString(kAt, DateTime.now().toIso8601String());
        return r.bodyBytes;
      }
      if (r.statusCode == 404) {
        await prefs.remove(kBytes);
        return null;
      }
    } catch (_) {}
    return b64 == null ? null : base64Decode(b64);
  }
}
