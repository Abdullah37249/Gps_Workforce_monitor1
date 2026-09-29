import 'package:flutter/material.dart';

/// ============================================================
/// AppColors — GPS Workforce Monitor (approved redesign)
///
/// Refined forest-green brand system. Every legacy token name is
/// preserved so existing screens pick up the new palette without
/// any logic change.
///
///   Primary action      → tealLight  (#0B6B57)
///   Signature banner    → brandGradient (#11624F → #0C5143 → #083C32)
///   Success / synced    → greenDotDk (#11652F)
///   Surfaces            → surface (#F4F6F5) / cardBg (#FFFFFF)
/// ============================================================
class AppColors {
  AppColors._();

  // ── Primary green ─────────────────────────────────────────────────────────
  static const Color tealLight   = Color(0xFF0B6B57); // primary action
  static const Color tealMid     = Color(0xFF0A5F4D); // pressed / deeper primary
  static const Color tealLighter = Color(0xFF3DAF93); // brand accent
  static const Color tealSurface = Color(0xFFE1F2EC); // selected surface
  static const Color tealTint    = Color(0xFFCFE9E0); // chips / badges

  // ── Deep green (banner) ───────────────────────────────────────────────────
  static const Color tealDark    = Color(0xFF0C5143); // banner mid
  static const Color tealDarker  = Color(0xFF083C32); // banner end / deep text
  static const Color tealDarkLt  = Color(0xFFDDF0E9); // light surface

  // ── Status green (calm) ───────────────────────────────────────────────────
  static const Color greenDot    = Color(0xFF1F9D78); // live / on-duty dot
  static const Color greenDotDk  = Color(0xFF11652F); // success text
  static const Color greenDotLt  = Color(0xFFDDF3E6); // success surface

  // ── Banner tokens ─────────────────────────────────────────────────────────
  static const Color bannerStart = Color(0xFF11624F);
  static const Color bannerMid   = Color(0xFF0C5143);
  static const Color bannerEnd   = Color(0xFF083C32);
  static const Color bannerGlow  = Color(0xFF4AC4A0);
  static const Color bannerEyebrow = Color(0xFF8FE3C6);

  // ── Gradients ─────────────────────────────────────────────────────────────
  /// Signature banner gradient (used by AppBanner and all legacy headers)
  static const LinearGradient brandGradient = LinearGradient(
    colors: [bannerStart, bannerMid, bannerEnd],
    stops: [0.0, 0.48, 1.0],
    begin: Alignment(-0.6, -1.0),
    end: Alignment(0.6, 1.0),
  );

  static const LinearGradient headerGradient = brandGradient;

  /// Page background (flat ground)
  static const LinearGradient bgGradient = LinearGradient(
    colors: [Color(0xFFF4F6F5), Color(0xFFF4F6F5)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// Primary button — solid primary (kept as gradient for compatibility)
  static const LinearGradient primaryButtonGradient = LinearGradient(
    colors: [tealLight, tealLight],
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
  );

  /// Success — calm deep green
  static const LinearGradient successGradient = LinearGradient(
    colors: [bannerStart, tealLight],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  // ── Surface / Background ──────────────────────────────────────────────────
  static const Color surface   = Color(0xFFF4F6F5);
  static const Color cardBg    = Color(0xFFFFFFFF);
  static const Color divider   = Color(0xFFE3E8E6);
  static const Color border    = Color(0xFFD5DDDA);

  // ── Text ──────────────────────────────────────────────────────────────────
  static const Color textPrimary   = Color(0xFF0F1F1B);
  static const Color textSecondary = Color(0xFF5B6B66);
  static const Color textMuted     = Color(0xFF7A8984);
  static const Color textOnDark    = Color(0xFFFFFFFF);
  static const Color textTeal      = Color(0xFF0B6B57);

  // ── Status ────────────────────────────────────────────────────────────────
  static const Color success  = Color(0xFF11652F);
  static const Color warning  = Color(0xFFB45309);
  static const Color error    = Color(0xFFB42318);
  static const Color info     = Color(0xFF1C43A8);

  static const Color successBg = Color(0xFFDDF3E6);
  static const Color warningBg = Color(0xFFFDEBCF);
  static const Color errorBg   = Color(0xFFFBE0E0);
  static const Color infoBg    = Color(0xFFE1E9FB);
  static const Color neutralBg = Color(0xFFEDF1EF);

  // ── Icon-background tints ─────────────────────────────────────────────────
  static const Color iconBgTeal      = Color(0xFFE1F2EC);
  static const Color iconBgGreen     = Color(0xFFDDF3E6);
  static const Color iconBgDarkTeal  = Color(0xFFDDF0E9);
  static const Color iconBgNeutral   = Color(0xFFEDF1EF);

  // Back-compat aliases (so existing screens don't break)
  static const Color cyan            = tealLight;
  static const Color cyanBright      = tealLighter;
  static const Color cyanLight       = tealSurface;
  static const Color cyanMid         = tealTint;
  static const Color greenTeal       = tealLight;
  static const Color greenTealDk     = tealMid;
  static const Color greenTealLt     = tealSurface;
  static const Color skyBlue         = tealLighter;
  static const Color skyBlueDk       = tealDark;
  static const Color skyBlueLt       = tealSurface;
  static const Color primary         = tealLight;
  static const Color primaryDark     = tealDark;
  static const Color primaryMid      = tealMid;
  static const Color iconBgCyan      = iconBgTeal;
  static const Color iconBgGreenTeal = iconBgGreen;
  static const Color iconBgSky       = iconBgDarkTeal;
  static const Color iconBgNavy      = iconBgNeutral;
  static const Color iconBgBlue      = iconBgNeutral;

  // ── Decoration helpers ─────────────────────────────────────────────────────

  /// Card shadow with teal base
  static List<BoxShadow> get cardShadow => [
    BoxShadow(
      color: bannerMid.withOpacity(0.10),
      blurRadius: 30,
      spreadRadius: -18,
      offset: const Offset(0, 14),
    ),
    BoxShadow(
      color: Colors.black.withOpacity(0.03),
      blurRadius: 4,
      offset: const Offset(0, 1),
    ),
  ];

  /// Glow for FABs, primary buttons — teal glow
  static List<BoxShadow> get cyanGlow => [
    BoxShadow(
      color: tealLight.withOpacity(0.30),
      blurRadius: 22,
      spreadRadius: -10,
      offset: const Offset(0, 10),
    ),
  ];

  /// Glow for success/clock-in buttons — green glow
  static List<BoxShadow> get greenGlow => [
    BoxShadow(
      color: greenDot.withOpacity(0.25),
      blurRadius: 22,
      spreadRadius: -10,
      offset: const Offset(0, 10),
    ),
  ];

  // Back-compat aliases
  static List<BoxShadow> get primaryGlow => cyanGlow;
  static const LinearGradient primaryGradient = headerGradient;
  static const LinearGradient cyanSkyGradient = primaryButtonGradient;

  // ── ThemeData ─────────────────────────────────────────────────────────────
  static ThemeData get lightTheme => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: tealLight,
      primary: tealLight,
      secondary: greenDot,
      tertiary: tealLighter,
      surface: surface,
      error: error,
      brightness: Brightness.light,
    ),
    scaffoldBackgroundColor: surface,
    appBarTheme: const AppBarTheme(
      backgroundColor: tealDark,
      foregroundColor: textOnDark,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: textOnDark, letterSpacing: -0.2),
    ),
    cardTheme: const CardThemeData(
      color: cardBg,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(18)),
        side: BorderSide(color: divider),
      ),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: cardBg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(26))),
      titleTextStyle: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: textPrimary),
      contentTextStyle: TextStyle(fontSize: 13.5, height: 1.45, color: textSecondary),
    ),
    chipTheme: const ChipThemeData(
      backgroundColor: neutralBg,
      selectedColor: tealSurface,
      side: BorderSide.none,
      labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: textPrimary),
      shape: StadiumBorder(),
    ),
    tabBarTheme: const TabBarThemeData(
      labelColor: tealLight,
      unselectedLabelColor: textSecondary,
      indicatorColor: tealLight,
      labelStyle: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      unselectedLabelStyle: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: tealLight,
      foregroundColor: Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(18))),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: textSecondary,
      titleTextStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: textPrimary),
      subtitleTextStyle: TextStyle(fontSize: 12.5, color: textSecondary),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color>((s) => Colors.white),
      trackColor: WidgetStateProperty.resolveWith<Color>(
          (s) => s.contains(WidgetState.selected) ? tealLight : const Color(0xFFCFD8D4)),
      trackOutlineColor: WidgetStateProperty.resolveWith<Color>((s) => Colors.transparent),
    ),
    datePickerTheme: const DatePickerThemeData(
      backgroundColor: cardBg,
      surfaceTintColor: Colors.transparent,
      headerBackgroundColor: tealLight,
      headerForegroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(26))),
    ),
    timePickerTheme: const TimePickerThemeData(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(26))),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: cardBg,
      surfaceTintColor: Colors.transparent,
      showDragHandle: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: textPrimary,
      contentTextStyle: TextStyle(color: Colors.white, fontSize: 13),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: textPrimary,
        minimumSize: const Size(0, 52),
        side: const BorderSide(color: border),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: tealLight,
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: tealLight,
        foregroundColor: textOnDark,
        elevation: 0,
        minimumSize: const Size(0, 52),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: cardBg,
      prefixIconColor: tealLight,
      border: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: divider, width: 1.2),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: divider, width: 1.2),
      ),
      focusedBorder: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: tealLight, width: 2),
      ),
      errorBorder: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: error, width: 1.5),
      ),
      focusedErrorBorder: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: error, width: 2),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.selected)) return tealLight;
        return Colors.transparent;
      }),
      side: BorderSide(color: tealLight.withOpacity(0.5), width: 1.5),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(4)),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: tealLight),
    dividerColor: divider,
  );
}