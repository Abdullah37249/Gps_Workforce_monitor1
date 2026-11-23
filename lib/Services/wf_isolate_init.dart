// owner (19 Oct, MASVS storage + network): the first call of EVERY Dart entry point — main(), the
// FCM background handler, the shift service (startCallback) and the headless engines
// (nativeEventsEntry / nativeClockOutEntry). Each runs in its own isolate, and both settings below
// are per isolate: set in main() only, the background isolates logged to logcat and talked to the
// server without the certificate pin.
import 'package:flutter/foundation.dart';

import 'wf_error_reporter.dart';
import 'wf_tls.dart';
import 'wf_prefs_guard.dart';

void wfIsolateInit() {
  // no log output in release builds (logcat is readable by other tools on the phone)
  if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
  // our server only over the pinned roots (wf_tls.dart)
  WfTls.install();
  // build 97: a reload never brings back an older value this isolate has just written
  WfPrefsGuard.install();
  // owner (19 Oct, errors): uncaught errors of every isolate are reported (sanitized, queued
  // encrypted when offline); the main isolate's Crashlytics hooks are added later (main.dart)
  WfErrorReporter.installIsolateHooks();
}
