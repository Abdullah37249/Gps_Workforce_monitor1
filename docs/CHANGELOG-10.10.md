# GPS WorkForce app 10.10 — 8.6.0 (build 78)

Base: 10.9 (8.5.9+77) + the owner's UI redesign. Server: Work-Force dev server (`workforce.metaxperts.net`).
Tested on DCODE DS-BD3 (Android 14), Samsung A15 and A17 (Android 16) and the Android 16 emulator;
every server-side result was checked by the Work-Force session.

## Attendance and payroll (most important)
- **One clock-out per clock-in.** Manual, automatic, native and restored clock-outs can no longer send a
  second one (9 double clock-outs had reached the dev server).
- **No invented records.** No more `UNKWN_` / `FAST_` ids or made-up 1-hour shifts; the native overtime
  clock-out names its clock-in (source of orphan clock-outs).
- **A clock-in is never stored twice.** Any error after saving keeps the same record and clientRef; a
  clientRef is never made before the employee id is known; events always carry a stable seed.
- **"Clock-In Successful" only after the record is saved** (offline clock-in).
- **Fresh GPS only** for clock-in, clock-out and the geofence check: a fix ≤ 10 s old, up to 30 s with a
  countdown, never the last-known position.
- **Automatic clock-outs reach the server at once** (shift end, location off, overtime end …), from the
  background service, without the app being opened. The alarms also work with the app closed
  (Android 8+ background start rules; Android 14+ short-service fallback).
- **Breaks:** a break running at clock-out ends 1 ms before it and is sent first; every break flag is
  cleared (tracking no longer runs after the shift); a short break ends by itself when its time is up;
  one break at a time; ending a break away from its start is flagged (BREAK_END_AWAY), not blocked.
- **Selfie taken but not uploaded:** sent with `selfieTaken: true` and uploaded later (photo kept
  encrypted until then).

## Offline and sync
- One retry rule (MOBILE_API §3.2): 408 / 429 / 5xx / network and 401 / 423 / 426 keep a record; other
  4xx are final. The sign-out queue survives a 401. A refused native event no longer blocks the queue.
- Location points are filed under the session they were recorded in, uploaded by one process at a
  time, and their seq is never reused after an upgrade (DB v26).
- Accepted online clock-ins are marked verified (the sync dialog no longer shows them "Pending").
- Native events (power off/on, location off/on, airplane mode) and the power-off record are sent by the
  background service; POWER_OFF carries the real shutdown time.
- New events: LOCATION_OFF / LOCATION_ON, AIRPLANE {on, phase, episodeId}, POWER_ON, BREAK_END_AWAY.
  State events (developer options, battery mode, auto time, time zone) are sent only when they change.
- DEVICE_INFO now sends the phone model and Android version; crash reports name the screen.
- Attendance sync every 2 min (was 5).

## Security and Android 12+
- No cleartext HTTP; boot / time receivers no longer exported; a dead exported receiver removed.
- Permissions removed: contacts, phone state/numbers, storage (kept ≤ Android 12L), high-rate sensors.
- Update / call / e-mail / map buttons work on Android 11+ (`<queries>`).
- Release builds write no logs; the Play Integrity token is never logged.
- Tracking restarts by itself after a reboot and after an app update.
- Clock-in checklist warns about approximate location, notifications off and "Alarms & reminders" off.
- Android 8–9: "Your phone is too old for reliable tracking".
- iOS: location / camera / photo / microphone / Face ID texts and background modes.

## Battery and performance
- Native GPS every 15 s (was every 1 s on two providers); background check every 10 s (was 2 s).
- Home timer card: only the clock text ticks (the whole card rebuilt and wrote to disk every second);
  slower internal timers; no use of a closed screen after waiting.
- Selfie reminders: no duplicate bursts; foreground check every 30 s (was 3 s); overtime cap fetched
  every 5 min (was 1); start-up no longer waits on the network; chat stops polling in the background;
  memory leaks fixed.

## Screens
- **Clock-out progress screen:** stopping tracking → saving → sending → confirming → nothing tracking.
- **Sync details** per stream (waiting, refused, oldest, last problem, "Everything is on the server").
- **Offline bar** and "Offline" on the sync pill; **"On break"** on the home card.
- **Keep the app running** guide for Xiaomi, Oppo, Vivo, Infinix and Samsung (English + Urdu).
- Fixed: clock-out stuck on an empty dimmed screen (sync dialog layout); bottom bar fits all tabs;
  "Done · shift over" instead of "100% shift gone"; company code screen explains "not the tenant ID";
  dead Mic / Search / Volume buttons removed; "Before you start" no longer shows on every start.

## Clean-up
- 25 unused assets (−2.4 MB), unused packages, dead code and file names with spaces removed; `uuid`
  declared; imports fixed; Android version taken from pubspec (phones reported "build 50" before).

## Not in 10.10 (planned)
- 10.11: punch evidence chain, device tests, My month / day / shift / record, place pick, early-out
  reasons, overtime caps, health report, logs / wipe, liveness, times stored in UTC (M7).
- Parked: TimeKeeper module, Firebase `functions/` (OTP e-mail).

## For the release
- After 10.10 is in the Play Store, raise `mobile.minimum_build` to 78 so phones on build 50/60 update.
- Confirm the release keystore (certificate SHA-256 `c50fa05a…`) is the one Play Store expects.
- Rotate the keystore passwords that were committed to GitHub before 10.10.
