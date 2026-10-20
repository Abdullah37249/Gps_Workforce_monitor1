// §33 demo company: company.demo (sign-in reply, POST /company reply, /config.company) is kept
// with the company and shown as a small amber "DEMO" pill (Settings, Profile, sign-in screen).
// Nothing else changes for a demo company.
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WfCompanyDemo {
  WfCompanyDemo._();

  static const String kDemo = 'wf_company_demo';

  /// True while the current company is a demo company (screens listen).
  static final ValueNotifier<bool> isDemo = ValueNotifier<bool>(false);

  /// Pure: company.demo of a company block; null when the block does not say.
  static bool? demoOf(dynamic company) {
    if (company is! Map || !company.containsKey('demo')) return null;
    final v = company['demo'];
    return v == true || '$v'.toLowerCase() == 'true';
  }

  static bool _loaded = false;

  /// Reads the stored flag once (the pill calls it).
  static void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    load();
  }

  /// Reads the stored flag (app start / screens).
  static Future<bool> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      isDemo.value = p.getBool(kDemo) ?? false;
    } catch (_) {}
    return isDemo.value;
  }

  /// Stores the flag of a company block (a block without `demo` leaves it unchanged).
  static Future<void> note(dynamic company) async {
    final d = demoOf(company);
    if (d == null) return;
    await set(d);
  }

  static Future<void> set(bool demo) async {
    _loaded = true;
    isDemo.value = demo;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(kDemo, demo);
    } catch (_) {}
  }
}
