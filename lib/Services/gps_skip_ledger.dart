// ═════════════════════════════════════════════════════════════════════════════
// gps_skip_ledger.dart — 21 Oct (owner, EMP-0006 19 Oct drive): every tracker tick that did NOT
// save a point says why.
//
// Each skipped / failed fix is printed (debugPrint) and counted here by reason. Once a window of
// [windowMs] has passed, the counts go to the server as ONE device event GPS_FIX_SKIPPED
// (/mobile/events, type matches ^[A-Z][A-Z0-9_]{1,40}$; all details inside `data`, no new
// top-level fields):
//   at / endedAt = the window, data = {counts: {reason: n}, worstAccuracyM?, seqs?: [...]}
// `seqs` lists point numbers the phone recorded but the server will never get (refused / set
// aside), so a gap in the server's seq numbers is explained.
//
// Pure state (JSON in prefs); WfDeviceEvents.noteGpsSkip stores it and queues the event.
// ═════════════════════════════════════════════════════════════════════════════

/// Why a tick saved no point (the words sent in data.counts).
class GpsSkip {
  GpsSkip._();
  static const String noFix = 'no_fix';                 // request failed / timed out, no usable last fix
  static const String locationOff = 'location_off';     // location services off
  static const String zeroFix = 'zero_fix';             // the phone answered 0,0
  static const String weakAccuracy = 'weak_accuracy';   // accuracy over the server's limit
  static const String jumpRejected = 'jump_rejected';   // 23 Oct: coarse ghost jump not confirmed by the next fix
  static const String weakSuppressed = 'weak_marker_not_due';   // no fix, weak marker already sent this heartbeat
  static const String staleFix = 'stale_fix';           // only an old / already-used fix was available
  static const String stationary = 'stationary_wait';   // standing still: waiting for the heartbeat (by design)
  static const String missingIdentity = 'missing_identity';   // employee / company not known on the phone
  static const String saveFailed = 'save_failed';       // the database refused the insert
  static const String refusedByServer = 'refused_by_server';  // recorded, not accepted (seq listed)
  static const String setAside = 'set_aside_bad_time';  // recorded, time outside the server window (seq listed)
}

class GpsSkipLedger {
  static const int windowMs = 5 * 60000;
  static const int maxSeqs = 50;

  int? startMs;
  final Map<String, int> counts;
  double? worstAccuracyM;
  final List<int> seqs;

  GpsSkipLedger({this.startMs, Map<String, int>? counts, this.worstAccuracyM, List<int>? seqs})
      : counts = counts ?? {},
        seqs = seqs ?? [];

  factory GpsSkipLedger.fromJson(Map m) => GpsSkipLedger(
        startMs: (m['startMs'] as num?)?.toInt(),
        counts: {
          for (final e in ((m['counts'] as Map?) ?? const {}).entries)
            if (e.value is num) '${e.key}': (e.value as num).toInt()
        },
        worstAccuracyM: (m['worstAccuracyM'] as num?)?.toDouble(),
        seqs: [for (final s in (m['seqs'] as List?) ?? const []) if (s is num) s.toInt()],
      );

  Map<String, dynamic> toJson() => {
        'startMs': startMs,
        'counts': counts,
        if (worstAccuracyM != null) 'worstAccuracyM': worstAccuracyM,
        if (seqs.isNotEmpty) 'seqs': seqs,
      };

  bool get isEmpty => counts.isEmpty;

  /// Counts one skip.
  void add(String reason, {required int nowMs, double? accuracyM, int? seq}) {
    startMs ??= nowMs;
    counts[reason] = (counts[reason] ?? 0) + 1;
    if (accuracyM != null && accuracyM > 0 && (worstAccuracyM == null || accuracyM > worstAccuracyM!)) {
      worstAccuracyM = accuracyM;
    }
    if (seq != null && seqs.length < maxSeqs && !seqs.contains(seq)) seqs.add(seq);
  }

  /// The window's summary when it is due (or [force]), and the ledger starts over; null otherwise.
  /// A window holding only by-design stationary waits sends nothing (not a failure).
  Map<String, dynamic>? takeDue({required int nowMs, bool force = false}) {
    final s = startMs;
    if (s == null || counts.isEmpty) return null;
    if (!force && nowMs - s < windowMs) return null;
    final onlyStill = counts.keys.every((k) => k == GpsSkip.stationary);
    final out = onlyStill
        ? null
        : <String, dynamic>{
            'at': DateTime.fromMillisecondsSinceEpoch(s, isUtc: true).toIso8601String(),
            'endedAt': DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true).toIso8601String(),
            'data': <String, dynamic>{
              'counts': Map<String, int>.from(counts),
              if (worstAccuracyM != null) 'worstAccuracyM': double.parse(worstAccuracyM!.toStringAsFixed(1)),
              if (seqs.isNotEmpty) 'seqs': List<int>.from(seqs),
            },
          };
    startMs = null;
    counts.clear();
    worstAccuracyM = null;
    seqs.clear();
    return out;
  }
}

/// Pure (21 Oct): when the next tracker tick starts — a steady cadence of [intervalS] measured
/// from the START of the last tick (a slow GPS answer no longer stretches 30 s into 42 s).
/// Never sooner than 1 s.
Duration nextTickDelay({required int intervalS, required int tickTookMs}) {
  final left = intervalS * 1000 - tickTookMs;
  return Duration(milliseconds: left < 1000 ? 1000 : left);
}

/// Pure (21 Oct): a last-known fix may stand in for a failed request only when it is newer than
/// the last saved point, at most [intervalS] old and within the accuracy limit.
bool lastKnownUsable({required int fixMs, required int nowMs, int? lastSavedFixMs, required int intervalS,
    required double accuracyM, required double maxAccuracyM}) {
  if (accuracyM <= 0 || accuracyM > maxAccuracyM) return false;
  if (nowMs - fixMs > intervalS * 1000) return false;
  if (lastSavedFixMs != null && fixMs <= lastSavedFixMs) return false;
  return true;
}
