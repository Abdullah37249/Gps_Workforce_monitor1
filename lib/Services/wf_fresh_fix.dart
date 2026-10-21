// ═══════════════════════════════════════════════════════════════════════════
// wf_fresh_fix.dart — v10.10 (audit S1): the GPS position a punch is judged on.
//
//   • Only a FRESH fix counts: taken at most 10 s before it is used.
//   • Up to 30 s: listens to new fixes and also asks again every 3 s (indoors Android holds
//     back a still phone's updates; asking again gets one through).
//   • Never a last-known, cached or 0,0 position. No fresh fix in time → null (the caller
//     refuses the punch with "No GPS fix" / sends an offline clock-in without a location).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'wf_location_settings.dart';
import 'package:geolocator/geolocator.dart';

class WfFreshFix {
  WfFreshFix._();

  static const Duration maxAge = Duration(seconds: 10);
  static const Duration maxWait = Duration(seconds: 30);
  static const Duration askEvery = Duration(seconds: 3);

  static Position? _last;

  /// True when [p] is a real position taken at most [maxAge] before [now].
  @visibleForTesting
  static bool isFresh(Position p, DateTime now) {
    if (p.latitude == 0 && p.longitude == 0) return false;
    return now.difference(p.timestamp).abs() <= maxAge;
  }

  /// The fix the pre-clock-in check just took, if it is still fresh — so the punch right after
  /// the check does not wait for GPS a second time.
  static Position? recent() {
    final p = _last;
    return (p != null && isFresh(p, DateTime.now())) ? p : null;
  }

  /// 21 Oct (iPhone 12, Airplane mode): how long the fix the pre-clock-in / pre-clock-out check
  /// took stays good for the punch itself. The selfie and the Continue tap come after the check,
  /// so the 10 s [maxAge] had passed by the time the record was built; offline indoors iOS gave no
  /// second fix within 15 s, and the punch was saved at 0,0 although the check had a fix.
  static const Duration punchMaxAge = Duration(minutes: 5);

  /// True when [p] (a fix this app took itself) is real and at most [punchMaxAge] old.
  @visibleForTesting
  static bool isUsableForPunch(Position p, DateTime now) {
    if (p.latitude == 0 && p.longitude == 0) return false;
    final age = now.difference(p.timestamp);
    return !age.isNegative ? age <= punchMaxAge : age.abs() <= maxAge;
  }

  /// The fix the check took (fresh or up to [punchMaxAge] old) — never the phone's last-known
  /// position. Null → no position (the existing "no location" rule applies).
  static Position? checkFix() {
    final p = _last;
    return (p != null && isUsableForPunch(p, DateTime.now())) ? p : null;
  }

  /// The position for a punch: a fresh fix if one comes within [wait], else [checkFix].
  static Future<Position?> forPunch({Duration wait = maxWait}) async =>
      (await get(wait: wait)) ?? checkFix();

  @visibleForTesting
  static set lastForTest(Position? p) => _last = p;

  /// Waits for a fresh fix. [secondsLeft] counts down once a second for the screen.
  static Future<Position?> get({Duration wait = maxWait, ValueNotifier<int>? secondsLeft}) async {
    final ready = recent();
    if (ready != null) return ready;
    // Run 2 retest (F68): with location off every request opened Google's "turn on location"
    // prompt — one clock-in attempt stacked 14 of them. Location off = no fix, nothing asked.
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
    } catch (_) {}

    final done = Completer<Position?>();
    void offer(Position p) {
      if (!done.isCompleted && isFresh(p, DateTime.now())) {
        _last = p;
        done.complete(p);
      }
    }

    // device audit 20 Oct: no Wi-Fi → LocationManager (no Google settings prompt every 3 s)
    final streamSettings = await WfLocationSettings.get();
    final askSettings = await WfLocationSettings.get(timeLimit: askEvery);
    StreamSubscription<Position>? sub;
    try {
      sub = Geolocator.getPositionStream(
        locationSettings: streamSettings,
      ).listen(offer, onError: (_) {});
    } catch (_) {}

    Future<void> ask() async {
      try {
        offer(await Geolocator.getCurrentPosition(
          locationSettings: askSettings,
        ));
      } catch (_) {}
    }

    unawaited(ask());
    final asker = Timer.periodic(askEvery, (_) => unawaited(ask()));
    var left = wait.inSeconds;
    secondsLeft?.value = left;
    final ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      left = left > 0 ? left - 1 : 0;
      secondsLeft?.value = left;
    });
    final deadline = Timer(wait, () {
      if (!done.isCompleted) done.complete(null);
    });

    try {
      return await done.future;
    } finally {
      asker.cancel();
      ticker.cancel();
      deadline.cancel();
      await sub?.cancel();
    }
  }
}
