// ═══════════════════════════════════════════════════════════════════════════
// nav_guard.dart — v10.10 (audit weeks 3–4): a double tap on a menu item opens the screen ONCE.
//
//   NavGuard.to(() => const FieldOpsHubScreen())          // GetX push
//   NavGuard.push(context, (_) => const HdHubScreen())     // Navigator push
//
// A second push of the same screen within 600 ms, or of the screen already on top, is ignored.
// For menus, drawers and hub tiles — screens that legitimately open the same screen type again
// (a ticket from a ticket) keep using Get.to directly.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'app_feedback.dart';

class NavGuard {
  NavGuard._();

  static String? _lastKey;
  static DateTime? _lastAt;

  /// Pure: may [key] be opened at [now], given the last push ([lastKey] at [lastAt]) and the
  /// route on top ([topRoute], GetX names anonymous routes "/<ScreenClass>")?
  static bool allowed(String key, DateTime now, {String? lastKey, DateTime? lastAt, String? topRoute}) {
    if (topRoute != null && topRoute == '/$key') return false;
    if (lastKey == key && lastAt != null && now.difference(lastAt) < const Duration(milliseconds: 600)) return false;
    return true;
  }

  static bool _take(String key) {
    final now = DateTime.now();
    String? top;
    try { top = Get.currentRoute; } catch (_) {}
    if (!allowed(key, now, lastKey: _lastKey, lastAt: _lastAt, topRoute: top)) return false;
    _lastKey = key;
    _lastAt = now;
    AppFeedback.play(FeedbackKind.tap);
    return true;
  }

  /// GetX push of [page]; null (and nothing opened) when it's a double tap.
  /// Build 97 (23 Nov phone test): the route is named after the screen ("/FoAddShopScreen"). GetX
  /// named it after the builder's type, and a builder returning a `Widget` variable (the hubs'
  /// `_open(screen)`) gave every such screen the route "/Widget" — UI_STUCK reports, error reports
  /// and each screen's "Last updated" ages could not tell them apart.
  static Future<T?>? to<T>(Widget Function() page, {String? key}) {
    final k = key ?? page().runtimeType.toString();
    if (!_take(k)) return null;
    return Get.to<T>(page, preventDuplicates: false, routeName: '/$k');
  }

  /// Navigator push with the same guard.
  static Future<T?>? push<T>(BuildContext context, WidgetBuilder builder, {String? key}) {
    final k = key ?? builder(context).runtimeType.toString();
    if (!_take(k)) return null;
    return Navigator.of(context).push<T>(MaterialPageRoute(builder: builder, settings: RouteSettings(name: '/$k')));
  }
}
