// ═══════════════════════════════════════════════════════════════════════════
// app_busy.dart — v10.10 (MOBILE_API §28, UI_STUCK spinnerSec): which loading indicators are on
// screen and since when.
//
// [AppBusyMarker] wraps a spinner / skeleton; it registers while it is mounted. WfUiStuck asks
// [AppBusy.longestSince] and reports a spinner that stays longer than /config.uiStuck.spinnerSec.
// Nothing is recorded here: it is only a list of start times in memory.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/widgets.dart';

class AppBusy {
  AppBusy._();

  static final Map<Object, DateTime> _since = {};

  static void start(Object key) => _since[key] = DateTime.now();
  static void stop(Object key) => _since.remove(key);

  /// When the longest-running indicator on screen started (null = none).
  static DateTime? longestSince() {
    DateTime? oldest;
    for (final t in _since.values) {
      if (oldest == null || t.isBefore(oldest)) oldest = t;
    }
    return oldest;
  }

  /// Pure: has an indicator been on screen for at least [limit] at [now]?
  static bool stuckFor(DateTime? since, Duration limit, DateTime now) =>
      since != null && now.difference(since) >= limit;

  @visibleForTesting
  static void clear() => _since.clear();
}

/// Marks [child] (a spinner or a skeleton) as "busy" while it is mounted.
class AppBusyMarker extends StatefulWidget {
  final Widget child;
  const AppBusyMarker({super.key, required this.child});
  @override
  State<AppBusyMarker> createState() => _AppBusyMarkerState();
}

class _AppBusyMarkerState extends State<AppBusyMarker> {
  @override
  void initState() {
    super.initState();
    AppBusy.start(this);
  }

  @override
  void dispose() {
    AppBusy.stop(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
