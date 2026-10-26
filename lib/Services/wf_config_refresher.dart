// ═══════════════════════════════════════════════════════════════════════════
// wf_config_refresher.dart — v10.10 (week 2): server switches reach the phone without a sign-in.
//
//   • When the app comes back to the screen: GET /config if the copy is older than 60 s.
//   • While the app is on screen: every config.refreshSec (default 5 min), clocked in or not.
//   • As before: the heartbeat RELOAD_CONFIG / configVersion and the FCM RELOAD_CONFIG push.
//   Requests carry If-None-Match, so an unchanged config is a cheap 304.
//   After a load: WfPolicy's in-memory copy and the signed-in user's login model follow it.
//
// Started from WfAppSession.init() (which main() calls after runApp), so main.dart is unchanged.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../ViewModels/login_view_model.dart';
import 'wf_api.dart';
import 'wf_menu_entitlement.dart';
import 'wf_policy.dart';
import 'wf_push.dart';
import 'wf_refresh.dart';
import 'wf_state_check.dart';
import 'wf_ui_stuck.dart';

class WfConfigRefresher {
  WfConfigRefresher._();

  static AppLifecycleListener? _listener;
  static StreamSubscription<Set<String>>? _configSub;
  static Timer? _timer;
  static bool _busy = false;

  static void start() {
    if (_listener != null) return;
    // 26 Oct (stale-data audit): a new /config (WfRefresh.configChanged) clears the remembered
    // "not in your plan" side-menu refusals — a module bought since shows again
    _configSub ??= WfRefresh.changes.listen((t) {
      if (WfMenuEntitlement.clearsOn(t)) unawaited(WfMenuEntitlement.clearAll());
    });
    _listener = AppLifecycleListener(onStateChange: (s) {
      if (s == AppLifecycleState.resumed) {
        unawaited(WfStateCheck.run());   // v10.10 (week 2): a permission changed while away
        unawaited(WfRefresh.followSavedProfile());   // owner (17 Oct): a push handled while closed
        unawaited(applyPending());   // 26 Oct (stale-data audit): REFRESH / NOTIFY run with no screen
        unawaited(refresh(maxAge: const Duration(seconds: 60)));
        _schedule();
      } else if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden || s == AppLifecycleState.detached) {
        _timer?.cancel();
        _timer = null;
      }
    });
    unawaited(WfPolicy.reload().then((_) => _schedule()));
    unawaited(applyPending());   // 26 Oct (stale-data audit): kept while the app was closed
  }

  /// 26 Oct (stale-data audit): topics a background push refreshed with no screen open — the open
  /// screens follow them now (WfPush.keepForResume). Never throws.
  static Future<void> applyPending() async {
    try {
      final topics = await WfPush.takePending();
      if (topics.isNotEmpty) await WfRefresh.apply(topics, source: 'resume');
    } catch (_) {}
  }

  static void _schedule() {
    _timer?.cancel();
    final every = Duration(seconds: WfPolicy.configRefreshSec);
    _timer = Timer.periodic(every, (_) => unawaited(refresh(maxAge: every - const Duration(seconds: 5))));
  }

  /// GET /config when the saved copy is older than [maxAge] (ETag), then refresh what follows it.
  static Future<void> refresh({Duration maxAge = const Duration(seconds: 60)}) async {
    if (_busy) return;
    _busy = true;
    try {
      final before = WfPolicy.configRefreshSec;
      final cfg = await WfConfig.load(maxAge: maxAge);
      await WfPolicy.reload();
      unawaited(WfStateCheck.run());
      unawaited(WfUiStuck.reloadRules());
      if (cfg != null) _syncLoginModel(cfg);
      if (WfPolicy.configRefreshSec != before && _timer != null) _schedule();
    } catch (e) {
      debugPrint('⚠️ [ConfigRefresher] $e');
    } finally {
      _busy = false;
    }
  }

  /// The in-memory login copy follows the live config (its cached_* prefs already do, via
  /// WfConfig.applyToLegacyPrefs), so nothing keeps a sign-in-time value.
  static void _syncLoginModel(Map<String, dynamic> cfg) {
    try {
      if (!Get.isRegistered<LoginViewModel>()) return;
      final vm = Get.find<LoginViewModel>();
      final u = vm.currentUser.value;
      if (u == null) return;
      final e = WfConfig.legacyItems('employee', cfg).first;
      String? nz(dynamic v) => (v == null || '$v'.isEmpty) ? null : '$v';
      final geo = nz(e['geo_fencing']), end = nz(e['END_TIME']), entry = nz(e['ENTRY_TIME']),
          ot = nz(e['OVER_TIME']), shift = nz(e['SHIFT']), before = nz(e['ALLOW_CHECK_IN_BEFORE_SHIFT']);
      if (geo == u.geo_fencing && end == u.end_time && entry == u.entry_time && ot == u.over_time &&
          shift == u.shift && before == u.allow_check_in_before_shift) {
        return;
      }
      u.geo_fencing = geo ?? u.geo_fencing;
      u.end_time = end ?? u.end_time;
      u.entry_time = entry ?? u.entry_time;
      u.over_time = ot ?? u.over_time;
      u.shift = shift ?? u.shift;
      u.allow_check_in_before_shift = before ?? u.allow_check_in_before_shift;
      vm.currentUser.refresh();
    } catch (_) {}
  }
}
