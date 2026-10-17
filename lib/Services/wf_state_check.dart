// ═══════════════════════════════════════════════════════════════════════════
// wf_state_check.dart — v10.10 (audit week 2, MOBILE_API §9.2): permission and setting changes.
//
// The native side (WfNative.checkPermissionStates) compares the current state with the last one
// recorded and queues, only on a change:
//   PERMISSION { name: location | background_location | camera | notifications | exact_alarm, granted }
//   NOTIFICATIONS_OFF { off } · EXACT_ALARM_OFF { off } (PRECISE_LOCATION_OFF: not sent since 17 Oct — LOCATION_ACCURACY)
// It runs from here (app back on screen, each config refresh) and from the background sender
// (WfEventSendWorker), so a change is caught with the app closed too. One store of "last
// recorded" values is shared by all three, so a change is never recorded twice. Consent-gated.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/services.dart';

class WfStateCheck {
  WfStateCheck._();

  static const MethodChannel _ch = MethodChannel('com.metaxperts.GPS_Workforce_Monitor/auto_time_check');
  static DateTime? _last;

  /// Checks now (at most every 20 s). Returns the current states, or null when not available.
  static Future<Map<String, bool>?> run() async {
    final now = DateTime.now();
    if (_last != null && now.difference(_last!) < const Duration(seconds: 20)) return null;
    _last = now;
    try {
      final m = await _ch.invokeMapMethod<String, dynamic>('checkPermissionStates');
      return m?.map((k, v) => MapEntry(k, v == true));
    } catch (_) {
      return null;   // headless engine / test: the background sender checks instead
    }
  }
}
