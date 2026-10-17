// ═══════════════════════════════════════════════════════════════════════════
// online_gate.dart — v10.12 (P1 feedback): ONE place for the online-only gate and for the
// "please wait" feedback of actions that talk to Work-Force.
//
//   if (!await OnlineGate.require(context)) return;        // online-only action, offline → popup
//   final r = await WfWait.run(context, () => api(), what: WfWait.saving);   // blocking popup
//
// Rules (owner, 2026-10-10):
//   • Online-only actions: offline → popup with [OnlineGate.message]; the action does not run.
//     Offline-capable actions (queued by clientRef) never call the gate.
//   • Quick actions: inline spinner on the button (AppButton(loading: …)) — no popup.
//   • Server lookups / submits that block the person: [WfWait.run] — a popup at once with a
//     connecting animation and what is happening; after ~2 s the text says what it waits for.
//   • Long tasks: [WfProgressCard]. Clock-in / clock-out keep their own blocking dialog.
//   • Background / silent calls: nothing here.
//   • Duplicate taps: [WfBusyGuard] — set before the first await or dialog.
//
// The connection check sits behind [OnlineGate.check] only, so it can be switched to the
// richer network monitor (wf_network.dart) later without touching any screen.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../AppColors.dart';
import 'app_busy.dart';
import 'app_ui.dart';
import 'owned_dialog.dart';

class OnlineGate {
  OnlineGate._();

  static const String title = 'You are offline';
  static const String message =
      'This feature is only available in online mode. Please connect to the internet to continue.';

  /// The ONE connection check. Swap the body for the wf_network.dart monitor later.
  /// Tests may replace it.
  static Future<bool> Function() check = _connectivity;

  static Future<bool> _connectivity() async {
    try {
      return isOnline(await Connectivity().checkConnectivity());
    } catch (_) {
      return true; // unknown → let the request try; it reports its own error
    }
  }

  /// Pure: does this connectivity answer mean "has a network"?
  static bool isOnline(List<ConnectivityResult> r) =>
      r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);

  /// true = go on. false = offline: the popup was shown, the caller must stop.
  static Future<bool> require([BuildContext? context]) async {
    if (await check()) return true;
    final ctx = context != null && context.mounted ? context : Get.context;
    if (ctx == null || !ctx.mounted) return false;
    await showDialog<void>(
      context: ctx,
      builder: (d) => AppDialog(
        icon: Icons.wifi_off_rounded,
        tone: ChipTone.warning,
        title: title,
        message: message,
        actions: [AppButton(label: 'OK', onPressed: () => Navigator.of(d).pop())],
      ),
    );
    return false;
  }

  /// Busy guard + gate in one step, for an online-only submit:
  ///   if (!await OnlineGate.begin(context, _busy, (v) => setState(() => _busy = v))) return;
  /// Already busy → false (duplicate tap). Otherwise sets busy BEFORE the first await; offline →
  /// popup, busy cleared, false. true = busy is set, the caller clears it in its `finally`.
  static Future<bool> begin(BuildContext context, bool busy, void Function(bool busy) setBusy) async {
    if (busy) return false;
    setBusy(true);
    if (await require(context)) return true;
    if (context.mounted) setBusy(false);
    return false;
  }
}

/// Duplicate-tap guard: `if (!_guard.enter()) return; try { … } finally { _guard.exit(); }`
class WfBusyGuard {
  bool _busy = false;
  bool get busy => _busy;
  bool enter() {
    if (_busy) return false;
    _busy = true;
    return true;
  }

  void exit() => _busy = false;
}

/// What a blocking wait says: [now] at once, [later] after [WfWait.slowAfter].
class WfWaitText {
  final String now;
  final String later;
  const WfWaitText(this.now, this.later);
}

class WfWait {
  WfWait._();

  static const Duration slowAfter = Duration(seconds: 2);

  static const WfWaitText connecting =
      WfWaitText('Connecting to Work-Force…', 'Waiting for Work-Force to answer…');
  static const WfWaitText fetching =
      WfWaitText('Fetching…', 'Waiting for Work-Force to send the data…');
  static const WfWaitText saving =
      WfWaitText('Saving…', 'Waiting for Work-Force to confirm it is saved…');
  static const WfWaitText sending =
      WfWaitText('Sending…', 'Waiting for Work-Force to confirm it was received…');
  static const WfWaitText downloading =
      WfWaitText('Downloading…', 'Waiting for the file from Work-Force…');

  /// Pure: the text shown after [elapsed].
  static String textAt(WfWaitText t, Duration elapsed) => elapsed >= slowAfter ? t.later : t.now;

  /// Shows a blocking popup at once, runs [task], closes the popup, returns the result
  /// (errors are rethrown to the caller, after the popup is closed).
  ///
  /// Phase 0 (17 Oct audit, "UI stuck"): the popup is closed by its OWN route. The task may push
  /// a screen on top of it (sign-in on a phone not yet approved opens "phone not authorized"),
  /// and Navigator.pop() then closed that screen and left "Connecting…" up for ever.
  static Future<T> run<T>(BuildContext context, Future<T> Function() task,
      {WfWaitText what = connecting}) async {
    final d = OwnedDialog.show<void>(context,
        builder: (_) => PopScope(canPop: false, child: _WaitDialog(what: what)));
    try {
      return await task();
    } finally {
      d?.close();
    }
  }
}

class _WaitDialog extends StatefulWidget {
  final WfWaitText what;
  const _WaitDialog({required this.what});
  @override
  State<_WaitDialog> createState() => _WaitDialogState();
}

class _WaitDialogState extends State<_WaitDialog> {
  Timer? _t;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _t = Timer(WfWait.slowAfter, () { if (mounted) setState(() => _slow = true); });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.cardBg,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 40),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: AppColors.divider)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
        child: Row(children: [
          AppBusyMarker(child: SizedBox(width: 28, height: 28,
              child: CircularProgressIndicator(strokeWidth: 3, color: AppColors.tealLight))),
          const SizedBox(width: 16),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: Text(_slow ? widget.what.later : widget.what.now,
                    key: ValueKey(_slow),
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Progress card for long tasks (uploads, many records): title, step text, bar.
/// [value] null = indeterminate.
class WfProgressCard extends StatelessWidget {
  final String title;
  final String step;
  final double? value;
  const WfProgressCard({super.key, required this.title, required this.step, this.value});
  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        const SizedBox(height: 6),
        Text(step, style: AppUi.caption),
        const SizedBox(height: 10),
        AppBusyMarker(child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: value, minHeight: 6, color: AppColors.tealLight,
              backgroundColor: AppColors.divider),
        )),
      ]),
    );
  }
}
