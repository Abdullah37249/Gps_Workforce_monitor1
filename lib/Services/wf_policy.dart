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
import 'wf_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_api.dart';
import 'wf_fresh_fix.dart';

class WfPolicy {
  WfPolicy._();

  /// The cached /config as last read (null = none yet → fallbacks).
  static Map<String, dynamic>? snapshot;

  /// Run 2 (F13/F65): senders that run before the refresher (app start, the background engine)
  /// read the cached /config first — events at start-up went out unchained, as if the reliability
  /// switch were off.
  static Future<void> ensureLoaded() async {
    if (snapshot == null) await reload();
  }

  static Future<void> reload() async {
    try { snapshot = await WfConfig.cached(); } catch (_) {}
    await WfEngine.load();   // engine Stage 1: the engine in force, set by any of the app's engines
    // v10.12 (P1 notices): the native notices read the switch from prefs (they run without the UI)
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(kTrackingNoticesPref, trackingNoticesOf(snapshot));
    } catch (_) {}
  }

  // v10.12 (P1 notices): live "Tracking status" notices (WfNotices.kt) are local only, so they are
  // NOT behind reliabilityV1. Per-company kill switch: /config `flags.trackingNotices` (or
  // `features.trackingNotices`) = false turns them off; anything else → on.
  static const String kTrackingNoticesPref = 'wf_tracking_notices';

  /// Pure: the trackingNotices switch in [cfg] (only a real `false` turns it off).
  static bool trackingNoticesOf(Map<String, dynamic>? cfg) {
    // Contract (15 Oct): only flags.trackingNotices exists on the server (no features key)
    final m = cfg?['flags'];
    if (m is Map && m['trackingNotices'] is bool) return m['trackingNotices'] as bool;
    return true;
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

  /// Owner's ruling (17 Oct audit): a fake / mock location is refused at clock-in for EVERY
  /// company, whatever /config gpsRules.mockLocation says (Work-Force aligns the server), and a
  /// fake location seen during a shift ends it at once (LocationMonitorService; owner 5 Nov).
  static const bool kMockAlwaysRefused = true;

  /// Pure: the message when a mocked fix must be refused, else null.
  static String? mockRefusal(Map<String, dynamic>? cfg, {required bool mocked, required bool clockIn}) {
    if (!mocked) return null;
    if (!kMockAlwaysRefused && mockLocationOf(cfg) != 'refuse') return null;
    return 'Fake location detected. Clock-${clockIn ? 'in' : 'out'} is not allowed with a fake location app. '
        'Turn it off (Developer options → Select mock location app → None) and try again.';
  }

  /// Pure (Phase 0): is a fake location on now? [lastMockMs] = the native service's latest fake fix
  /// (flutter.wf_mock_last, 0 = none); on while it is at most 60 s old.
  static bool fakeLocationOnAt(int lastMockMs, int nowMs) => lastMockMs > 0 && nowMs - lastMockMs <= 60000;

  /// Phase 0: true while the native service sees fake fixes, or the last fresh fix was mocked.
  static Future<bool> fakeLocationOn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final last = prefs.get('wf_mock_last');
      if (fakeLocationOnAt(last is num ? last.toInt() : 0, DateTime.now().millisecondsSinceEpoch)) return true;
    } catch (_) {}
    return WfFreshFix.recent()?.isMocked == true;
  }

  static int get shortBreakRadiusM => intAt(snapshot, const ['shortBreak', 'radiusM'], 100, min: 10, max: 5000);
  static int get shortBreakCheckSec => intAt(snapshot, const ['shortBreak', 'checkSec'], 30, min: 10, max: 600);
  static int get clockInFixWaitSec => intAt(snapshot, const ['clockIn', 'freshFixWaitSec'], 15, min: 5, max: 60);
  static int get clockOutFixWaitSec => intAt(snapshot, const ['clockOut', 'freshFixWaitSec'], 10, min: 5, max: 60);
  static int get syncIntervalSec => intAt(snapshot, const ['sync', 'intervalSec'], 120, min: 30, max: 3600);
  // v10.12 (P1 send): the ONE switch for the reliability wiring (NET_STATE / STORAGE_LOW /
  // AUTO_TIME_OFF / CLOCK_MISMATCH on /events, `network` on /heartbeat, checks[] on
  // /device/health, speedAccuracyMps on /locations). /config `flags.reliabilityV1` (or
  // `features.reliabilityV1`) = true turns it on; anything else → [kReliabilityV1Default] (off).
  static const bool kReliabilityV1Default = false;

  /// Test hook: forces the switch (null = read /config).
  static bool? reliabilityV1Override;

  /// Pure: the reliabilityV1 switch in [cfg] (only a real `true` turns it on).
  static bool reliabilityV1Of(Map<String, dynamic>? cfg) {
    // Contract (15 Oct): the server sends flags.reliabilityV1 (features kept only as a fallback)
    for (final k in const ['flags', 'features']) {
      final m = cfg?[k];
      if (m is Map && m['reliabilityV1'] is bool) return m['reliabilityV1'] as bool;
    }
    return kReliabilityV1Default;
  }

  static bool get reliabilityV1 => reliabilityV1Override ?? reliabilityV1Of(snapshot);

  static int get configRefreshSec => intAt(snapshot, const ['config', 'refreshSec'], 300, min: 60, max: 3600);
}
