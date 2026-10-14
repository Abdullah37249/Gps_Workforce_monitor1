// ═══════════════════════════════════════════════════════════════════════════
// theme_controller.dart — Appearance settings (Settings screen).
//
//   • Theme: Light (default) / System (follows the phone) / Dark — saved on the phone.
//   • Text size: Default / Large / Larger — applied app-wide.
//
// AppColors reads AppColors.isDark; this controller sets it, then redraws the
// whole app (Get.forceAppUpdate) so every screen switches at once.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../AppColors.dart';

enum AppThemeChoice { system, light, dark }

class ThemeController with WidgetsBindingObserver {
  ThemeController._();
  static final ThemeController instance = ThemeController._();

  static const _kTheme = 'wf_theme_mode';     // system | light | dark
  static const _kTextScale = 'wf_text_scale'; // 1.0 | 1.12 | 1.25
  static const _kLightMigrated = 'wf_theme_light_migrated';

  final ValueNotifier<AppThemeChoice> choice = ValueNotifier(AppThemeChoice.light);
  final ValueNotifier<double> textScale = ValueNotifier(1.0);

  /// Call once at start, before runApp, so the first frame has the right colours.
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var v = prefs.getString(_kTheme);
      // Run 2 (F1): light became the default; phones that had "system" saved from an earlier
      // build stayed dark. Moved to light once — a choice made after this is kept.
      if (v == AppThemeChoice.system.name && !(prefs.getBool(_kLightMigrated) ?? false)) {
        v = AppThemeChoice.light.name;
        await prefs.setString(_kTheme, v);
      }
      await prefs.setBool(_kLightMigrated, true);
      choice.value = AppThemeChoice.values.firstWhere((e) => e.name == v, orElse: () => AppThemeChoice.light);
      textScale.value = prefs.getDouble(_kTextScale) ?? 1.0;
    } catch (_) {}
    AppColors.isDark = _resolveDark();
    WidgetsBinding.instance.addObserver(this);
  }

  bool _resolveDark() {
    switch (choice.value) {
      case AppThemeChoice.dark:
        return true;
      case AppThemeChoice.light:
        return false;
      case AppThemeChoice.system:
        return WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    }
  }

  Future<void> setChoice(AppThemeChoice c) async {
    choice.value = c;
    try {
      (await SharedPreferences.getInstance()).setString(_kTheme, c.name);
    } catch (_) {}
    _apply();
  }

  Future<void> setTextScale(double v) async {
    textScale.value = v;
    try {
      (await SharedPreferences.getInstance()).setDouble(_kTextScale, v);
    } catch (_) {}
    Get.forceAppUpdate();
  }

  void _apply() {
    final dark = _resolveDark();
    if (dark == AppColors.isDark) return;
    AppColors.isDark = dark;
    Get.changeTheme(AppColors.lightTheme); // theme built from the current colours
    Get.forceAppUpdate();                   // redraw every screen with the new colours
  }

  @override
  void didChangePlatformBrightness() {
    if (choice.value == AppThemeChoice.system) _apply();
  }

  static String label(AppThemeChoice c) {
    switch (c) {
      case AppThemeChoice.system:
        return 'System';
      case AppThemeChoice.light:
        return 'Light';
      case AppThemeChoice.dark:
        return 'Dark';
    }
  }
}
