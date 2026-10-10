// ═══════════════════════════════════════════════════════════════════════════
// unsaved_guard.dart — v10.10 (test run 1, G3): Back on a form with typed data asks first.
//
//   UnsavedGuard(
//     isDirty: () => _name.text.trim().isNotEmpty || _photos.isNotEmpty,
//     child: BannerScaffold(...),
//   )
//
// System Back, the banner back button (Navigator.maybePop) and the predictive back gesture all
// ask "Discard what you typed?" (Keep editing / Discard) while [isDirty] is true. A save that ends
// with Navigator.pop(context, …) is not held back (Navigator.pop does not ask PopScope).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';

import 'app_ui.dart';

class UnsavedGuard extends StatefulWidget {
  final bool Function() isDirty;
  final Widget child;
  final String title;
  final String message;
  const UnsavedGuard({
    super.key,
    required this.isDirty,
    required this.child,
    this.title = 'Discard what you typed?',
    this.message = 'You have not saved this form. If you leave now, what you typed is lost.',
  });

  /// Pure: has any text field changed from where it started? (trimmed; null = empty)
  static bool changed(Map<String, String?> start, Map<String, String?> now) {
    for (final k in {...start.keys, ...now.keys}) {
      if ((start[k] ?? '').trim() != (now[k] ?? '').trim()) return true;
    }
    return false;
  }

  /// Asks "Discard?"; true = leave. The dialog cannot be closed by a tap outside it (a second
  /// tap of a double tap must not answer for the user).
  static Future<bool> confirmDiscard(BuildContext context, {String? title, String? message}) async {
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text(title ?? 'Discard what you typed?'),
        content: Text(message ?? 'You have not saved this form. If you leave now, what you typed is lost.', style: AppUi.caption),
        actions: [
          Row(children: [
            Expanded(child: AppButton(label: 'Keep editing', kind: AppButtonKind.secondary, height: 46, onPressed: () => Navigator.pop(c, false))),
            const SizedBox(width: 10),
            Expanded(child: AppButton(label: 'Discard', kind: AppButtonKind.danger, height: 46, onPressed: () => Navigator.pop(c, true))),
          ]),
        ],
      ),
    );
    return r == true;
  }

  @override
  State<UnsavedGuard> createState() => _UnsavedGuardState();
}

class _UnsavedGuardState extends State<UnsavedGuard> {
  bool _asking = false;
  bool _leaving = false;

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      // Always held here and decided at the moment of Back: [isDirty] reads the fields as they
      // are now (canPop would only know the state of the last rebuild).
      canPop: _leaving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _asking) return;
        if (widget.isDirty()) {
          _asking = true;
          final go = await UnsavedGuard.confirmDiscard(context, title: widget.title, message: widget.message);
          _asking = false;
          if (!go || !context.mounted) return;
        }
        setState(() => _leaving = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) Navigator.of(context).pop();
        });
      },
      child: widget.child,
    );
  }
}
