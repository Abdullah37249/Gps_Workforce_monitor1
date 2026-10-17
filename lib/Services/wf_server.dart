// The ONE place the app's server address lives (owner, 17 Oct: dev / prod split).
//
// The address comes from the Android flavour the app was BUILT with — never typed anywhere else:
//   store (production):   flutter build appbundle --flavor prod   → gps.metaxperts.net
//   internal (dev):       flutter build apk --flavor dev          → workforce.metaxperts.net
// Anything but "dev" (and no flavour at all) is production, so a forgotten flag can never ship the
// development address. A prod build that resolves to the dev host fails the build
// (android/app/build.gradle, checkProdServer) and test/flavor_server_1017_test.dart.
//
// The server's "Mobile API address" (/config.network.apiUrl) can only point at this same host
// (apiBase in wf_pacing.dart); after 5 minutes of network errors the app falls back to it anyway.
import 'package:flutter/services.dart' show appFlavor;

class WfServer {
  static const String prodHost = 'gps.metaxperts.net';
  static const String devHost = 'workforce.metaxperts.net';

  /// Pure: the server of a build flavour — "dev" → dev, anything else (or none) → production.
  static String hostFor(String? flavor) => flavor == 'dev' ? devHost : prodHost;

  /// Host name of our server (also used for the "is the internet working" checks).
  static const String host = appFlavor == 'dev' ? devHost : prodHost;

  /// Mobile API base built into this build: https://<host>/api/v1/mobile
  static const String mobile = 'https://$host/api/v1/mobile';

  /// True when this build talks to the development server.
  static const bool isDevelopment = host == devHost;
}
