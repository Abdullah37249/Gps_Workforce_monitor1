import 'dart:async';

import 'package:flutter/material.dart';

/// Result of one validation step.
enum CheckStatus { pass, warn, fail }

class CheckOutcome {
  final CheckStatus status;
  final String detail;   // short line shown under the title ("±12 m", "Offline")
  final String? fix;     // what the employee must do (shown only when failed)
  const CheckOutcome.pass([this.detail = '']) : status = CheckStatus.pass, fix = null;
  const CheckOutcome.warn(this.detail)        : status = CheckStatus.warn, fix = null;
  const CheckOutcome.fail(this.detail, this.fix) : status = CheckStatus.fail;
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
  const PreCheck({
    required this.id,
    required this.title,
    required this.icon,
    required this.run,
    this.mandatory = true,
    this.timeout = const Duration(seconds: 15),
  });
}

/// Animated "Pre-Clock-In Validation" checklist.
/// Returns `true` only when every mandatory check passed.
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

enum _Row { pending, checking, pass, warn, fail }

class _State extends State<PreClockInCheckDialog> with SingleTickerProviderStateMixin {
  static const _bg      = Color(0xFFFFFFFF);
  static const _border  = Color(0xFFE7E5D9);
  static const _textPri = Color(0xFF1F2937);
  static const _textSec = Color(0xFF475569);
  static const _primary = Color(0xFF0F766E);
  static const _green   = Color(0xFF15803D);
  static const _greenSoft = Color(0xFFDCFCE7);
  static const _amber   = Color(0xFFB45309);
  static const _amberSoft = Color(0xFFFEF3C7);
  static const _red     = Color(0xFFB91C1C);
  static const _redSoft = Color(0xFFFEE2E2);

  late final List<_Row> _rows;
  late final List<CheckOutcome?> _outcomes;
  bool _running = false;
  bool _done = false;
  bool _cancelled = false;
  int _generation = 0; // guards against a stale run finishing after Retry

  @override
  void initState() {
    super.initState();
    _rows = List.filled(widget.checks.length, _Row.pending);
    _outcomes = List.filled(widget.checks.length, null);
    WidgetsBinding.instance.addPostFrameCallback((_) => _runAll());
  }

  bool get _allOk => !_rows.any((r) => r == _Row.fail);
  int get _failCount => _rows.where((r) => r == _Row.fail).length;

  Future<void> _runAll() async {
    if (_running) return;
    _running = true;
    _done = false;
    final int gen = ++_generation;
    setState(() {
      for (int i = 0; i < _rows.length; i++) { _rows[i] = _Row.pending; _outcomes[i] = null; }
    });

    for (int i = 0; i < widget.checks.length; i++) {
      if (!mounted || _cancelled || gen != _generation) return;
      final c = widget.checks[i];
      setState(() => _rows[i] = _Row.checking);

      CheckOutcome o;
      try {
        o = await c.run().timeout(c.timeout,
            onTimeout: () => const CheckOutcome.fail('Timed out', 'Please try again'));
      } catch (e) {
        o = CheckOutcome.fail('Error', e.toString());
      }
      if (!mounted || gen != _generation) return;

      // A non-mandatory failure is shown as a warning, never blocks.
      if (o.status == CheckStatus.fail && !c.mandatory) {
        o = CheckOutcome.warn(o.detail);
      }
      setState(() {
        _outcomes[i] = o;
        _rows[i] = o.status == CheckStatus.pass ? _Row.pass
            : o.status == CheckStatus.warn ? _Row.warn : _Row.fail;
      });
      // Each check posts to its OWN table inside its own service
      // (Developer Options / Auto Time / Time Mismatch / Fake GPS / Time Zone).
      // No combined log here.
      // tiny pause so the employee can follow the list
      await Future.delayed(const Duration(milliseconds: 180));
    }

    if (!mounted || gen != _generation) return;
    setState(() { _done = true; _running = false; });

    if (_allOk) {
      await Future.delayed(const Duration(milliseconds: 550));
      if (mounted && gen == _generation) Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final int passed = _rows.where((r) => r == _Row.pass || r == _Row.warn).length;
    final int total = _rows.length;
    return PopScope(
      canPop: false,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Container(
          constraints: BoxConstraints(maxHeight: size.height * 0.82, maxWidth: 480),
          decoration: BoxDecoration(
            color: _bg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _border),
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 24, offset: const Offset(0, 8))],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(passed, total),
              const Divider(height: 1, color: _border),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  itemCount: widget.checks.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (_, i) => _tile(i),
                ),
              ),
              const Divider(height: 1, color: _border),
              _footer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(int passed, int total) {
    final bool failed = _done && !_allOk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 16, 10),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                    color: (failed ? _red : _primary).withOpacity(0.10), shape: BoxShape.circle),
                child: Icon(failed ? Icons.gpp_bad_rounded : Icons.verified_user_rounded,
                    color: failed ? _red : _primary, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Pre-Clock-In Validation',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _textPri)),
                    Text(
                      !_done ? 'Checking your device and session…'
                          : _allOk ? 'All checks passed'
                          : '$_failCount check${_failCount == 1 ? '' : 's'} failed — fix and retry',
                      style: TextStyle(fontSize: 11.5, color: failed ? _red : _textSec),
                    ),
                  ],
                ),
              ),
              Text('$passed / $total',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _textSec)),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: total == 0 ? 1 : passed / total),
              duration: const Duration(milliseconds: 300),
              builder: (_, v, __) => LinearProgressIndicator(
                value: v, minHeight: 6,
                backgroundColor: const Color(0xFFE2E8F0),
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
        fg = _textSec; bg = const Color(0xFFF8FAFC);
        trailing = const Icon(Icons.radio_button_unchecked_rounded, size: 18, color: Color(0xFFCBD5E1));
        label = 'Waiting';
        break;
      case _Row.checking:
        fg = _primary; bg = const Color(0xFFF0FDFA);
        trailing = const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: _primary));
        label = 'Checking…';
        break;
      case _Row.pass:
        fg = _green; bg = _greenSoft;
        trailing = const Icon(Icons.check_circle_rounded, size: 20, color: _green);
        label = 'Passed';
        break;
      case _Row.warn:
        fg = _amber; bg = _amberSoft;
        trailing = const Icon(Icons.warning_amber_rounded, size: 20, color: _amber);
        label = 'Warning';
        break;
      case _Row.fail:
        fg = _red; bg = _redSoft;
        trailing = const Icon(Icons.cancel_rounded, size: 20, color: _red);
        label = 'Failed';
        break;
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: r == _Row.checking ? _primary.withOpacity(0.5) : _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(c.icon, size: 18, color: fg),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _textPri)),
                    Text(
                      (o != null && o.detail.isNotEmpty) ? '$label · ${o.detail}' : label,
                      style: TextStyle(fontSize: 11, color: fg, fontWeight: FontWeight.w600),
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
              padding: const EdgeInsets.only(top: 6, left: 28),
              child: Text('→ ${o!.fix}',
                  style: const TextStyle(fontSize: 11.5, color: _red, height: 1.3)),
            ),
        ],
      ),
    );
  }

  Widget _footer() {
    if (!_done) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
        child: Row(
          children: [
            const Expanded(
              child: Text('Please wait — this takes a few seconds.',
                  style: TextStyle(fontSize: 11.5, color: _textSec)),
            ),
            TextButton(
              onPressed: () { _cancelled = true; Navigator.of(context).pop(false); },
              child: const Text('Cancel', style: TextStyle(color: _textSec, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      );
    }
    if (_allOk) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Row(
          children: [
            Icon(Icons.check_circle_rounded, color: _green, size: 18),
            SizedBox(width: 8),
            Text('Starting clock-in…', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _green)),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Row(
        children: [
          Expanded(
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel', style: TextStyle(color: _textSec, fontWeight: FontWeight.w700)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: ElevatedButton.icon(
              onPressed: _runAll,
              style: ElevatedButton.styleFrom(
                backgroundColor: _primary, foregroundColor: Colors.white, elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Re-check', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }
}