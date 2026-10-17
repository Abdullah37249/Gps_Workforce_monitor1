// ═══════════════════════════════════════════════════════════════════════════
// owned_dialog.dart — Phase 0 (17 Oct audit, "UI stuck"): a dialog is closed by its OWN route.
//
//   final d = OwnedDialog.show<void>(context, builder: (_) => …);   // shown at once
//   try { … } finally { d?.close(); }                                // closes exactly that one
//
//   closeOwnRoute(context, true);   // inside a dialog: close THIS dialog with a result
//
// Navigator.pop() closes whatever is on top — a dialog that opened later (the background-location
// prompt over the clock-in checklist) or a screen the task pushed ("phone not authorized" over
// "Connecting…") — and Get.back() only hides a visible toast. Both left loaders on screen that
// could not be dismissed, so the app had to be killed. close() removes this route wherever it is
// in the stack, and is safe to call twice or after the dialog was closed some other way.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

class OwnedDialog<T> {
  OwnedDialog._(this._nav, this.route) : result = _nav.push<T>(route);

  final NavigatorState _nav;
  final DialogRoute<T> route;

  /// Completes when the dialog closes (null when [close] gave no value).
  final Future<T?> result;

  bool get isOpen => route.isActive;

  /// Shows [builder] on the root navigator of [context] (the app's navigator when [context] is
  /// null or no longer mounted). Null only when there is no navigator at all.
  static OwnedDialog<T>? show<T>(BuildContext? context,
      {required WidgetBuilder builder, bool barrierDismissible = false, Color barrierColor = Colors.black54}) {
    final ctx = context != null && context.mounted ? context : null;
    NavigatorState? nav = ctx == null ? null : Navigator.maybeOf(ctx, rootNavigator: true);
    nav ??= Get.key.currentState;
    if (nav == null || !nav.mounted) return null;
    final themes = InheritedTheme.capture(from: ctx ?? nav.context, to: nav.context);
    return OwnedDialog<T>._(
      nav,
      DialogRoute<T>(
        context: ctx ?? nav.context,
        builder: builder,
        themes: themes,
        barrierDismissible: barrierDismissible,
        barrierColor: barrierColor,
      ),
    );
  }

  /// Closes exactly this dialog, wherever it is in the stack. Does nothing when it is closed.
  void close([T? value]) => closeRoute<T>(_nav, route, value);
}

/// Closes [route] on [nav] if it is still there: popped when it is on top (its exit animation
/// runs), removed from under whatever opened later otherwise.
void closeRoute<T>(NavigatorState nav, Route<T> route, [T? value]) {
  if (!nav.mounted || !route.isActive) return;
  if (route.isCurrent) {
    nav.pop<T>(value);
  } else {
    nav.removeRoute<T>(route, value);
  }
}

/// Inside a dialog or screen: closes the route [context] belongs to (never the one on top of it).
/// Returns false when [context] is not mounted or its route is already gone.
bool closeOwnRoute<T>(BuildContext context, [T? value]) {
  if (!context.mounted) return false;
  final route = ModalRoute.of(context);
  final nav = Navigator.maybeOf(context);
  if (route == null || nav == null || !route.isActive) return false;
  if (route.isCurrent) {
    nav.pop<T>(value);
  } else {
    nav.removeRoute(route, value);
  }
  return true;
}

/// Pops the top route of the app's navigator, like Get.back() — but a visible toast never
/// swallows it (Get.back() only hides the toast when one is showing, so the tap was lost).
void popTop<T>([T? result]) {
  final nav = Get.key.currentState;
  if (nav != null && nav.mounted && nav.canPop()) nav.pop<T>(result);
}
