// ═══════════════════════════════════════════════════════════════════════════
// clock_out_progress.dart — v10.10 (audit W5): the clock-out shows each step live.
//
//   Stopping location tracking → Saving your clock-out → Sending to the server →
//   Confirming with the server → Nothing is still tracking
//
// Offline it ends with "Saved on this phone — it will be sent by itself", never a spinner
// that just disappears. One dialog, opened and closed only by its own controller.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../ui/owned_dialog.dart';

enum ClockOutStep { stopTracking, save, send, confirm, finalCheck }

enum _StepState { waiting, running, done, skipped, failed }

class ClockOutProgress {
  ClockOutProgress._();

  /// Phase 0 (17 Oct audit, "UI stuck"): held from the moment it is shown and closed by its own
  /// route. Before, close() popped the TOP route of the dialog's context (the refusal dialog
  /// opened on top of it), and a close() before the first frame did nothing — either way
  /// "Clocking out" stayed on screen and could not be dismissed.
  OwnedDialog<void>? _dialog;
  final ValueNotifier<Map<ClockOutStep, _StepState>> _states = ValueNotifier({
    for (final s in ClockOutStep.values) s: _StepState.waiting,
  });
  final ValueNotifier<String?> _result = ValueNotifier(null);
  final ValueNotifier<bool> _ok = ValueNotifier(true);

  static const Map<ClockOutStep, String> _labels = {
    ClockOutStep.stopTracking: 'Stopping location tracking',
    ClockOutStep.save: 'Saving your clock-out',
    ClockOutStep.send: 'Sending to the server',
    ClockOutStep.confirm: 'Confirming with the server',
    ClockOutStep.finalCheck: 'Checking nothing is still tracking',
  };

  /// Opens the dialog; the returned controller drives it.
  static ClockOutProgress show(BuildContext context) {
    final p = ClockOutProgress._();
    p._dialog = OwnedDialog.show<void>(context,
        builder: (_) => PopScope(canPop: false, child: _ClockOutProgressDialog(p)));
    return p;
  }

  void _set(ClockOutStep s, _StepState v) => _states.value = {..._states.value, s: v};
  void start(ClockOutStep s) => _set(s, _StepState.running);
  void done(ClockOutStep s) => _set(s, _StepState.done);
  void skip(ClockOutStep s) => _set(s, _StepState.skipped);
  void fail(ClockOutStep s) => _set(s, _StepState.failed);

  /// Shows the closing line, then closes after [hold].
  Future<void> finish(String message, {bool ok = true, Duration hold = const Duration(milliseconds: 1600)}) async {
    _ok.value = ok;
    _result.value = message;
    await Future.delayed(hold);
    close();
  }

  void close() {
    _dialog?.close();
    _dialog = null;
  }
}

class _ClockOutProgressDialog extends StatelessWidget {
  const _ClockOutProgressDialog(this.p);
  final ClockOutProgress p;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Clocking out', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            ValueListenableBuilder<Map<ClockOutStep, _StepState>>(
              valueListenable: p._states,
              builder: (_, states, __) => Column(
                children: [for (final s in ClockOutStep.values) _row(ClockOutProgress._labels[s]!, states[s]!)],
              ),
            ),
            ValueListenableBuilder<String?>(
              valueListenable: p._result,
              builder: (_, msg, __) => msg == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(msg,
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: p._ok.value ? AppColors.success : AppColors.warning)),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, _StepState s) {
    final Widget icon;
    switch (s) {
      case _StepState.waiting:
        icon = Icon(Icons.radio_button_unchecked_rounded, size: 18, color: AppColors.divider);
        break;
      case _StepState.running:
        icon = const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2));
        break;
      case _StepState.done:
        icon = Icon(Icons.check_circle_rounded, size: 18, color: AppColors.success);
        break;
      case _StepState.skipped:
        icon = Icon(Icons.schedule_rounded, size: 18, color: AppColors.warning);
        break;
      case _StepState.failed:
        icon = Icon(Icons.error_rounded, size: 18, color: AppColors.error);
        break;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        icon,
        const SizedBox(width: 10),
        Expanded(child: Text(label, style: TextStyle(fontSize: 13.5, color: s == _StepState.waiting ? AppColors.textSecondary : null))),
      ]),
    );
  }
}
