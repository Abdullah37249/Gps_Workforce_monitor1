# iPhone app — parked (owner, 28 Oct)

The iPhone app is submitted to the App Store and parked: no iOS builds or iOS work until the owner
says. This file collects what the next iPhone build needs. Add to it whenever Android gets
something the iPhone should have too.

## Already on branch `ios-port`, not in the submitted build
The exact commit of the submitted build is not recorded here (`c874c48` was the last noted
build point). Everything after it is on `ios-port` (newest `d0830aa`) and goes out with the next
iPhone build:

- `9d75862` prod monitor: database lock wait, one permission request at a time, 520–530 retry
- `2115ac5` Update Now opens the App Store (426 storeUrl)
- `e4604fd`, `401bf52`, `01e6a51` success signals (usage, §35) and the feature field on /errors
- `7853203` /config.update banner until requiredBy (§11)
- `01e6a51` approval wait screen re-checks; clock-in refusal words; queued SHOP_NOT_IN_YOUR_LIST
- `1c2482c` open order lines offline (Android 48a83b5)
- `a0e1f19` tracker 21 Oct fixes (Android ac2cefb)
- `d0830aa` forced update from the App Store (Android 881fc38's equivalent)

## Ported on 30 Oct (owner unparked the iPhone build)
Every Android commit after `53b204f` up to `1a14534` is on `ios-port` (cherry-picked with `-x`),
except the five Android version bumps (`13b51f6`, `c49e9e5`, `bee8f3e`, `0d2bf74`, `fa3a201`). Conflicts
kept the iPhone's own parts: App Store update (`WfStoreUpdate`), the Android-only compatibility
channel, the iPhone tracker's `_recordPosition` (now with the one-fix-once check and `lastKnown`), and
the iPhone auto-time wording in `withServerText`. 1,475 tests pass. Built and installed on the
iPhone 12 as 8.7.3 (86) with `--build-name/--build-number` (pubspec.yaml left as the owner has it).

## iPhone test, 30 Oct (iPhone 12, iOS 27, METAX1 EMP-0011)
Screens, offline clock-out (sent on reconnect), No GPS signal popup offline, Larger text: passed.
Fixed in app (`f3769ba`, `2cc11fe`): "Always" wording, iOS version on the not-authorized screen,
"No connection" offline, sync-ring percent at Larger text.
Waiting on the server: /setup texts ("All the time", battery "Unrestricted" check) and timeline
"Reported by Android" are Android words on iPhones — asked Work-Force Dev; needed before App Store.

## Before the next iPhone build
- Raise the version name (e.g. 8.6.0 → 8.7.0): the App Store forced-update check compares the
  version name only.
- Test on an iPhone against dev (Work-Force's test list), after Android passes.
- Perf measurement (build 83, MOBILE_API §36): iOS main-thread hang = "frozen", same as Android.

## Ported 31 Oct into the iPhone 8.7.4 (87) archive (`dfa5e1e`, from Android `5dc9a04`)
- **Notifications turned off on the iPhone (ERR-6R4ALM, build 80, INDUG1):** iOS refuses a local
  notification (UNErrorDomain 2003). The home screen's "Location was turned off" and shift-end
  notifications ran BEFORE the automatic clock-out, so a refusal stopped the clock-out. Fixed in
  `timer_card.dart` and `interval_selfie_service.dart` (try/catch, the in-app banner still shows).
- Crash reports name the gesture handler / recognizer / context in release builds (ISS-0003).

## Android 8.7.5 (88), 4 Nov — ported into the 8.7.5 (88) archive (3ca1579; owner asked 4 Nov)
- **"Clocked in" shown after a real clock-out (MSFAB1 EMP-0007, prod 4 Nov; owner approved F1–F3):**
  - Port commit `927a572` from `fix/audit-10.10`: `lib/Services/wf_clock_state.dart`, the restore check in `AttendanceViewModel._restoreClockState`, `WfNativeClockOut.endedClockInCleared`, the home card's `_reconcileClockState`, and `test/clock_state_1104_test.dart`.
  - On iOS, check which code writes `isClockedIn=false` / `has_critical_event_pending`: WfShiftTracker, not the Android LocationMonitorService.

## iPhone 8.7.7 (90), 10 Nov (owner asked: iPhone to match Android build 90)
- Ported `5ec3bcb` (half day), `3beee44` (Phone time; pubspec kept 8.6.0+80), `f59171f` (sync time limits, stale line). The geolocator_android patch is Android-only.
- 1,526 tests pass. App Store IPA `~/Downloads/GPS-Workforce-AppStore/GPS-Workforce-8.7.7-90.ipa`; archive in Xcode Organizer (`GPS-Workforce-8.7.7-90`). Dev copy installed on iPhone 12 (was 8.7.3 (86)); not yet phone-tested.
