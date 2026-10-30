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

## To port from Android (not on `ios-port` yet)
Android commits after `53b204f` on `fix/audit-10.10` (port with `git format-patch` / `git am -3`;
the owner's uncommitted `pubspec.yaml` change in this worktree must stay untouched):
- `663ca65` is already on iOS as `2115ac5` (skip it)
- `94e47ec` (28 Oct parity gaps): last usage keys, CRM 403 rule,
  PERSON_INACTIVE wording, CONSENT_VERSION_CHANGED, Retry-After / pacing, /errors batch split,
  deductExcess chip, heartbeat charging + accuracy
- `a77cc30`: clock-in checks note, TIMEZONE_NOT_ALLOWED message + settings button, UPDATE_APP reminder prompt
- `bb01572`: update reminder once a day, 'update before {date}', termination labels
- `2f3313f`: mustPickPlace before the camera, maintenance notice, support contacts on Help
- build 83 perf (§36, Android commit after `13b51f6`): `wf_perf.dart` is Dart-only except the
  cold start (Android `processAgeMs`); on iOS the cold start falls back to the time from main()
- monitoring rebuild (29 Oct, Android `b921173`): network category, report context (`wf_action.dart`),
  line-free fingerprints, /perf capped counts
- SIM change removed (owner, 29 Oct, Android `44284bd`): drop SIM_CHANGED and `simReady` from
  `wf_device_events.dart` (the iPhone never read the SIM; the shared Dart rules still name it)
- Infinix audit fixes (29 Oct, Android `5b345a9`, `9f4baee`, `7ed932f`, `de3a705`, build 85): event chain
  keeps links on a lost answer / busy lock, timeline shows the day for earlier items, offline leads /
  contacts / tickets as "waiting to be sent", Sync status pill wraps
- D-173 (29 Oct, Android after `0d2bf74`): unknown `mock` is null, never false (shared Dart
  `_fixFor` / `_withKeptFix`); `signatureOk` / `installer` are Android-only — the iPhone leaves
  them out (null) until App Attest
- 12-hour times (owner, 30 Oct; server 1.24, Android `c8e4719`): `AppDateFmt` "09:05 AM" /
  "30 Oct 2026, 09:05 AM", `AppDateFmt.clock` for server "HH:MM" texts — shared Dart, ports as is
- event chain lease renewal (30 Oct, Android after `c8e4719`): wait 90 s, renew every 20 s
- one display format (owner, 30 Oct; server 1.24.1, Android `1bd87e3`): "01 Oct 2026", money "Rs. 1,000,000"
  (decimals only for a fraction) — shared Dart, ports as is
- heartbeat 500 retried once (30 Oct, Android after `1bd87e3`, `WfApi.retryStatus`) — shared Dart
- offline test fixes (30 Oct, Android `e069651`): hub 'Today' date, kept open session 'no clock-out', 'No location' for 0,0,
  offline pill while syncing, one-line worked time, early leave in hours — shared Dart
- offline follow-ups + prod APP-001 (30 Oct, Android `7161fb4`): No GPS signal popups, 'Airplane mode on' label,
  per-screen 'Last updated', SyncController put back after sign-out, error screen names — shared Dart
- GPS waits + points (30 Oct, Android `6bd9884`, `7f82a0c`, `3d6a1b3`): clock-in GPS 90 s offline, clock-out 10 s;
  one fix saved once; per-point `offline` (DB v30, §8.2) — shared Dart

## Before the next iPhone build
- Raise the version name (e.g. 8.6.0 → 8.7.0): the App Store forced-update check compares the
  version name only.
- Test on an iPhone against dev (Work-Force's test list), after Android passes.
- Perf measurement (build 83, MOBILE_API §36): iOS main-thread hang = "frozen", same as Android.
