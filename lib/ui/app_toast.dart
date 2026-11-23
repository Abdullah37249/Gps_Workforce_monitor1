// ═══════════════════════════════════════════════════════════════════════════
// app_toast.dart — ONE message style for the whole app ("Glass toast").
//
// A dark-teal glass card floating above the bottom bar: coloured status tile
// (success ✓ / error ! / warning ⚠ / info i), bold title, softer message, slides
// up smoothly, swipe to dismiss.
//
//   AppToast.show(message, title: ..., tone: ToastTone.success)
//   AppToast.getSnackbar(title, message, backgroundColor: ...)   ← drop-in for
//       Get.snackbar(...): same parameters; the old colour only picks the tone.
//
// Presentation only — callers decide when and what to show.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'app_feedback.dart';

enum ToastTone { success, error, warning, info }

class AppToast {
  AppToast._();

  static const Color _glass = Color(0xF20B2A24); // deep teal, slightly see-through
  static const Color _border = Color(0x338FE3C6);

  static Color _accent(ToastTone t) {
    switch (t) {
      case ToastTone.success:
        return const Color(0xFF3DDC97);
      case ToastTone.error:
        return const Color(0xFFFF6B6B);
      case ToastTone.warning:
        return const Color(0xFFFFB547);
      case ToastTone.info:
        return const Color(0xFF8FE3C6);
    }
  }

  static IconData _icon(ToastTone t) {
    switch (t) {
      case ToastTone.success:
        return Icons.check_rounded;
      case ToastTone.error:
        return Icons.priority_high_rounded;
      case ToastTone.warning:
        return Icons.warning_amber_rounded;
      case ToastTone.info:
        return Icons.info_outline_rounded;
    }
  }

  /// Tone from the colour a call site used to pass (red → error, amber/orange →
  /// warning, green/teal → success), falling back to words in the text.
  static ToastTone toneFrom({Color? color, String text = ''}) {
    if (color != null && color.a > 0) {
      final hsv = HSVColor.fromColor(color);
      if (hsv.saturation > 0.25 && hsv.value > 0.2) {
        final h = hsv.hue;
        if (h < 18 || h >= 330) return ToastTone.error;
        if (h < 50) return ToastTone.warning;
        if (h >= 80 && h < 200) return ToastTone.success;
      }
    }
    final s = text.toLowerCase();
    if (RegExp(r'\b(error|failed|fail|denied|invalid|unable|cannot|can.t|could not|not allowed|unreachable|rejected)\b').hasMatch(s)) {
      return ToastTone.error;
    }
    if (RegExp(r'\b(warning|offline|no internet|required|please|expired|late|outside)\b').hasMatch(s)) {
      return ToastTone.warning;
    }
    if (RegExp(r'\b(success|successfully|saved|done|synced|sent|approved|updated|welcome|enabled|completed)\b').hasMatch(s)) {
      return ToastTone.success;
    }
    return ToastTone.info;
  }

  /// Pure (E2E 21 Nov): how long a toast of tone [t] stays when the caller gives no time.
  static Duration defaultDuration(ToastTone t) =>
      (t == ToastTone.error || t == ToastTone.warning) ? const Duration(seconds: 5) : const Duration(seconds: 3);

  /// Show a message in the app style.
  static void show(
    String message, {
    String? title,
    ToastTone? tone,
    Duration? duration,
    bool showProgress = false,
  }) {
    final t = tone ?? toneFrom(text: '${title ?? ''} $message');
    // E2E 21 Nov: a 3-s error / warning was gone before it could be read — those stay 5 s by default
    final shown = duration ?? defaultDuration(t);
    final accent = _accent(t);
    // v10.10 (feel): the matching vibration / soft sound (Settings → Vibration, Sounds)
    switch (t) {
      case ToastTone.success: AppFeedback.play(FeedbackKind.success); break;
      case ToastTone.warning: AppFeedback.play(FeedbackKind.warning); break;
      case ToastTone.error: AppFeedback.play(FeedbackKind.error); break;
      case ToastTone.info: break;
    }
    final hasTitle = title != null && title.trim().isNotEmpty;

    // Build 94 (prod 31 Oct–14 Nov: 226 crashes, 196 on Android 8–11): closing a snackbar that is
    // still animating in throws "Null check operator" inside GetX during clock-in. A toast must
    // never break its caller (clock-in); a failed close just lets the new one queue behind it.
    closeCurrent();
    guard(() => _quiet(Get.showSnackbar(GetSnackBar(
      snackbarStatus: (st) => status = st,
      snackPosition: SnackPosition.BOTTOM,
      snackStyle: SnackStyle.FLOATING,
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 96), // floats above the bottom bar
      padding: const EdgeInsets.fromLTRB(12, 12, 16, 12),
      borderRadius: 20,
      backgroundColor: _glass,
      barBlur: 14,
      borderColor: _border,
      borderWidth: 1,
      boxShadows: [
        BoxShadow(color: Colors.black.withValues(alpha: 0.28), blurRadius: 24, spreadRadius: -6, offset: const Offset(0, 12)),
      ],
      duration: shown,
      isDismissible: true,
      dismissDirection: DismissDirection.horizontal,
      animationDuration: const Duration(milliseconds: 420),
      forwardAnimationCurve: Curves.easeOutCubic,
      reverseAnimationCurve: Curves.easeInCubic,
      showProgressIndicator: showProgress,
      progressIndicatorBackgroundColor: Colors.white.withValues(alpha: 0.12),
      progressIndicatorValueColor: AlwaysStoppedAnimation<Color>(accent),
      shouldIconPulse: false,
      icon: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: accent.withValues(alpha: 0.45)),
          ),
          child: Icon(_icon(t), size: 19, color: accent),
        ),
      ),
      titleText: hasTitle
          ? Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800, letterSpacing: -0.1)),
            )
          : null,
      messageText: Padding(
        padding: EdgeInsets.only(left: 8, top: hasTitle ? 2 : 0),
        child: Text(message,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: hasTitle ? Colors.white.withValues(alpha: 0.78) : Colors.white,
              fontSize: 13,
              height: 1.35,
              fontWeight: hasTitle ? FontWeight.w500 : FontWeight.w600,
            )),
      ),
    ))));
  }

  /// Build 94b (prod 17 Nov: all 6 build-94 clock-ins still crashed). GetX closes a snackbar
  /// ASYNCHRONOUSLY: the "Null check operator" (AnimationController.stop on a disposed controller)
  /// comes back through the returned Future, so a try/catch around the call never saw it. A snackbar
  /// is closed only while its animation is alive (opening / open), and every GetX snackbar Future
  /// has its error swallowed.
  static SnackbarStatus? status;

  static bool closable(SnackbarStatus? s) => s == SnackbarStatus.OPENING || s == SnackbarStatus.OPEN;

  static void closeCurrent({Future<void> Function()? closer, bool? open}) {
    guard(() {
      if (!(open ?? Get.isSnackbarOpen) || !closable(status)) return;
      _quiet((closer ?? Get.closeCurrentSnackbar)());
    });
  }

  /// Closes every snackbar (replaces Get.closeAllSnackbars) without letting its error escape.
  static void closeAll() => closeCurrent();

  static void _quiet(Object? f) {
    if (f is Future) f.catchError((Object _) {});
    if (f is SnackbarController) f.future.catchError((Object _) {});
  }

  /// Runs [f]; any error is dropped (toasts are decoration, never a reason to fail).
  static bool guard(void Function() f) {
    try {
      f();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Drop-in replacement for `Get.snackbar(title, message, ...)`.
  /// The style parameters are accepted so existing calls compile unchanged;
  /// [backgroundColor] only picks the tone, the look is always the app style.
  static void getSnackbar(
    String title,
    String message, {
    SnackPosition? snackPosition,
    Color? backgroundColor,
    Color? colorText,
    Duration? duration,
    Widget? icon,
    EdgeInsets? margin,
    double? borderRadius,
    bool? showProgressIndicator,
  }) {
    show(
      message,
      title: title,
      tone: backgroundColor != null && backgroundColor.a > 0
          ? toneFrom(color: backgroundColor, text: '$title $message')
          : null,
      duration: duration,
      showProgress: showProgressIndicator ?? false,
    );
  }
}
