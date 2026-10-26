// ═══════════════════════════════════════════════════════════════════════════
// wf_menu_entitlement.dart — prod test (19 Oct): side-menu entries the company may not have
// (My reviews, Surveys). /config features decides when it names the module; otherwise the entry
// shows until the server answers 403 FEATURE_NOT_ENTITLED once — that is remembered here, and
// cleared when /config says true or the screen loads.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';

class WfMenuEntitlement {
  WfMenuEntitlement._();

  static const String reviews = 'reviews';
  static const String surveys = 'surveys';

  /// /config feature keys that may name each module (the first one present decides).
  static const Map<String, List<String>> featureKeys = {
    reviews: ['performanceReviews', 'reviews', 'selfReview'],
    surveys: ['surveys'],
  };

  static String _pref(String module) => 'wf_not_entitled_$module';

  /// Pure: shown when /config names it as true; hidden when false; otherwise shown unless a 403
  /// FEATURE_NOT_ENTITLED was remembered.
  static bool shownFrom(String module, Map<String, dynamic> features, {bool refused = false}) {
    for (final k in featureKeys[module] ?? const <String>[]) {
      if (features.containsKey(k)) return features[k] == true;
    }
    return !refused;
  }

  static Future<bool> shown(String module) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return shownFrom(module, await WfFeatures.all(), refused: prefs.getBool(_pref(module)) ?? false);
    } catch (_) {
      return true;
    }
  }

  /// 26 Oct (stale-data audit): a new /config was applied — the company may have bought the module
  /// since; the remembered refusals go (the next 403 hides the entry again). Never throws.
  static Future<void> clearAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final m in featureKeys.keys) {
        await prefs.remove(_pref(m));
      }
    } catch (_) {}
  }

  /// Pure (26 Oct, stale-data audit): does a refresh of [topics] mean a new /config was applied?
  static bool clearsOn(Set<String> topics) => topics.contains('all') || topics.contains('features');

  /// The screen got 403 FEATURE_NOT_ENTITLED ([refused] true) or loaded ([refused] false).
  static Future<void> note(String module, {required bool refused}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (refused) {
        await prefs.setBool(_pref(module), true);
      } else {
        await prefs.remove(_pref(module));
      }
    } catch (_) {}
  }
}
