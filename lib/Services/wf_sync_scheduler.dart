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
//
// Run 1 (Work-Force #21): attendance goes BEFORE the location points. While the clock-in /
// clock-out tasks run and a clock-in is still waiting, the scheduler holds the tracker's own upload
// lease (`wf_points_sync_lease`, shared by the app and the background service), so the tracker's
// "internet is back" upload waits; right after attendance the lease is let go and the points are
// sent. The tracker file is not changed: it already skips an upload while another owner holds
// the lease, and the lease ends by itself after [attendanceFirstMax].
//
// Run 1 (S7): every queue the Home card counts as "other items" is sent by the 'queues' task
// (WfOutbox.syncQueues), not only by the screen or event that made it.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../Database/db_helper.dart';
import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'wf_policy.dart';
import 'wf_health.dart';
import 'wf_recovery.dart';

/// Fixed run order (lower first): clock-ins before clock-outs, then everything else.
class WfSyncOrder {
  static const int clockIn = 10;
  static const int clockOut = 20;
  static const int homeCard = 30;
  /// Run 1 (S7): every other queue (phone status, presence checks, field operations, travel …)
  static const int queues = 35;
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

  /// One task may not hold up the rest for longer than this. Without a limit one send that never
  /// finished stopped every later send until the app restarted (MSFAB1 EMP-0011, 6 Nov).
  /// The work itself is not cancelled; every send carries its own reference, so it is safe to repeat.
  @visibleForTesting
  static Duration taskLimit = const Duration(minutes: 5);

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
    // v10.12 (P3): backoff + resume at once on a validated network (wf_recovery.dart)
    WfRecovery.start(count: () async => WfHealth.pendingRecords(), resume: runNow);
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

  // ── Run 1 (Work-Force #21): attendance before the location points ─────────

  /// The longest the points wait for attendance. The lease also ends by itself at this age.
  static const Duration attendanceFirstMax = Duration(seconds: 45);

  /// The tracker's upload lease (LocationBulkTracker._prefSyncLease): {owner, until (ms epoch)}.
  static const String kPointsLease = 'wf_points_sync_lease';
  static const String leaseOwner = 'attendance-first';

  /// Pure: the tasks that must finish before the points are sent (clock-ins and clock-outs).
  static bool isAttendance(int order) => order <= WfSyncOrder.clockOut;

  /// Pure: the lease text that makes the tracker wait until [until].
  static String leaseValue(DateTime until) => jsonEncode({'owner': leaseOwner, 'until': until.millisecondsSinceEpoch});

  /// Hooks (replaced in tests): is a clock-in waiting / hold or let go of the points / send them.
  @visibleForTesting
  static Future<bool> Function() clockInWaiting = _clockInWaitingDb;
  @visibleForTesting
  static Future<void> Function(bool hold) holdPoints = _holdPointsLease;
  @visibleForTesting
  static Future<void> Function() sendPoints = _sendPointsNow;

  static Future<bool> _clockInWaitingDb() async {
    try {
      final db = await DBHelper().database;
      final r = await db.rawQuery(
          'SELECT COUNT(*) c FROM ${DBHelper.attendanceTable} WHERE COALESCE(posted,0) = 0');
      return ((r.first['c'] as int?) ?? 0) > 0;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _holdPointsLease(bool hold) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (hold) {
        await prefs.setString(kPointsLease, leaseValue(DateTime.now().add(attendanceFirstMax)));
        return;
      }
      await prefs.reload();
      final raw = prefs.getString(kPointsLease);
      if (raw != null && (jsonDecode(raw) as Map)['owner'] == leaseOwner) await prefs.remove(kPointsLease);
    } catch (_) {}
  }

  static Future<void> _sendPointsNow() async {
    try {
      await LocationBulkTracker.instance.syncPendingRecords();
    } catch (e) {
      debugPrint('⚠️ [SYNC] points after attendance: $e');
    }
  }

  /// Runs every task once, in order. A call during a run queues exactly one more run.
  static Future<void> runNow(String reason) async {
    if (_running) {
      _again = true;
      return;
    }
    // v10.12 (P3): after failed runs the periodic timer waits for the backoff (15 s .. 15 min)
    if (!WfRecovery.mayRun(reason, DateTime.now())) return;
    _running = true;
    try {
      do {
        _again = false;
        final names = orderOf({for (final e in _tasks.entries) e.key: e.value.order});
        // Work-Force #21: the lease is taken FIRST (before the slower database check) so the
        // tracker's own "internet is back" upload, started at the same moment, finds it.
        final hasAttendance = names.any((n) => isAttendance(_tasks[n]?.order ?? 999));
        var holding = false;
        if (hasAttendance) {
          await holdPoints(true);
          holding = true;
          if (!await clockInWaiting()) {
            await holdPoints(false);
            holding = false;
            // the tracker's own upload may have met the lease in that moment: send now
            if (reason == 'online') unawaited(sendPoints());
          } else {
            debugPrint('🔒 [SYNC] clock-in waiting ($reason): points wait for attendance');
          }
        }
        try {
          for (final n in names) {
            final t = _tasks[n];
            if (t == null) continue;
            if (holding && !isAttendance(t.order)) {
              holding = false;
              await _afterAttendance(reason);
            }
            try {
              await t.run().timeout(taskLimit);
            } on TimeoutException {
              debugPrint('⏱️ [SYNC] $n ($reason): over the limit, the next task runs');
            } catch (e) {
              debugPrint('⚠️ [SYNC] $n ($reason): $e');
            }
          }
        } finally {
          if (holding) await _afterAttendance(reason);
        }
      } while (_again);
    } finally {
      _running = false;
      _armTimer();   // picks up a new sync.intervalSec from /config
    }
    await WfRecovery.afterRun();   // v10.12 (P3): back off or reset; alert only when action is needed
  }

  /// Attendance is done: the lease is let go and the points waiting are sent now.
  static Future<void> _afterAttendance(String reason) async {
    await holdPoints(false);
    debugPrint('🔓 [SYNC] attendance done ($reason): points are sent now');
    unawaited(sendPoints());
  }

  @visibleForTesting
  static void resetForTest() {
    _stop();
    _tasks.clear();
    WfRecovery.resetForTest();
    WfRecovery.enabled = false;   // v10.12 (P3): the recovery has its own tests
    _running = false;
    _again = false;
    clockInWaiting = () async => false;
    holdPoints = (_) async {};
    sendPoints = () async {};
  }
}
