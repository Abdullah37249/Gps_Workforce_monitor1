import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../AppColors.dart';
import '../ui/app_ui.dart' show AppButton, AppButtonKind;
import '../ui/app_strings.dart';
import '../ui/app_feedback.dart';
import '../ui/owned_dialog.dart';

/// Result of one validation step.
enum CheckStatus { pass, skipped, warn, fail }   // 6 Nov: skipped = not checked (grey, not a fault)

class CheckOutcome {
  final CheckStatus status;
  final String detail;   // short line shown under the title ("±12 m", "Offline")
  final String? fix;     // what the employee must do (shown only when failed)
  /// Run 1 (A3): a button on a failed / warned row that takes the employee
  /// straight to the fix ("Select work site", "Open settings"). The checks
  /// run again when it returns.
  final String? actionLabel;
  final Future<void> Function()? onAction;
  const CheckOutcome.pass([this.detail = ''])
      : status = CheckStatus.pass, fix = null, actionLabel = null, onAction = null;
  /// 6 Nov: the check could not run (e.g. offline). Grey, never counted as a warning.
  const CheckOutcome.skipped(this.detail)
      : status = CheckStatus.skipped, fix = null, actionLabel = null, onAction = null;
  const CheckOutcome.warn(this.detail, {this.actionLabel, this.onAction})
      : status = CheckStatus.warn, fix = null;
  const CheckOutcome.fail(this.detail, this.fix, {this.actionLabel, this.onAction})
      : status = CheckStatus.fail;

  bool get hasAction => onAction != null && (actionLabel ?? '').isNotEmpty;
}

/// Run 1 (A3): opens a phone Settings page and waits until the employee comes
/// back to the app, so the re-check that follows sees the new setting. If the
/// app never leaves the foreground (nothing opened), it returns at once.
Future<void> openSettingsAndWaitForReturn(Future<void> Function() open,
    {Duration max = const Duration(minutes: 5)}) async {
  final back = Completer<void>();
  bool left = false;
  final listener = AppLifecycleListener(onStateChange: (st) {
    if (st == AppLifecycleState.paused || st == AppLifecycleState.hidden) left = true;
    if (st == AppLifecycleState.resumed && left && !back.isCompleted) back.complete();
  });
  try {
    await open();
    await Future.delayed(const Duration(milliseconds: 1500));
    if (left) await back.future.timeout(max, onTimeout: () {});
  } finally {
    listener.dispose();
  }
}

/// Run 1 (A3): the order rows are shown in. While checking, the natural order
/// (the list follows the running step). Once done, failed rows first, then
/// warnings, then passes — each group keeps its original order — so the
/// problem is at the top instead of below the fold.
List<int> precheckDisplayOrder(List<CheckStatus?> statuses, {required bool done}) {
  final idx = List<int>.generate(statuses.length, (i) => i);
  if (!done) return idx;
  int rank(CheckStatus? s) => s == CheckStatus.fail ? 0 : s == CheckStatus.warn ? 1 : 2;
  final sorted = List<int>.of(idx);
  // stable: List.sort is not guaranteed stable, so tie-break on the index
  sorted.sort((a, b) {
    final r = rank(statuses[a]).compareTo(rank(statuses[b]));
    return r != 0 ? r : a.compareTo(b);
  });
  return sorted;
}

/// One validation step. [run] must never throw for long — the dialog wraps
/// it in a timeout and turns an exception into a failed step.
class PreCheck {
  final String id;
  final String title;
  final IconData icon;
  final bool mandatory;                 // false → a fail becomes a warning
  final Duration timeout;
  final Future<CheckOutcome> Function() run;
  /// Run 1 (A3): when no failure/warning carries its own action, this one is offered.
  final String? actionLabel;
  final Future<void> Function()? onAction;
  /// v10.10: a live line shown while the step runs (e.g. the GPS countdown "Waiting for GPS · 24 s").
  final ValueListenable<String>? progress;
  const PreCheck({
    required this.id,
    required this.title,
    required this.icon,
    required this.run,
    this.mandatory = true,
    this.timeout = const Duration(seconds: 15),
    this.progress,
    this.actionLabel,
    this.onAction,
  });
}

/// Animated "Pre-Clock-In Validation" checklist.
/// Returns `true` only when every mandatory check passed (and, when there
/// are warnings, the employee tapped Continue after seeing them).
class PreClockInCheckDialog extends StatefulWidget {
  final List<PreCheck> checks;
  const PreClockInCheckDialog._(this.checks);

  static Future<bool> run(BuildContext context, List<PreCheck> checks) async {
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PreClockInCheckDialog._(checks),
    );
    return r ?? false;
  }

  @override
  State<PreClockInCheckDialog> createState() => _State();
}

enum _Row { pending, checking, pass, skipped, warn, fail }

class _State extends State<PreClockInCheckDialog> with SingleTickerProviderStateMixin {
  static Color get _bg => AppColors.cardBg;
  static Color get _border => AppColors.divider;
  static Color get _textPri => AppColors.textPrimary;
  static Color get _textSec => AppColors.textSecondary;
  static Color get _primary => AppColors.tealLight;
  static Color get _green => AppColors.success;
  static Color get _greenSoft => AppColors.successBg;
  static Color get _amber => AppColors.warning;
  static Color get _amberSoft => AppColors.warningBg;
  static Color get _red => AppColors.error;
  static Color get _redSoft => AppColors.errorBg;

  late final List<_Row> _rows;
  late final List<CheckOutcome?> _outcomes;
  bool _running = false;
  bool _done = false;
  bool _cancelled = false;
  int _generation = 0; // guards against a stale run finishing after Retry
  bool _actionBusy = false;
  final ScrollController _scroll = ScrollController();
  late final List<GlobalKey> _rowKeys;

  @override
  void initState() {
    super.initState();
    _rows = List.filled(widget.checks.length, _Row.pending);
    _outcomes = List.filled(widget.checks.length, null);
    _rowKeys = List.generate(widget.checks.length, (_) => GlobalKey());
    WidgetsBinding.instance.addPostFrameCallback((_) => _runAll());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool get _hasWarnings => _rows.any((r) => r == _Row.warn);

  /// Run 1 (A3): keep the running row on screen (items 9–14 were below the fold).
  void _reveal(int i) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _rowKeys[i].currentContext;
      if (!mounted || ctx == null) return;
      Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 200), curve: Curves.easeOut, alignment: 0.5);
    });
  }

  void _scrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  /// Runs a row's fix ("Select work site", "Open settings"), then checks again.
  Future<void> _runAction(Future<void> Function() action) async {
    if (_actionBusy || _running) return;
    _actionBusy = true;
    try {
      await action();
    } catch (e) {
      debugPrint('pre-check action: $e');
    } finally {
      _actionBusy = false;
    }
    if (mounted) await _runAll();
  }

  bool get _allOk => !_rows.any((r) => r == _Row.fail);
  int get _failCount => _rows.where((r) => r == _Row.fail).length;

  Future<void> _runAll() async {
    if (_running) return;
    _running = true;
    try {
      await _runChecks();
    } finally {
      // v10.6 (audit): the flag is cleared on EVERY exit (an early return — cancel, a newer run,
      // the dialog closing — left it set, so "Re-check" did nothing)
      _running = false;
    }
  }

  Future<void> _runChecks() async {
    _done = false;
    final int gen = ++_generation;
    setState(() {
      for (int i = 0; i < _rows.length; i++) { _rows[i] = _Row.pending; _outcomes[i] = null; }
    });

    for (int i = 0; i < widget.checks.length; i++) {
      if (!mounted || _cancelled || gen != _generation) return;
      final c = widget.checks[i];
      setState(() => _rows[i] = _Row.checking);
      _reveal(i);

      CheckOutcome o;
      try {
        o = await c.run().timeout(c.timeout,
            onTimeout: () => const CheckOutcome.fail('Timed out', 'Please try again'));
      } catch (e) {
        debugPrint('pre-check ${c.id}: $e');
        o = CheckOutcome.fail('Could not check', AppErrors.friendly(e));
      }
      if (!mounted || gen != _generation) return;

      // A non-mandatory failure is shown as a warning, never blocks.
      if (o.status == CheckStatus.fail && !c.mandatory) {
        o = CheckOutcome.warn(o.detail, actionLabel: o.actionLabel, onAction: o.onAction);
      }
      // the step's default fix button, when the outcome has none of its own
      if (o.status != CheckStatus.pass && !o.hasAction && c.onAction != null && (c.actionLabel ?? '').isNotEmpty) {
        o = o.status == CheckStatus.fail
            ? CheckOutcome.fail(o.detail, o.fix, actionLabel: c.actionLabel, onAction: c.onAction)
            : CheckOutcome.warn(o.detail, actionLabel: c.actionLabel, onAction: c.onAction);
      }
      setState(() {
        _outcomes[i] = o;
        _rows[i] = o.status == CheckStatus.pass ? _Row.pass
            : o.status == CheckStatus.skipped ? _Row.skipped
            : o.status == CheckStatus.warn ? _Row.warn : _Row.fail;
      });
      // Each check posts to its OWN table inside its own service
      // (Developer Options / Auto Time / Time Mismatch / Fake GPS / Time Zone).
      // No combined log here.
      // tiny pause so the employee can follow the list
      // (Run 1: 180 → 60 ms; 14 steps spent ~2.5 s just pausing)
      await Future.delayed(const Duration(milliseconds: 60));
    }

    if (!mounted || gen != _generation) return;
    setState(() { _done = true; _running = false; });
    if (!_allOk) AppFeedback.play(FeedbackKind.error);   // v10.10 (feel): clock-in blocked
    // Run 1 (A3): problems are sorted to the top — show them.
    if (!_allOk || _hasWarnings) _scrollToTop();

    // Run 1 (A3): with warnings it no longer jumps to the camera after ~1 s;
    // the employee reads them and taps Continue (or fixes them first).
    if (_allOk && !_hasWarnings) {
      await Future.delayed(const Duration(milliseconds: 550));
      // Phase 0 (17 Oct audit, "UI stuck"): close THIS dialog. The background-location prompt can
      // open on top ~3 s after Home; pop(true) closed that prompt instead (answering it), left
      // this checklist up with no buttons, and Clock In/Out stayed dead until the app was killed.
      if (mounted && gen == _generation) closeOwnRoute<bool>(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final int passed = _rows.where((r) => r == _Row.pass || r == _Row.skipped || r == _Row.warn).length;
    final int total = _rows.length;
    return PopScope(
      canPop: false,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Container(
          constraints: BoxConstraints(maxHeight: size.height * 0.82, maxWidth: 480),
          decoration: BoxDecoration(
            color: _bg,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: _border),
            boxShadow: [BoxShadow(color: AppColors.bannerEnd.withOpacity(0.18), blurRadius: 28, spreadRadius: -6, offset: const Offset(0, 12))],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(passed, total),
              Flexible(
                child: Builder(builder: (_) {
                  final order = precheckDisplayOrder(
                    [for (final o in _outcomes) o?.status],
                    done: _done,
                  );
                  // a Column (not a lazy ListView) so every row has a context
                  // for ensureVisible
                  return SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Column(
                      children: [
                        for (int k = 0; k < order.length; k++) ...[
                          if (k > 0) const SizedBox(height: 8),
                          KeyedSubtree(key: _rowKeys[order[k]], child: _tile(order[k])),
                        ],
                      ],
                    ),
                  );
                }),
              ),
              _footer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(int passed, int total) {
    final bool failed = _done && !_allOk;
    final Color tone = failed ? AppColors.error : AppColors.tealLight;
    final Color toneBg = failed ? AppColors.errorBg : AppColors.tealSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(color: toneBg, borderRadius: BorderRadius.circular(19)),
                child: Icon(failed ? Icons.gpp_bad_rounded : Icons.verified_user_rounded, color: tone, size: 28),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: toneBg, borderRadius: BorderRadius.circular(999)),
                child: Text('$passed / $total',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tone)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('Checking your device',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text(
            !_done ? 'Checking your device and session…'
                : _allOk && _hasWarnings ? 'Passed with ${_rows.where((r) => r == _Row.warn).length} warning(s) — shown at the top'
                : _allOk ? 'All checks passed'
                : '$_failCount check${_failCount == 1 ? '' : 's'} failed — fix and retry',
            style: TextStyle(fontSize: 13.5, height: 1.5, color: failed ? AppColors.error : AppColors.textSecondary),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: total == 0 ? 1 : passed / total),
              duration: const Duration(milliseconds: 300),
              builder: (_, v, __) => LinearProgressIndicator(
                value: v, minHeight: 6,
                backgroundColor: AppColors.neutralBg,
                valueColor: AlwaysStoppedAnimation<Color>(failed ? _red : _primary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(int i) {
    final c = widget.checks[i];
    final r = _rows[i];
    final o = _outcomes[i];
    Color fg; Color bg; Widget trailing; String label;
    switch (r) {
      case _Row.pending:
        fg = _textSec; bg = AppColors.surface;
        trailing = Icon(Icons.radio_button_unchecked_rounded, size: 18, color: AppColors.border);
        label = 'Waiting';
        break;
      case _Row.checking:
        fg = _primary; bg = AppColors.surface;
        trailing = SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: _primary));
        label = 'Checking…';
        break;
      case _Row.pass:
        fg = _green; bg = _greenSoft;
        trailing = Icon(Icons.check_circle_rounded, size: 20, color: _green);
        label = 'Passed';
        break;
      case _Row.skipped:
        fg = _textSec; bg = AppColors.surface;
        trailing = Icon(Icons.remove_circle_outline_rounded, size: 20, color: _textSec);
        label = 'Not checked';
        break;
      case _Row.warn:
        fg = _amber; bg = _amberSoft;
        trailing = Icon(Icons.warning_amber_rounded, size: 20, color: _amber);
        label = 'Warning';
        break;
      case _Row.fail:
        fg = _red; bg = _redSoft;
        trailing = Icon(Icons.cancel_rounded, size: 20, color: _red);
        label = 'Failed';
        break;
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: r == _Row.pending || r == _Row.checking ? AppColors.cardBg : bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: r == _Row.checking ? _primary.withOpacity(0.5) : AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: r == _Row.pending || r == _Row.checking ? AppColors.tealSurface : AppColors.cardBg.withOpacity(0.7),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(c.icon, size: 18, color: r == _Row.pending ? AppColors.tealLight : fg),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _textPri)),
                    if (r == _Row.checking && c.progress != null)
                      ValueListenableBuilder<String>(
                        valueListenable: c.progress!,
                        builder: (_, v, __) => Text(v.isEmpty ? label : v,
                            style: TextStyle(fontSize: 11.5, color: fg, fontWeight: FontWeight.w600)),
                      )
                    else
                    Text(
                      (o != null && o.detail.isNotEmpty) ? '$label · ${o.detail}' : label,
                      style: TextStyle(fontSize: 11.5, color: fg, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              trailing,
            ],
          ),
          if (r == _Row.fail && (o?.fix ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 44),
              child: Text('→ ${o!.fix}',
                  style: TextStyle(fontSize: 11.5, color: _red, height: 1.3)),
            ),
          if ((r == _Row.fail || r == _Row.warn) && _done && (o?.hasAction ?? false))
            Padding(
              padding: const EdgeInsets.only(top: 8, left: 44),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _actionBusy ? null : () => _runAction(o!.onAction!),
                  icon: Icon(Icons.arrow_forward_rounded, size: 16, color: fg),
                  label: Text(o!.actionLabel!,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: fg)),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    side: BorderSide(color: fg.withOpacity(0.5)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _footer() {
    if (!_done) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
        child: Row(
          children: [
            Expanded(
              child: Text('Please wait — this takes a few seconds.',
                  style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.textSecondary)),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 110,
              child: AppButton(
                label: 'Cancel',
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () { _cancelled = true; closeOwnRoute<bool>(context, false); },
              ),
            ),
          ],
        ),
      );
    }
    if (_allOk && _hasWarnings) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                kind: AppButtonKind.secondary,
                height: 48,
                onPressed: () => closeOwnRoute<bool>(context, false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AppButton(
                label: 'Continue',
                icon: Icons.arrow_forward_rounded,
                height: 48,
                onPressed: () => closeOwnRoute<bool>(context, true),
              ),
            ),
          ],
        ),
      );
    }
    if (_allOk) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Row(
          children: [
            Icon(Icons.check_circle_rounded, color: _green, size: 20),
            const SizedBox(width: 8),
            Text('Starting clock-in…', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: _green)),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
      child: Row(
        children: [
          Expanded(
            child: AppButton(
              label: 'Cancel',
              kind: AppButtonKind.secondary,
              height: 48,
              onPressed: () => closeOwnRoute<bool>(context, false),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AppButton(
              label: 'Re-check',
              icon: Icons.refresh_rounded,
              height: 48,
              onPressed: _runAll,
            ),
          ),
        ],
      ),
    );
  }
}