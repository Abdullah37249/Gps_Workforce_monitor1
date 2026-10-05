// ═════════════════════════════════════════════════════════════════════════════
// WfIdentity — the company's ID and phone formats (v10.4, MOBILE_API.md §23.1)
// From /config.identity and GET /field-ops/home → identity; kept in preferences so the forms
// format and check offline too. Pakistan until the first answer.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'wf_identity_rules.dart';

export 'wf_identity_rules.dart';

class WfIdentity {
  WfIdentity._();
  static const String _kRules = 'wf_identity';
  static IdentityRules rules = IdentityRules.pakistan;

  static Future<IdentityRules> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kRules);
      if (raw != null) rules = IdentityRules.fromJson(jsonDecode(raw) as Map);
    } catch (_) {}
    return rules;
  }

  static Future<void> apply(dynamic j) async {
    if (j is! Map || j['country'] == null) return;
    rules = IdentityRules.fromJson(j);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kRules, jsonEncode(j));
    } catch (_) {}
  }
}
