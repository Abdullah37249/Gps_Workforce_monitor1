// ═════════════════════════════════════════════════════════════════════════════
// requestOnce — one permission request at a time (28 Oct, prod ERR-USM7SE)
//
// permission_handler allows a single request in flight; a double tap on Allow or a resume callback
// asking again while the system dialog is open threw PlatformException("A request for permissions is
// already running"). Every request in the app goes through here: the same permission joins the
// running request, another one waits for it; the "already running" error reads the status instead.
// ═════════════════════════════════════════════════════════════════════════════
import 'package:flutter/services.dart';
import 'wf_usage.dart';
import 'package:permission_handler/permission_handler.dart';

extension WfPermissionRequest on Permission {
  static Future<void> _last = Future.value();
  static final Map<int, Future<PermissionStatus>> _running = {};

  Future<PermissionStatus> requestOnce() {
    final running = _running[value];
    if (running != null) return running;
    final before = _last;
    final f = () async {
      try { await before; } catch (_) {}
      try {
        final s = await request();
        WfUsage.note('permission_request', outcome: s.isGranted || s.isLimited ? 'ok' : 'cancel');   // Phase D
        return s;
      } on PlatformException catch (e) {
        if (!'${e.message}'.contains('already running')) {
          WfUsage.note('permission_request', outcome: 'fail');
          rethrow;
        }
        return status;
      }
    }();
    _running[value] = f;
    _last = f.then((_) {}, onError: (_) {});
    return f.whenComplete(() => _running.remove(value));
  }
}
