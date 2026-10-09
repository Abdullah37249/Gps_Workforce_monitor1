// ═══════════════════════════════════════════════════════════════════════════
// wf_policy.dart — v10.10 (week 2): rules the server can set in /config, with today's values as
// fallbacks.
//
//   Read now (the server may not send them yet; the fallback is today's behaviour):
//     shortBreak.radiusM (100) · shortBreak.checkSec (30)
//     clockIn.freshFixWaitSec (15) · clockOut.freshFixWaitSec (10)
//     sync.intervalSec (120) · config.refreshSec (300)
//   Already on the server:
//     gpsRules.mockLocation = refuse | flag (flag = today's behaviour)
//
// The getters read an in-memory copy of the cached /config ([snapshot]), refreshed by
// [WfConfigRefresher] and on first use, so timers can read them without waiting.
// Nothing here touches location tracking (tracking.* stays with the tracker).
// ═══════════════════════════════════════════════════════════════════════════
import 'wf_api.dart';

class WfPolicy {
  WfPolicy._();

  /// The cached /config as last read (null = none yet → fallbacks).
  static Map<String, dynamic>? snapshot;

  static Future<void> reload() async {
    try { snapshot = await WfConfig.cached(); } catch (_) {}
  }

  /// Pure: the whole number at [path] in [cfg], clamped to [min]..[max]; [fallback] when missing.
  static int intAt(Map<String, dynamic>? cfg, List<String> path, int fallback, {int min = 1, int max = 86400}) {
    dynamic v = cfg;
    for (final k in path) {
      if (v is! Map) return fallback;
      v = v[k];
    }
    final n = v is num ? v : num.tryParse('${v ?? ''}');
    if (n == null || n <= 0) return fallback;
    return n.round().clamp(min, max);
  }

  /// Pure: the fake-GPS rule at clock-in / clock-out ('refuse' | 'flag'; anything else = flag).
  static String mockLocationOf(Map<String, dynamic>? cfg) {
    final g = cfg?['gpsRules'];
    final v = g is Map ? '${g['mockLocation'] ?? ''}'.trim().toLowerCase() : '';
    return v == 'refuse' ? 'refuse' : 'flag';
  }

  /// Pure: the message when a mocked fix must be refused, else null.
  static String? mockRefusal(Map<String, dynamic>? cfg, {required bool mocked, required bool clockIn}) {
    if (!mocked || mockLocationOf(cfg) != 'refuse') return null;
    return 'Fake location detected. Your company does not allow clock-${clockIn ? 'in' : 'out'} with a mock '
        'location app. Turn it off in Developer options and try again.';
  }

  static int get shortBreakRadiusM => intAt(snapshot, const ['shortBreak', 'radiusM'], 100, min: 10, max: 5000);
  static int get shortBreakCheckSec => intAt(snapshot, const ['shortBreak', 'checkSec'], 30, min: 10, max: 600);
  static int get clockInFixWaitSec => intAt(snapshot, const ['clockIn', 'freshFixWaitSec'], 15, min: 5, max: 60);
  static int get clockOutFixWaitSec => intAt(snapshot, const ['clockOut', 'freshFixWaitSec'], 10, min: 5, max: 60);
  static int get syncIntervalSec => intAt(snapshot, const ['sync', 'intervalSec'], 120, min: 30, max: 3600);
  static int get configRefreshSec => intAt(snapshot, const ['config', 'refreshSec'], 300, min: 60, max: 3600);
}
