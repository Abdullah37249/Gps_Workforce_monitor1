// ═════════════════════════════════════════════════════════════════════════════
// v10.12 (P3): self-recovery for the periodic sends (WfSyncScheduler).
//
// Before: the scheduler retried every sync.intervalSec (120 s) forever, whatever happened.
// Now:
//   • failed runs back off: base 15 s, doubling, at most 15 min, with jitter; reset on success.
//     Only the 'periodic' timer waits for the backoff; 'online', 'resume' and 'validated' runs go
//     at once (a network or the user coming back is a new chance).
//   • when the network monitor reports a validated network again, a run starts at once.
//   • the user is told ONLY when action is needed: records unsent for more than 24 h, or a
//     permission / setting blocking tracking during a shift. At most once a day per kind.
//   • records are NEVER dropped here: this file only decides WHEN to try again.
//
// Pure part (tested in test/v1012_p3_recovery_test.dart): backoffDelay(), runOutcome(),
// recoveryAlerts().
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:shared_preferences/shared_preferences.dart';

import 'wf_net_monitor.dart';

// ── pure ─────────────────────────────────────────────────────────────────────
const Duration kBackoffBase = Duration(seconds: 15);
const Duration kBackoffMax = Duration(minutes: 15);
const Duration kUnsentAlertAfter = Duration(hours: 24);

/// v10.12 (P3): wait before the next try after [failures] failed runs in a row.
/// 0 failures → no wait. Otherwise cap = min(15 s × 2^(failures-1), 15 min) and the wait is
/// cap/2 + jitter × cap/2 ([jitter01] in 0..1), so it is never more than 15 min.
Duration backoffDelay(int failures, double jitter01) {
  if (failures <= 0) return Duration.zero;
  final j = jitter01.isNaN ? 0.0 : jitter01.clamp(0.0, 1.0);
  final exp = min(failures - 1, 20); // 15 s × 2^20 is far past the cap already
  final capMs = min(kBackoffBase.inMilliseconds * (1 << exp), kBackoffMax.inMilliseconds);
  return Duration(milliseconds: (capMs / 2 + j * capMs / 2).round());
}

enum RunOutcome { success, failure, unknown }

/// v10.12 (P3): did a run make progress? [before] = unsent records after the previous run
/// (null = not known), [after] = unsent records now (null = could not be counted).
RunOutcome runOutcome(int? before, int? after) {
  if (after == null) return RunOutcome.unknown;
  if (after == 0) return RunOutcome.success;
  if (before == null) return RunOutcome.unknown;
  return after < before ? RunOutcome.success : RunOutcome.failure;
}

enum RecoveryAlert { unsentLong, locationPermission, gpsOff }

/// v10.12 (P3): what the user must act on. A null (unreadable) setting never raises an alert.
List<RecoveryAlert> recoveryAlerts({
  DateTime? unsentSince,
  required DateTime now,
  bool clockedIn = false,
  bool? locationPermission,
  bool? gpsOn,
}) =>
    [
      if (unsentSince != null && now.difference(unsentSince) > kUnsentAlertAfter) RecoveryAlert.unsentLong,
      if (clockedIn && locationPermission == false) RecoveryAlert.locationPermission,
      if (clockedIn && gpsOn == false) RecoveryAlert.gpsOff,
    ];

String recoveryAlertText(RecoveryAlert a) => switch (a) {
      RecoveryAlert.unsentLong =>
        'Some records have not been sent for more than a day. They are safe on this phone. Connect to the internet and open the app.',
      RecoveryAlert.locationPermission =>
        'Location permission is off, so your route cannot be recorded. Open Device health to allow it.',
      RecoveryAlert.gpsOff => 'Location (GPS) is off, so your route cannot be recorded. Turn it on.',
    };

// Contract (15 Oct): heartbeat `stateMismatch {serverClockedIn, sessionId, lastEventAt, onBreak,
// reason}` — sent only when phone and server disagree and no attendance is pending. The app NEVER
// changes attendance from it: it only stores a notice (pref wf_state_mismatch) for the user.
/// Pure: the notice text for a mismatch, or null when there is nothing to tell.
String? stateMismatchNotice(Object? mismatch, {required bool phoneClockedIn}) {
  if (mismatch is! Map) return null;
  final server = mismatch['serverClockedIn'];
  if (server is! bool || server == phoneClockedIn) return null;
  final r = mismatch['reason']?.toString().trim();
  // 22 Oct: a server code (server_clocked_in) is never shown — only a reason in words
  final why = (r == null || r.isEmpty || r == 'null' || RegExp(r'^[a-z0-9_]+$').hasMatch(r)) ? '' : ' ($r)';
  return server
      ? 'The server shows you clocked in$why — open Attendance to check'
      : 'The server shows you clocked out$why — open Attendance to check';
}

// ── runtime ──────────────────────────────────────────────────────────────────
class WfRecovery {
  WfRecovery._();
  static const String kUnsentSince = 'wf_rec_unsent_since', kNotified = 'wf_rec_notified_';
  static const int _notifBaseId = 7310;

  static int failures = 0;
  static DateTime? nextAllowedAt;
  static int? _lastCount;
  static bool? _lastValidated;
  static bool _listening = false;
  static final Random _rnd = Random();

  /// The current alerts (the Home banner reads this).
  static final ValueNotifier<List<RecoveryAlert>> alerts = ValueNotifier(const []);

  /// Hooks (replaced in tests). [pendingCount] null = recovery is off (tests / headless).
  @visibleForTesting
  static Future<int?> Function()? pendingCount;
  @visibleForTesting
  static Future<void> Function(String reason)? onValidated;
  /// false = no backoff, no counting, no alerts (the scheduler's own tests).
  static bool enabled = true;

  /// Starts listening for a validated network (once).
  static void start({required Future<int?> Function() count, required Future<void> Function(String) resume}) {
    pendingCount ??= count;
    onValidated ??= resume;
    if (_listening) return;
    _listening = true;
    _lastValidated = WfNetMonitor.view.value.facts.validated;
    WfNetMonitor.view.addListener(_onNet);
  }

  static void _onNet() {
    final v = WfNetMonitor.view.value.facts.validated;
    final was = _lastValidated;
    _lastValidated = v;
    if (v == true && was != true) {
      nextAllowedAt = null; // a validated network is a new chance: try at once
      final f = onValidated;
      if (f != null) unawaited(f('validated'));
    }
  }

  /// false = a 'periodic' run must wait for the backoff. Other reasons always run.
  static bool mayRun(String reason, DateTime now) =>
      !enabled || reason != 'periodic' || nextAllowedAt == null || !now.isBefore(nextAllowedAt!);

  /// After each scheduler run: count, back off or reset, alert when needed. Never deletes.
  static Future<void> afterRun() async {
    final count = pendingCount;
    if (!enabled || count == null) return;
    int? after;
    try { after = await count(); } catch (_) {}
    final now = DateTime.now();
    final o = runOutcome(_lastCount, after);
    if (after != null) _lastCount = after;
    if (o == RunOutcome.success) {
      failures = 0;
      nextAllowedAt = null;
    } else if (o == RunOutcome.failure) {
      failures++;
      nextAllowedAt = now.add(backoffDelay(failures, _rnd.nextDouble()));
      debugPrint('↻ [RECOVERY] $after unsent, try $failures, next in ${nextAllowedAt!.difference(now).inSeconds}s');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (o == RunOutcome.success) {
        await prefs.remove(kUnsentSince);
      } else if ((after ?? 0) > 0 && prefs.getInt(kUnsentSince) == null) {
        await prefs.setInt(kUnsentSince, now.millisecondsSinceEpoch);
      }
      final since = prefs.getInt(kUnsentSince);
      final clockedIn = prefs.getBool('isClockedIn') ?? false;
      bool? perm, gps;
      if (clockedIn) {
        try {
          final p = await geo.Geolocator.checkPermission();
          perm = p == geo.LocationPermission.always || p == geo.LocationPermission.whileInUse;
        } catch (_) {}
        try { gps = await geo.Geolocator.isLocationServiceEnabled(); } catch (_) {}
      }
      final list = recoveryAlerts(
        unsentSince: since == null ? null : DateTime.fromMillisecondsSinceEpoch(since),
        now: now,
        clockedIn: clockedIn,
        locationPermission: perm,
        gpsOn: gps,
      );
      alerts.value = list;
      final today = now.toIso8601String().substring(0, 10);
      for (final a in list) {
        final k = '$kNotified${a.name}';
        if (prefs.getString(k) == today) continue;
        await prefs.setString(k, today);
        await _notify(a);
      }
    } catch (_) {}
  }

  static Future<void> _notify(RecoveryAlert a) async {
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      // not initialised here: the plugin is a singleton already set up by Home (the selfie /
      // timer services); initialising again would replace their tap handlers.
      await plugin.show(
        _notifBaseId + a.index,
        a == RecoveryAlert.unsentLong ? 'Records waiting to send' : 'Tracking needs your attention',
        recoveryAlertText(a),
        const NotificationDetails(
          android: AndroidNotificationDetails('wf_recovery', 'Sync and tracking alerts',
              channelDescription: 'Only when something needs your action', importance: Importance.high, priority: Priority.high),
          iOS: DarwinNotificationDetails(),
        ),
      );
    } catch (_) {}
  }

  // Contract (15 Oct): heartbeat stateMismatch → a notice only (never a local clock-in/out).
  static const String kStateMismatch = 'wf_state_mismatch';
  static const int _mismatchNotifId = 7320;

  /// The current mismatch notice text (null = none). Home / Device health may listen.
  static final ValueNotifier<String?> stateMismatch = ValueNotifier(null);

  /// Called with each heartbeat reply. [mismatch] null/absent → the stored notice is cleared.
  static Future<void> applyStateMismatch(Object? mismatch, {required bool phoneClockedIn}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final text = stateMismatchNotice(mismatch, phoneClockedIn: phoneClockedIn);
      if (text == null) {
        stateMismatch.value = null;
        await prefs.remove(kStateMismatch);
        return;
      }
      debugPrint('⚠️ [STATE MISMATCH] phoneClockedIn=$phoneClockedIn server=$mismatch');
      final prev = prefs.getString(kStateMismatch);
      final m = Map<String, dynamic>.from(mismatch as Map);
      await prefs.setString(kStateMismatch, jsonEncode({
        ...m,
        'phoneClockedIn': phoneClockedIn,
        'message': text,
        'at': DateTime.now().toUtc().toIso8601String(),
      }));
      stateMismatch.value = text;
      // tell the user once per distinct notice (not on every heartbeat)
      String? prevText;
      try { prevText = prev == null ? null : (jsonDecode(prev) as Map)['message']?.toString(); } catch (_) {}
      if (prevText != text) {
        try {
          await FlutterLocalNotificationsPlugin().show(
            _mismatchNotifId, 'Check your attendance', text,
            const NotificationDetails(
              android: AndroidNotificationDetails('wf_recovery', 'Sync and tracking alerts',
                  channelDescription: 'Only when something needs your action', importance: Importance.high, priority: Priority.high),
              iOS: DarwinNotificationDetails(),
            ),
          );
        } catch (_) {}
      }
    } catch (_) {}
  }

  static void resetForTest() {
    failures = 0;
    nextAllowedAt = null;
    _lastCount = null;
    pendingCount = null;
    onValidated = null;
    alerts.value = const [];
    stateMismatch.value = null;
    if (_listening) WfNetMonitor.view.removeListener(_onNet);
    _listening = false;
  }
}
