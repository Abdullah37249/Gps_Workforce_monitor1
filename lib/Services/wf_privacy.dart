// ═════════════════════════════════════════════════════════════════════════════
// wf_privacy.dart — Phase 0 (17 Oct audit, Play policy): the privacy-policy link INSIDE the app.
// Google Play's User Data policy wants it in the app as well as in Play Console.
//
// The address comes from Work-Force (`privacyPolicyUrl` on POST /company and GET /consent; null
// until the platform sets it), else from the build (--dart-define=WF_PRIVACY_URL=https://…).
// With neither, no link is shown — never a made-up address. https only.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class WfPrivacy {
  WfPrivacy._();

  /// Kept by the sign-out wipe (the sign-in screen shows the link too).
  static const String kUrl = 'wf_privacy_policy_url';
  static const String _built = String.fromEnvironment('WF_PRIVACY_URL');

  /// Pure: an https address with a host, else null.
  static String? clean(Object? raw) {
    final s = '${raw ?? ''}'.trim();
    final u = Uri.tryParse(s);
    return (u != null && u.scheme == 'https' && u.host.isNotEmpty) ? s : null;
  }

  /// Pure: the address to show — the server's ([saved]) first, else the build's ([built]).
  static String? pick(String? saved, String built) => clean(saved) ?? clean(built);

  /// From a POST /company or GET /consent reply: kept when sent; a null sent by the server
  /// removes the kept one (the build's address, if any, is used then).
  static Future<void> note(Map? reply) async {
    if (reply == null || !reply.containsKey('privacyPolicyUrl')) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final u = clean(reply['privacyPolicyUrl']);
      u == null ? await prefs.remove(kUrl) : await prefs.setString(kUrl, u);
    } catch (_) {}
  }

  static Future<String?> url() async {
    try {
      return pick((await SharedPreferences.getInstance()).getString(kUrl), _built);
    } catch (_) {
      return clean(_built);
    }
  }

  static Future<bool> open() async {
    final u = await url();
    if (u == null) return false;
    try {
      return await launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
