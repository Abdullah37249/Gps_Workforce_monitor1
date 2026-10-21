// ═════════════════════════════════════════════════════════════════════════════
// wf_background_sync.dart — Phase 0 (17 Oct audit, blocker 5): the heartbeat, the server's
// commands and every queue keep going when the app is swiped away.
//
// Before, the heartbeat (and with it SIGN_OUT / WIPE / SESSION_CLOSED, offline clock-ins, breaks,
// Field Ops / CRM / Help Desk / Timekeeper forms, travel, visits, device events) ran only in the
// screen isolate. A swiped-away app sent nothing of that until it was opened again.
//
//   • The screen isolate writes a "still here" mark every 30 s ([startUiMark]).
//   • The shift service (MyTaskHandler, every 10 s) calls [tick]: when that mark is older than
//     [uiGoneAfter] — the screen side is gone — it sends the heartbeat about once a minute. The
//     heartbeat reply carries the commands and drains every queue (WfApi.heartbeat).
//   • Only one side sends at a time, so a queue is never read and rewritten by two isolates.
//
// In the shift service there is no screen: a sign-out / wipe / closed session stops RECORDING at
// once ([stopRecording]: the tracker here, and the native service through flutter.wf_server_stop);
// the screen finishes the sign-out (or the local close) the next time the app is opened.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io' show pid;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ViewModels/location_tracker_bulk_viewmodel.dart';
import 'wf_api.dart';
import 'wf_auth.dart';
import 'wf_policy.dart';

class WfBackgroundSync {
  WfBackgroundSync._();

  /// True in the shift service's isolate (and headless engines): no screen, no GetX, no
  /// MainActivity channels.
  static bool inBackground = false;

  /// Screen isolate → "still here" (ms since epoch).
  static const String kUiAliveMs = 'wf_ui_alive_ms';

  /// 17 Oct (Work-Force): the process that wrote [kUiAliveMs]. Android restarts the app when a
  /// permission is lowered; the dead screen's mark looked fresh for up to 150 s, so the shift
  /// service held the downgrade events back (sent 2 min 17 s late). A mark from another process is
  /// a screen that is gone.
  static const String kUiAlivePid = 'wf_ui_alive_pid';

  /// 17 Oct: set natively (flutter.wf_send_now, ms) when something the company is alerted to was
  /// recorded (location access lowered / back): the shift service sends at its next look (≤ 30 s).
  static const String kSendNow = 'wf_send_now';

  /// Set when the server ended recording (sign-out, wipe, closed session); the native service
  /// reads flutter.wf_server_stop. Cleared at the next clock-in and by the sign-out wipe.
  static const String kServerStop = 'wf_server_stop';

  static const String kServerStopAt = 'wf_server_stop_at';

  /// After a server stop the shift service stays only to send what is saved, at most this long.
  static const Duration drainAfterStopMax = Duration(minutes: 15);

  /// Any background sender (shift service or the 15-min job) → "beat sent" (ms), so two never
  /// beat within a minute of each other.
  static const String kBgBeatMs = 'wf_bg_beat_ms';

  static const Duration uiGoneAfter = Duration(seconds: 150);
  static const Duration beatEvery = Duration(seconds: 60);

  static Timer? _uiMark;
  static DateTime _lastBeat = DateTime.fromMillisecondsSinceEpoch(0);
  static DateTime _lastCheck = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _running = false;

  /// Pure: is the screen isolate still there (its mark at most [uiGoneAfter] old, written by this
  /// process when the writer is known)?
  static bool uiAlive(int? aliveMs, int nowMs, {int? markPid, int? myPid}) =>
      aliveMs != null && nowMs - aliveMs <= uiGoneAfter.inMilliseconds &&
      (markPid == null || myPid == null || markPid == myPid);

  /// Pure: is a heartbeat due from the shift service? [sendNowMs] newer than the last beat skips
  /// the one-minute spacing.
  static bool beatDue({required int? uiAliveMs, required int nowMs, required int lastBeatMs,
          int? markPid, int? myPid, int? sendNowMs}) =>
      !uiAlive(uiAliveMs, nowMs, markPid: markPid, myPid: myPid) &&
      (nowMs - lastBeatMs >= beatEvery.inMilliseconds || (sendNowMs != null && sendNowMs > lastBeatMs));

  /// True in the screen isolate once Home started its alive mark.
  static bool get hasScreen => _uiMark != null;

  /// The screen isolate: once, after runApp.
  static void startUiMark() {
    if (inBackground || _uiMark != null) return;
    Future<void> mark() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(kUiAlivePid, pid);
        await prefs.setInt(kUiAliveMs, DateTime.now().millisecondsSinceEpoch);
      } catch (_) {}
    }
    unawaited(mark());
    _uiMark = Timer.periodic(const Duration(seconds: 30), (_) => mark());
  }

  /// The shift service, every 10 s (looks at most every 30 s — battery).
  static Future<void> tick() async {
    if (_running) return;
    if (DateTime.now().difference(_lastCheck) < const Duration(seconds: 30)) return;
    _lastCheck = DateTime.now();
    _running = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final now = DateTime.now().millisecondsSinceEpoch;
      final lastAny = [_lastBeat.millisecondsSinceEpoch, prefs.getInt(kBgBeatMs) ?? 0].reduce((a, b) => a > b ? a : b);
      if (!beatDue(uiAliveMs: prefs.getInt(kUiAliveMs), nowMs: now, lastBeatMs: lastAny,
          markPid: prefs.getInt(kUiAlivePid), myPid: pid, sendNowMs: prefs.getInt(kSendNow))) {
        return;
      }
      _lastBeat = DateTime.now();
      await prefs.setInt(kBgBeatMs, now);
      if (await WfAuth.token() == null) return;
      await WfPolicy.reload();   // Phase 1: this isolate reads the latest /config switches too
      debugPrint('💓 [BG] screen side gone — heartbeat + queues from the shift service');
      await WfApi.heartbeat(force: true);
    } catch (e) {
      debugPrint('⚠️ [BG] background sync: $e');
    } finally {
      _running = false;
    }
  }

  /// Phase 1 (17 Oct audit): the 15-min job's headless engine. When neither the screen nor the
  /// shift service has sent for a minute, it sends the heartbeat (server commands) and with it
  /// every queue — also after clock-out, with the app closed.
  static Future<void> headlessRun() async {
    inBackground = true;
    _lastCheck = DateTime.fromMillisecondsSinceEpoch(0);
    await tick();
  }

  /// No screen here: the server ended recording ([reason]: signed_out | wipe | session_closed).
  /// New points and native checks stop now; what is already saved is still sent.
  static Future<void> stopRecording(String reason) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kServerStop, reason);
      if (prefs.getInt(kServerStopAt) == null) await prefs.setInt(kServerStopAt, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
    try {
      await LocationBulkTracker.instance.stopWithoutSending();
    } catch (_) {}
    debugPrint('🛑 [BG] recording stopped by the server ($reason) — the app finishes when opened');
  }

  /// Pure: is recording stopped by the server ([value] = the kept reason)?
  static bool stopped(String? value) => value != null && value.isNotEmpty;

  /// A new session: the server's earlier stop no longer applies.
  static Future<void> clearStop(SharedPreferences prefs) async {
    try {
      await prefs.remove(kServerStop);
      await prefs.remove(kServerStopAt);
    } catch (_) {}
  }

  /// Pure: after a server stop, may the shift service stop? Yes once nothing is waiting, or
  /// [drainAfterStopMax] after the stop (the rest is sent when the app is opened).
  static bool serviceMayStop({required int pending, required int? stoppedAtMs, required int nowMs}) =>
      pending == 0 || stoppedAtMs == null || nowMs - stoppedAtMs >= drainAfterStopMax.inMilliseconds;
}
