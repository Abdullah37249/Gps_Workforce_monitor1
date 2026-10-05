// ═══════════════════════════════════════════════════════════════════════════
// app_usage_service.dart — "App usage today" numbers, measured on this phone
// since local midnight (shown by AppUsageCard on Home).
//
//   • Screen time  — time the app was in the foreground (lifecycle resumed →
//                    paused), split correctly at midnight.
//   • Data used    — this app's own network traffic since midnight, from
//                    Android's NetworkStatsManager (own UID, no permission);
//                    fallback: TrafficStats deltas while the app runs.
//   • Points       — route points saved today (counted in DBHelper.insertPoint,
//                    also from the background service isolate).
//
// Read-only for the rest of the app: nothing here changes tracking, sync or
// attendance behaviour.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppUsage with WidgetsBindingObserver {
  AppUsage._();
  static final AppUsage instance = AppUsage._();

  static const _channel = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/app_usage');
  static const _kScreenPrefix = 'wf_usage_screen_ms_'; // + yyyy-MM-dd
  static const _kPointsPrefix = 'wf_usage_points_';    // + yyyy-MM-dd
  static const _kNetDay = 'wf_usage_net_day';
  static const _kNetToday = 'wf_usage_net_today';
  static const _kNetLast = 'wf_usage_net_last';

  DateTime? _resumedAt;
  bool _started = false;

  static String dayKey([DateTime? t]) {
    final d = t ?? DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static DateTime get _midnight {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  /// Call once at app start (after WidgetsFlutterBinding.ensureInitialized).
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    final s = WidgetsBinding.instance.lifecycleState;
    if (s == null || s == AppLifecycleState.resumed) _resumedAt = DateTime.now();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumedAt ??= DateTime.now();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _flushScreen();
    }
  }

  /// Adds the open session (up to now) to the stored totals, split by day.
  Future<void> _flushScreen() async {
    final from = _resumedAt;
    if (from == null) return;
    final now = DateTime.now();
    _resumedAt = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed ? now : null;
    if (!now.isAfter(from)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      var start = from;
      while (start.isBefore(now)) {
        final nextMidnight = DateTime(start.year, start.month, start.day + 1);
        final end = now.isBefore(nextMidnight) ? now : nextMidnight;
        final k = '$_kScreenPrefix${dayKey(start)}';
        await prefs.setInt(k, (prefs.getInt(k) ?? 0) + end.difference(start).inMilliseconds);
        start = end;
      }
    } catch (_) {}
  }

  /// Foreground time today, including the session that is open right now.
  Future<Duration> screenTimeToday() async {
    await _flushScreen();
    try {
      final prefs = await SharedPreferences.getInstance();
      return Duration(milliseconds: prefs.getInt('$_kScreenPrefix${dayKey()}') ?? 0);
    } catch (_) {
      return Duration.zero;
    }
  }

  /// Route points saved today (any isolate).
  Future<int> pointsToday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // the background service writes from another isolate
      return prefs.getInt('$_kPointsPrefix${dayKey()}') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Called by DBHelper.insertPoint after a point is saved.
  static Future<void> countPoint() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final k = '$_kPointsPrefix${dayKey()}';
      await prefs.setInt(k, (prefs.getInt(k) ?? 0) + 1);
    } catch (_) {}
  }

  /// Bytes sent + received by this app since midnight (null = not available).
  /// Android's network history (NetworkStatsManager) is written with a delay, so
  /// today's value can lag far behind; the live TrafficStats counter is also
  /// accumulated while the app runs, and the larger of the two is shown.
  Future<int?> dataUsedToday() async {
    int? history;
    try {
      history = await _channel.invokeMethod<int>('dataSince', {'startMillis': _midnight.millisecondsSinceEpoch});
    } catch (_) {}
    final live = await _liveToday();
    if (history == null && live == null) return null;
    final h = (history ?? 0) < 0 ? 0 : (history ?? 0);
    final l = live ?? 0;
    return h > l ? h : l;
  }

  /// TrafficStats (since boot) → today's total from the deltas seen while the app runs.
  Future<int?> _liveToday() async {
    try {
      final total = await _channel.invokeMethod<int>('trafficTotal');
      if (total == null || total < 0) return null;
      final prefs = await SharedPreferences.getInstance();
      final today = dayKey();
      final sameDay = prefs.getString(_kNetDay) == today;
      var acc = sameDay ? (prefs.getInt(_kNetToday) ?? 0) : 0;
      final last = prefs.getInt(_kNetLast);
      if (last != null && sameDay) {
        acc += total >= last ? total - last : total; // counter resets after a reboot
      }
      await prefs.setString(_kNetDay, today);
      await prefs.setInt(_kNetToday, acc);
      await prefs.setInt(_kNetLast, total);
      return acc;
    } catch (_) {
      return null;
    }
  }

  // ── Formatting ────────────────────────────────────────────────────────────
  static String formatDuration(Duration d) {
    final m = d.inMinutes;
    if (m < 1) return d.inSeconds > 0 ? '<1 min' : '0 min';
    if (m < 60) return '$m min';
    final h = m ~/ 60, r = m % 60;
    return r == 0 ? '$h h' : '$h h ${r.toString().padLeft(2, '0')} min';
  }

  static String formatBytes(int? b) {
    if (b == null) return '—';
    if (b < 1024) return '$b B';
    const units = ['KB', 'MB', 'GB'];
    double v = b / 1024;
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v < 10 ? v.toStringAsFixed(1) : v.toStringAsFixed(0)} ${units[i]}';
  }
}
