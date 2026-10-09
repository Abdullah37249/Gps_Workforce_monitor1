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

  /// Dark mode on/off — set by ThemeController before the app rebuilds.
  static bool isDark = false;

  // ── Primary green ─────────────────────────────────────────────────────────
  static Color get tealLight => isDark ? const Color(0xFF2FA083) : const Color(0xFF0B6B57); // primary action
  static const Color tealMid     = Color(0xFF0A5F4D); // pressed / deeper primary
  static const Color tealLighter = Color(0xFF3DAF93); // brand accent
  static Color get tealSurface => isDark ? const Color(0xFF16352D) : const Color(0xFFE1F2EC); // selected surface
  static Color get tealTint => isDark ? const Color(0xFF1D4339) : const Color(0xFFCFE9E0); // chips / badges

  // ── Deep green (banner) ───────────────────────────────────────────────────
  static const Color tealDark    = Color(0xFF0C5143); // banner mid
  static const Color tealDarker  = Color(0xFF083C32); // banner end / deep text
  static Color get tealDarkLt => isDark ? const Color(0xFF173A31) : const Color(0xFFDDF0E9); // light surface

  // ── Status green (calm) ───────────────────────────────────────────────────
  static const Color greenDot    = Color(0xFF1F9D78); // live / on-duty dot
  static Color get greenDotDk => isDark ? const Color(0xFF5FD39A) : const Color(0xFF11652F); // success text
  static Color get greenDotLt => isDark ? const Color(0xFF133524) : const Color(0xFFDDF3E6); // success surface

  // ── Banner tokens ─────────────────────────────────────────────────────────
  static const Color bannerStart = Color(0xFF0B6B57); // clock-card gradient
  static const Color bannerMid   = Color(0xFF0A5F4D);
  static const Color bannerEnd   = Color(0xFF083C32);
  static const Color bannerGlow  = Color(0xFF4AC4A0);
  static const Color bannerEyebrow = Color(0xFF8FE3C6);

  // ── Gradients ─────────────────────────────────────────────────────────────
  /// Signature banner gradient (used by AppBanner and all legacy headers)
  static const LinearGradient brandGradient = LinearGradient(
    colors: [bannerStart, bannerMid, bannerEnd],
    stops: [0.0, 0.5, 1.0],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient headerGradient = brandGradient;

  /// Page background (flat ground)
  static const LinearGradient bgGradient = LinearGradient(
    colors: [Color(0xFFF4F6F5), Color(0xFFF4F6F5)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// Primary button — clock-card teal gradient
  static LinearGradient get primaryButtonGradient => LinearGradient(
    colors: [tealLight, bannerEnd],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// Success — calm deep green
  static LinearGradient get successGradient => LinearGradient(
    colors: [bannerStart, tealLight],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  // ── Surface / Background ──────────────────────────────────────────────────
  static Color get surface => isDark ? const Color(0xFF0E1715) : const Color(0xFFF4F6F5);
  static Color get cardBg => isDark ? const Color(0xFF17221F) : const Color(0xFFFFFFFF);
  static Color get divider => isDark ? const Color(0xFF26332F) : const Color(0xFFE6ECEA);
  static Color get border => isDark ? const Color(0xFF33433E) : const Color(0xFFD5DDDA);

  // ── Text ──────────────────────────────────────────────────────────────────
  static Color get textPrimary => isDark ? const Color(0xFFE7EFEC) : const Color(0xFF0F1F1B);
  static Color get textSecondary => isDark ? const Color(0xFF9DADA8) : const Color(0xFF5B6B66);
  static Color get textMuted => isDark ? const Color(0xFF7E8E89) : const Color(0xFF7A8984);
  static const Color textOnDark    = Color(0xFFFFFFFF);
  static Color get textTeal => isDark ? const Color(0xFF5CC9A7) : const Color(0xFF0B6B57);

  // ── Extra theme-aware surfaces (dark mode) ────────────────────────────────
  static Color get inputFill   => isDark ? const Color(0xFF1C2825) : const Color(0xFFF8FAF9); // text fields
  static Color get tileBg      => isDark ? const Color(0xFF1B2623) : const Color(0xFFF6F9F8); // inner tiles
  static Color get mintText    => isDark ? const Color(0xFF8FE3C6) : const Color(0xFF0B4F42); // text/icon on mint pills
  static Color get subtleLine  => isDark ? const Color(0xFF22302C) : const Color(0xFFEDF1EF); // hairline dividers
  static Color get overlayDim  => isDark ? const Color(0xCC000000) : const Color(0x99062420); // behind pop-ups

  // ── Status ────────────────────────────────────────────────────────────────
  static Color get success => isDark ? const Color(0xFF5FD39A) : const Color(0xFF11652F);
  static Color get warning => isDark ? const Color(0xFFF4B350) : const Color(0xFFB45309);
  static Color get error => isDark ? const Color(0xFFFF7B72) : const Color(0xFFB42318);
  static Color get info => isDark ? const Color(0xFF8DB3FF) : const Color(0xFF1C43A8);

  static Color get successBg => isDark ? const Color(0xFF133524) : const Color(0xFFDDF3E6);
  static Color get warningBg => isDark ? const Color(0xFF3A2B13) : const Color(0xFFFDEBCF);
  static Color get errorBg => isDark ? const Color(0xFF3D1C1C) : const Color(0xFFFBE0E0);
  static Color get infoBg => isDark ? const Color(0xFF1B2643) : const Color(0xFFE1E9FB);
  static Color get neutralBg => isDark ? const Color(0xFF1F2A27) : const Color(0xFFEDF1EF);

  // ── Icon-background tints ─────────────────────────────────────────────────
  static Color get iconBgTeal => isDark ? const Color(0xFF16352D) : const Color(0xFFE1F2EC);
  static Color get iconBgGreen => isDark ? const Color(0xFF133524) : const Color(0xFFDDF3E6);
  static Color get iconBgDarkTeal => isDark ? const Color(0xFF173A31) : const Color(0xFFDDF0E9);
  static Color get iconBgNeutral => isDark ? const Color(0xFF1F2A27) : const Color(0xFFEDF1EF);

  // Back-compat aliases (so existing screens don't break)
  static Color get cyan => tealLight;
  static const Color cyanBright      = tealLighter;
  static Color get cyanLight => tealSurface;
  static Color get cyanMid => tealTint;
  static Color get greenTeal => tealLight;
  static const Color greenTealDk     = tealMid;
  static Color get greenTealLt => tealSurface;
  static const Color skyBlue         = tealLighter;
  static const Color skyBlueDk       = tealDark;
  static Color get skyBlueLt => tealSurface;
  static Color get primary => tealLight;
  static const Color primaryDark     = tealDark;
  static const Color primaryMid      = tealMid;
  static Color get iconBgCyan => iconBgTeal;
  static Color get iconBgGreenTeal => iconBgGreen;
  static Color get iconBgSky => iconBgDarkTeal;
  static Color get iconBgNavy => iconBgNeutral;
  static Color get iconBgBlue => iconBgNeutral;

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
  static LinearGradient get cyanSkyGradient => primaryButtonGradient;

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
      brightness: isDark ? Brightness.dark : Brightness.light,
    ),
    scaffoldBackgroundColor: surface,
    // v10.10 (feel): a quiet fade-through between screens; none when the phone asks for no
    // animations (Settings → Accessibility → Remove animations).
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: CalmPageTransitionsBuilder(),
      TargetPlatform.iOS: CalmPageTransitionsBuilder(),
    }),
    appBarTheme: const AppBarTheme(
      backgroundColor: bannerMid,
      foregroundColor: textOnDark,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: textOnDark, letterSpacing: -0.2),
    ),
    cardTheme: CardThemeData(
      color: cardBg,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(24)),
        side: BorderSide(color: divider),
      ),
    ),
    // One pop-up style for every dialog (pairs with the AppToast messages).
    dialogTheme: DialogThemeData(
      backgroundColor: cardBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: bannerEnd.withOpacity(0.35),
      barrierColor: overlayDim, // deep-teal dim behind pop-ups
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(28)),
        side: BorderSide(color: divider),
      ),
      titleTextStyle: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2, color: textPrimary),
      contentTextStyle: TextStyle(fontSize: 13.5, height: 1.5, color: textSecondary),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      iconColor: tealLight,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: neutralBg,
      selectedColor: tealSurface,
      side: BorderSide.none,
      labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: textPrimary),
      shape: const StadiumBorder(),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: tealLight,
      unselectedLabelColor: textSecondary,
      indicatorColor: tealLight,
      labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      unselectedLabelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: bannerMid,
      foregroundColor: Colors.white,
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: textSecondary,
      titleTextStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: textPrimary),
      subtitleTextStyle: TextStyle(fontSize: 12.5, color: textSecondary),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color>((s) => Colors.white),
      trackColor: WidgetStateProperty.resolveWith<Color>(
          (s) => s.contains(WidgetState.selected) ? tealLight : (isDark ? const Color(0xFF3A4A45) : const Color(0xFFCFD8D4))),
      trackOutlineColor: WidgetStateProperty.resolveWith<Color>((s) => Colors.transparent),
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: cardBg,
      surfaceTintColor: Colors.transparent,
      headerBackgroundColor: tealLight,
      headerForegroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(26))),
    ),
    timePickerTheme: TimePickerThemeData(
      backgroundColor: cardBg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(26))),
    ),
    // One slide-up panel style (pairs with dialogs and AppToast).
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: cardBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalBarrierColor: overlayDim,
      showDragHandle: true,
      dragHandleColor: border,
      dragHandleSize: const Size(40, 4),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    // Same look as AppToast (lib/ui/app_toast.dart) for any plain SnackBar.
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Color(0xF20B2A24),
      elevation: 6,
      insetPadding: EdgeInsets.fromLTRB(14, 0, 14, 96),
      contentTextStyle: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600, height: 1.35),
      actionTextColor: Color(0xFF8FE3C6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(20)),
        side: BorderSide(color: Color(0x338FE3C6)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: textPrimary,
        minimumSize: const Size(0, 52),
        side: BorderSide(color: border),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        shape: const StadiumBorder(),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: tealLight,
        foregroundColor: textOnDark,
        textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
        shape: const StadiumBorder(),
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
        shape: const StadiumBorder(),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: inputFill,
      prefixIconColor: tealLight,
      border: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(color: divider, width: 1.2),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(color: divider, width: 1.2),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(color: tealLight, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        borderSide: BorderSide(color: error, width: 1.5),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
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
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: tealLight),
    dividerColor: divider,
  );
}

/// v10.10 (feel): fade-forwards page transition that respects MediaQuery.disableAnimations.
class CalmPageTransitionsBuilder extends PageTransitionsBuilder {
  const CalmPageTransitionsBuilder();
  static const _inner = FadeForwardsPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    return _inner.buildTransitions(route, context, animation, secondaryAnimation, child);
  }
}
