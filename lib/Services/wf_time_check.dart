// ═══════════════════════════════════════════════════════════════════════════
// wf_time_check.dart — v10.12 (P1 time check): the automatic-time / clock check.
//
// Facts (native, MainActivity "timeCheck"): autoTime, autoZone (null = could not be read),
// netDeltaMs / gnssDeltaMs (phone clock − the network / GNSS time clock, API 33+; missing = no
// sync yet). Offset: phone − Work-Force server time (heartbeat serverTime), with the round trip
// halved (rtt/2) so network delay is not blamed on the phone.
//
// Verdicts:
//   auto_time_off  — the setting was READ as off → block, offer Open settings;
//   ok             — allow;
//   clock_mismatch — the clock is off although the setting is on (not synced yet) → block,
//                    offer Retry / Open settings;
//   unverified     — offline or unreadable → the offline clocking policy (allow, warn); never
//                    says the setting is off.
// The verdict, messages, source, offset, event and wire mapping are pure functions (tested).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wf_dropped.dart';

import 'wf_api.dart';
import 'wf_consent.dart';

class TimeVerdict {
  TimeVerdict._();
  static const ok = 'ok';
  static const autoTimeOff = 'auto_time_off';
  static const clockMismatch = 'clock_mismatch';
  static const unverified = 'unverified';
}

class TimeSource {
  TimeSource._();
  static const network = 'network';
  static const gnss = 'gnss';
  static const manual = 'manual';
  static const unknown = 'unknown';
}

/// One time check. Field names follow the agreed shape.
class TimeCheck {
  final bool? autoTime;
  final bool? autoZone;
  final String timeSource;
  final int? lastSyncAgeMs;
  final int? offsetMs;   // phone − server (rtt-compensated); null = not measured
  final int? rttMs;
  final String verdict;
  final DateTime at;

  const TimeCheck({
    required this.autoTime,
    required this.autoZone,
    required this.timeSource,
    required this.lastSyncAgeMs,
    required this.offsetMs,
    required this.rttMs,
    required this.verdict,
    required this.at,
  });

  bool get blocks => verdict == TimeVerdict.autoTimeOff || verdict == TimeVerdict.clockMismatch;

  /// The agreed fields (local form; [WfTimeCheck.toWire] is the one wire mapping).
  Map<String, dynamic> toMap() => {
        'autoTime': autoTime,
        'autoZone': autoZone,
        'timeSource': timeSource,
        'lastSyncAgeMs': lastSyncAgeMs,
        'offsetMs': offsetMs,
        'rttMs': rttMs,
        'verdict': verdict,
        'at': at.toUtc().toIso8601String(),
      };

  static TimeCheck? fromMap(Map<String, dynamic>? m) {
    if (m == null || m['verdict'] is! String) return null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    return TimeCheck(
      autoTime: m['autoTime'] is bool ? m['autoTime'] as bool : null,
      autoZone: m['autoZone'] is bool ? m['autoZone'] as bool : null,
      timeSource: '${m['timeSource'] ?? TimeSource.unknown}',
      lastSyncAgeMs: i(m['lastSyncAgeMs']),
      offsetMs: i(m['offsetMs']),
      rttMs: i(m['rttMs']),
      verdict: m['verdict'] as String,
      at: DateTime.tryParse('${m['at']}') ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// What the employee sees for a verdict.
class TimeMessage {
  final String title;   // short status line
  final String? fix;    // what to do (null = nothing)
  final bool offerRetry;
  final bool offerSettings;
  const TimeMessage(this.title, this.fix, {this.offerRetry = false, this.offerSettings = false});
}

class WfTimeCheck {
  WfTimeCheck._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/auto_time_check');
  static const String kLast = 'wf_time_check_last';
  static const String kEvents = 'wf_time_check_events';
  static const String kSeq = 'wf_time_check_seq';
  static const int _eventCap = 100;

  /// Allowed clock difference (as before: 2 min).
  static const int toleranceMs = 2 * 60 * 1000;
  /// A time clock within this of the phone clock is the one that set it.
  static const int _sourceMatchMs = 2000;
  /// A round trip longer than this gives no usable offset (the reply is too stale).
  static const int maxRttMs = 30000;

  // ── Pure ──────────────────────────────────────────────────────────────────

  /// Where the phone's clock came from. Off → manual. On: the network / GNSS clock that agrees
  /// with the phone clock (network first); none known → unknown.
  static String timeSource({required bool? autoTime, int? netDeltaMs, int? gnssDeltaMs}) {
    if (autoTime == false) return TimeSource.manual;
    if (netDeltaMs != null && netDeltaMs.abs() <= _sourceMatchMs) return TimeSource.network;
    if (gnssDeltaMs != null && gnssDeltaMs.abs() <= _sourceMatchMs) return TimeSource.gnss;
    return TimeSource.unknown;
  }

  /// Phone − server, with the server's reading placed at the middle of the round trip.
  /// [sentAtMs] = the phone clock when the request left. null when the trip took too long.
  static int? offsetMs({required int sentAtMs, required int rttMs, required int serverMs}) {
    if (rttMs < 0 || rttMs > maxRttMs) return null;
    return sentAtMs + rttMs ~/ 2 - serverMs;
  }

  /// The verdict. Only a setting READ as off is auto_time_off; a clock that is off while the
  /// setting is on (or unknown) is clock_mismatch; no measurement is unverified.
  static String verdict({required bool? autoTime, int? offsetMs, int? rttMs}) {
    if (autoTime == false) return TimeVerdict.autoTimeOff;
    if (offsetMs == null) return TimeVerdict.unverified;
    final slack = (rttMs ?? 0) ~/ 2;   // the reading can be wrong by up to half the trip
    if (offsetMs.abs() > toleranceMs + slack) return TimeVerdict.clockMismatch;
    return TimeVerdict.ok;
  }

  /// Pure: the employee's message for [c].
  static TimeMessage message(TimeCheck c) {
    switch (c.verdict) {
      case TimeVerdict.autoTimeOff:
        return const TimeMessage('Manual time set', 'Turn on "Automatic date & time" in phone Settings.',
            offerSettings: true);
      case TimeVerdict.clockMismatch:
        final min = ((c.offsetMs ?? 0).abs() / 60000).round();
        final n = min < 1 ? 'less than 1 min' : '$min min';
        final by = c.timeSource == TimeSource.gnss
            ? ' It was last set by GPS.'
            : c.timeSource == TimeSource.network
                ? ' It was last set by the network.'
                : '';
        final lead = c.autoTime == true
            ? 'Your phone clock is $n off although automatic time is on — the phone hasn\'t synced yet.'
            : 'Your phone clock is $n off.';
        return TimeMessage('Clock is $n off', '$lead$by Tap Retry in a minute, or open Settings → Date & time.',
            offerRetry: true, offerSettings: true);
      case TimeVerdict.ok:
        final s = c.offsetMs == null ? '' : ' (±${(c.offsetMs!.abs() / 1000).round()} s)';
        return TimeMessage('Automatic$s', null);
      default:
        return const TimeMessage('Not verified — offline; the time will be checked later', null);
    }
  }

  /// Pure: the local event for a check that found a problem (null for ok / unverified).
  /// THE wire mapping for AUTO_TIME_OFF / CLOCK_MISMATCH: clientRef, type, at, seq, bootId, elapsedMs,
  /// source, data, timeEvidence, confidence.
  static Map<String, dynamic>? event(TimeCheck c, {required int seq, String? bootId, int? elapsedMs}) {
    final type = c.verdict == TimeVerdict.autoTimeOff
        ? 'AUTO_TIME_OFF'
        : c.verdict == TimeVerdict.clockMismatch
            ? 'CLOCK_MISMATCH'
            : null;
    if (type == null) return null;
    final started = c.at.toUtc().toIso8601String();
    // v10.12 (P1 send, Work-Force §9.4): canonical `at` / `data`; the same time fields also go in
    // timeEvidence.timeCheck. clientRef is the local id (the /events seed).
    final fields = toWire(c)..remove('checkedAt');
    return {
      'clientRef': 'tc|$type|${bootId ?? ''}|${elapsedMs ?? started}',
      'type': type,
      'at': started,
      'seq': seq,
      'bootId': bootId,
      'elapsedMs': elapsedMs,
      'source': 'poll',
      'data': fields,
      'timeEvidence': {'timeCheck': fields},
      // the setting was read / the offset was measured against the server
      'confidence': 'verified',
    };
  }

  /// Pure: THE wire mapping of the time fields (the server contract is not final — change only here).
  static Map<String, dynamic> toWire(TimeCheck c) => {
        'autoTime': c.autoTime ?? 'unknown',
        'autoZone': c.autoZone ?? 'unknown',
        'timeSource': c.timeSource,
        'lastSyncAgeMs': c.lastSyncAgeMs,
        'offsetMs': c.offsetMs,
        'rttMs': c.rttMs,
        'verdict': c.verdict,
        'checkedAt': c.at.toUtc().toIso8601String(),
      };

  /// Pure: the time fields for a punch's timeEvidence — the last check when it is at most
  /// 15 min older than [now], else null.
  static Map<String, dynamic>? evidenceFields(TimeCheck? c, DateTime now) {
    if (c == null) return null;
    if (now.difference(c.at).inMinutes.abs() > 15) return null;
    return toWire(c);
  }

  // ── Running a check ───────────────────────────────────────────────────────

  static Future<TimeCheck>? _running;

  /// Runs one check (shared by callers that ask at the same time), keeps it, records an event
  /// for a problem. [measure] = false skips the server (offline).
  static Future<TimeCheck> run({bool measure = true}) {
    final r = _running ??= _run(measure).whenComplete(() => _running = null);
    return r;
  }

  static Future<TimeCheck> _run(bool measure) async {
    Map<String, dynamic> facts = const {};
    try {
      facts = await _ch.invokeMapMethod<String, dynamic>('timeCheck') ?? const {};
    } catch (e) {
      debugPrint('⚠️ [TimeCheck] native facts not available: $e');
    }
    Map<String, dynamic>? clock;
    try { clock = await _ch.invokeMapMethod<String, dynamic>('clockEvidence'); } catch (_) {}
    final autoTime = facts['autoTime'] is bool ? facts['autoTime'] as bool : null;
    final autoZone = facts['autoZone'] is bool ? facts['autoZone'] as bool : null;
    int? n(Object? v) => v is num ? v.toInt() : null;

    int? off, rtt;
    if (measure) {
      try {
        final sw = Stopwatch()..start();
        final sent = DateTime.now().millisecondsSinceEpoch;
        final beat = await WfApi.heartbeat(force: true).timeout(const Duration(seconds: 12));
        sw.stop();
        final st = DateTime.tryParse('${beat?['serverTime'] ?? ''}');
        if (st != null) {
          rtt = sw.elapsedMilliseconds;
          off = offsetMs(sentAtMs: sent, rttMs: rtt, serverMs: st.millisecondsSinceEpoch);
        }
      } catch (e) {
        debugPrint('⚠️ [TimeCheck] server time not available: $e');
      }
    }
    final c = TimeCheck(
      autoTime: autoTime,
      autoZone: autoZone,
      timeSource: timeSource(autoTime: autoTime, netDeltaMs: n(facts['netDeltaMs']), gnssDeltaMs: n(facts['gnssDeltaMs'])),
      // Android has no public "last sync age"; kept in the shape, null until a source exists
      lastSyncAgeMs: null,
      offsetMs: off,
      rttMs: off == null ? null : rtt,
      verdict: verdict(autoTime: autoTime, offsetMs: off, rttMs: rtt),
      at: DateTime.now(),
    );
    debugPrint('⏱️ [TimeCheck] ${jsonEncode(c.toMap())}');
    await _keep(c, bootId: clock?['bootId']?.toString(), elapsedMs: n(clock?['elapsedMs'] ?? facts['elapsedMs']));
    return c;
  }

  static Future<void> _keep(TimeCheck c, {String? bootId, int? elapsedMs}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kLast, jsonEncode(c.toMap()));
      if (!WfConsent.allowed(prefs)) return;   // nothing recorded before consent
      final seq = (prefs.getInt(kSeq) ?? 0) + 1;
      final e = event(c, seq: seq, bootId: bootId, elapsedMs: elapsedMs);
      if (e == null) return;
      await prefs.setInt(kSeq, seq);
      List<dynamic> list;
      try { list = jsonDecode(prefs.getString(kEvents) ?? '[]') as List<dynamic>; } catch (_) { list = []; }
      list.add(e);
      await WfDropped.note('time_checks', WfDropped.over(list.length, _eventCap));   // Phase 1 (E6)
      while (list.length > _eventCap) {
        list.removeAt(0);
      }
      await prefs.setString(kEvents, jsonEncode(list));
    } catch (e) {
      debugPrint('⚠️ [TimeCheck] not kept: $e');
    }
  }

  /// The last check kept on the phone (null = none).
  static Future<TimeCheck?> last() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(kLast);
      return raw == null ? null : TimeCheck.fromMap(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return null;
    }
  }
}
