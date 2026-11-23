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
  /// Build 97 (23 Nov phone test, Add shop): a spinner under a dialog that waits for the person
  /// ("This shop may already exist") is not stuck — it was reported as UI_STUCK with a screenshot
  /// after 8 s. Only indicators on the screen on top count; a covered one starts again from when
  /// it is uncovered.
  static DateTime? longestSince() {
    DateTime? oldest;
    final now = DateTime.now();
    final covered = <Object>[];
    for (final e in _since.entries) {
      final k = e.key;
      if (k is _AppBusyMarkerState && k.route != null && !k.route!.isCurrent) {
        covered.add(k);
        continue;
      }
      if (oldest == null || e.value.isBefore(oldest)) oldest = e.value;
    }
    for (final k in covered) {
      _since[k] = now;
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
  /// The screen this indicator is on (build 97: covered by a dialog = not counted).
  ModalRoute<Object?>? route;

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
  Widget build(BuildContext context) {
    route = ModalRoute.of(context);
    return widget.child;
  }
}
