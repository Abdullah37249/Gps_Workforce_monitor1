# Two apps from one codebase: prod and dev (owner, 17 Oct)

| Flavour | App ID | Name on the phone | Icon | Server | Where it goes |
|---|---|---|---|---|---|
| **prod** | `com.metaxperts.GPS_Workforce_Monitor` | GPS WorkForce Monitor | new logo (pin on map) | `gps.metaxperts.net` | Play Store |
| **dev** | `com.metaxperts.GPS_Workforce_Monitor.dev` | WorkForce DEV | light orange with a "DEV" band | `workforce.metaxperts.net` | internal APK only |

Both can be installed on the same phone. The server comes from the flavour (`lib/Services/wf_server.dart`).
There is no `--dart-define` to remember. A build without the dev flavour always uses production.

## Build commands (the team)

```
# Play Store (production)
flutter build appbundle --release --flavor prod

# Internal testing (development server)
flutter build apk --release --flavor dev
```

Running from Android Studio / `flutter run` also needs a flavour: `flutter run --flavor dev`.

**Before the FIRST store build:** the owner confirms in the Play Console that the live listing uses
`com.metaxperts.GPS_Workforce_Monitor`. A published app's ID can't change.

## Firebase (push notifications)

- `src/prod/google-services.json`: the existing project `gps-workforce-monitor-2d20d` (store app).
- `src/dev/google-services.json`: project `gps-workforce-dev` (added 19 Oct). The dev server sends push with that project's service-account key.
  project for the package `com.metaxperts.GPS_Workforce_Monitor.dev` and gives the team its file,
  which goes here. Until then dev builds work, but they get no push messages (the Google services
  step is skipped). The dev server needs that project's service account too.

## Safety checks

- `checkProdServer` (android/app/build.gradle) runs before every prod build. It fails the build
  if production would talk to `workforce.metaxperts.net`.
- `test/flavor_server_1017_test.dart` checks the same in the unit tests.
- A phone whose app moves to another server (for example, a dev-built phone updated to the store
  build) clears the old server's data on its first start and sends nothing to the new server.
  The employee then signs in again (`lib/Services/wf_server_switch.dart`).
- The server's "Mobile API address" setting can only point at the app's own server.

## Versions

The source is at `8.6.0+78`. The first production build is the next one the team makes with the
flavours (versionCode 79 or higher). Set that as the minimum build on the production server.

## Logo (owner, 19 Oct)

- **prod** uses the new GPS WorkForce Monitor logo everywhere: the launcher icon (symbol only:
  text is unreadable at icon size), the sign-in tile (`assets/images/applogo.png`) and the start-up
  splash.
- **Play Store listing files:** `android/app/play-store/icon-512.png` (512 × 512 app icon, upload
  in Main store listing → App icon) and `logo-full.png` (the full logo with the name, for the
  feature graphic or website).
- **dev** keeps its own orange "DEV" icon, sign-in tile and splash (`src/dev/res`,
  `assets/images/applogo_dev.png`).
