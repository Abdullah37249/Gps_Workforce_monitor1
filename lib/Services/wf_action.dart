// ═════════════════════════════════════════════════════════════════════════════
// WfAction — the employee's last action, for error reports (monitoring rebuild APP-3a, 29 Oct;
// MOBILE_API §32, agreed with Work-Force)
//
// "<kind>:<key>" from a fixed vocabulary, never texts or coordinates:
//   open:<screen>    a §36 screen showed (WfPerfObserver)
//   back:<screen>    that screen was closed
//   tap:<screen>     a tap on that screen
//   submit:<feature> an action the employee finished (the usage keys they start themselves)
//   auto:<feature>   background work (the app not in front / a background engine)
// Pattern ^(tap|open|submit|pull_refresh|swipe|back|auto):[a-z][a-z0-9_.]{1,59}$, ≤ 64 characters.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

class WfAction {
  WfAction._();

  static final RegExp pattern = RegExp(r'^(tap|open|submit|pull_refresh|swipe|back|auto):[a-z][a-z0-9_.]{1,59}$');

  /// The usage keys an employee starts: their success is the last action ("submit:clock_in").
  /// Background keys (heartbeat, location_upload, config_load …) never replace the employee's action.
  static const Set<String> userFeatures = {
    'sign_in', 'sign_out', 'consent_accept', 'clock_in', 'clock_out', 'break_start', 'break_end',
    'selfie_capture', 'field_visit_submit', 'shop_pick', 'notifications_open', 'tk_mark', 'shop_add',
    'order_book', 'stock_receive', 'stock_delivery', 'leave_request', 'expense_submit', 'task_update',
    'crm_visit', 'hd_job_checkin', 'travel_start', 'travel_end', 'permission_request',
  };

  static String? _last;
  static String? Function() screenNow = () => null;
  static bool _started = false;

  /// The last action (null = none yet in this app run).
  static String? get last => _last;

  /// Pure: "<kind>:<key>" when it fits the pattern, else null.
  static String? make(String kind, String? key) {
    if (key == null) return null;
    final a = '$kind:$key';
    return a.length <= 64 && pattern.hasMatch(a) ? a : null;
  }

  static void note(String kind, String? key) {
    final a = make(kind, key);
    if (a != null) _last = a;
  }

  /// A usage key counted as a success: the employee's own actions only.
  static void feature(String key) {
    if (userFeatures.contains(key)) note('submit', key);
  }

  /// Pure: the action sent with a report — the employee's last one while the app is in front,
  /// otherwise "auto:<feature>" (background work).
  static String actionFor({required bool inFront, String? last, String? feature}) {
    if (inFront && last != null) return last;
    return make('auto', feature) ?? 'auto:background';
  }

  /// Counts taps (the screen in front) — called once from main after runApp.
  static void start() {
    if (_started) return;
    _started = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerUpEvent) note('tap', screenNow());
    });
  }

  @visibleForTesting
  static void reset() => _last = null;
}
