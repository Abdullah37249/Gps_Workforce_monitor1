// ═══════════════════════════════════════════════════════════════════════════
// wf_sync_scheduler.dart — v10.10 (audit week 3, battery): ONE timer for the periodic sends.
//
// Before, four timers each woke the app every 2 minutes (attendance IN, attendance OUT, the home
// card's auto-sync and the sign-out outbox). Each owner now registers its existing sync call here
// with an order; the scheduler runs them one after another:
//   • every WfPolicy.syncIntervalSec (/config sync.intervalSec, else 120 s),
//   • when the internet comes back,
//   • when the app comes back on screen.
// A run never overlaps another one. A task that fails does not stop the others.
//
// Location points are NOT sent from here: the home card's task only asks the tracker to drain its
// queue exactly as before (LocationBulkTracker.syncPendingRecords); the tracker decides everything.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'wf_policy.dart';

/// Fixed run order (lower first): clock-ins before clock-outs, then everything else.
class WfSyncOrder {
  static const int clockIn = 10;
  static const int clockOut = 20;
  static const int homeCard = 30;
  static const int outbox = 40;
}

class WfSyncScheduler {
  WfSyncScheduler._();

  static final Map<String, ({int order, Future<void> Function() run})> _tasks = {};
  static Timer? _timer;
  static int _timerSec = 0;
  static StreamSubscription? _net;
  static AppLifecycleListener? _life;
  static bool _running = false;
  static bool _again = false;
  static bool _wasOnline = true;

  /// Adds (or replaces) the task [name]. Starts the scheduler on first use.
  static void register(String name, int order, Future<void> Function() run) {
    _tasks[name] = (order: order, run: run);
    _start();
  }

  static void unregister(String name) {
    _tasks.remove(name);
    if (_tasks.isEmpty) _stop();
  }

  /// Pure: the task names in run order.
  static List<String> orderOf(Map<String, int> orders) =>
      (orders.entries.toList()..sort((a, b) => a.value != b.value ? a.value.compareTo(b.value) : a.key.compareTo(b.key)))
          .map((e) => e.key)
          .toList();

  static void _start() {
    _armTimer();
    try {
      _net ??= Connectivity().onConnectivityChanged.listen((r) {
        final online = r.any((x) => x != ConnectivityResult.none);
        if (online && !_wasOnline) runNow('online');
        _wasOnline = online;
      }, onError: (_) {});
    } catch (_) {
      // no plugin binding (tests / headless): the timer still runs
    }
    try {
      _life ??= AppLifecycleListener(onResume: () => runNow('resume'));
    } catch (_) {
      // no binding yet (tests / headless): timer and connectivity still work
    }
  }

  static void _armTimer() {
    final sec = WfPolicy.syncIntervalSec;
    if (_timer != null && sec == _timerSec) return;
    _timer?.cancel();
    _timerSec = sec;
    _timer = Timer.periodic(Duration(seconds: sec), (_) => runNow('periodic'));
  }

  static void _stop() {
    _timer?.cancel();
    _timer = null;
    _timerSec = 0;
    _net?.cancel();
    _net = null;
    _life?.dispose();
    _life = null;
  }

  /// Runs every task once, in order. A call during a run queues exactly one more run.
  static Future<void> runNow(String reason) async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        final names = orderOf({for (final e in _tasks.entries) e.key: e.value.order});
        for (final n in names) {
          final t = _tasks[n];
          if (t == null) continue;
          try {
            await t.run();
          } catch (e) {
            debugPrint('⚠️ [SYNC] $n ($reason): $e');
          }
        }
      } while (_again);
    } finally {
      _running = false;
      _armTimer();   // picks up a new sync.intervalSec from /config
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _stop();
    _tasks.clear();
    _running = false;
    _again = false;
  }
}
