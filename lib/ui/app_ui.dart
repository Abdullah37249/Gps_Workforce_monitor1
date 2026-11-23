// ═══════════════════════════════════════════════════════════════════════════
// app_ui.dart — GPS Workforce Monitor design kit (approved redesign)
//
// Presentation-only building blocks shared by every screen:
//   • AppBanner        — THE one signature green banner (fixed structure)
//   • BannerScaffold   — banner + content lifting 36 px over its edge
//   • StatStrip        — white summary strip of existing counts
//   • AppCard / SectionCard / StatusChip / AppButton / AppTabs
//   • AppEmptyState / AppLoadingList / AppInfoBanner / AppBottomBar
//
// No business logic lives here.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:math' as math;
import 'package:GPS_Workforce_Monitor/ui/app_date_fmt.dart';
import 'package:flutter/material.dart';
import '../AppColors.dart';
import 'app_feedback.dart';
import 'app_busy.dart';
import 'offline_banner.dart';
import '../Services/wf_read_cache.dart';
import '../Services/wf_outbox.dart' show WfNet;
import 'package:connectivity_plus/connectivity_plus.dart' show ConnectivityResult;
import 'package:get/get.dart' show SnackPosition;
import 'app_toast.dart';

// ── Tokens ──────────────────────────────────────────────────────────────────
class AppUi {
  AppUi._();
  static const double bannerHeight = 176; // close to the home header (168)
  /// 17 Oct (owner's design): back · title · action on one row.
  static const double bannerCompactHeight = 84;
  static const double overlap = 36;
  static const double gutter = 16;
  static const double rCard = 24;
  static const double rInput = 14;
  static const double rButton = 999;
  static const double rSheet = 28;

  static const TextStyle eyebrow = TextStyle(
      fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.3, color: AppColors.bannerEyebrow);
  static const TextStyle bannerTitle = TextStyle(
      fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.4, height: 1.15, color: Colors.white);
  static const TextStyle bannerSub = TextStyle(fontSize: 13, color: Color(0xC7FFFFFF));
  static TextStyle get title => TextStyle(
      fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary);
  static TextStyle get body => TextStyle(fontSize: 14, color: AppColors.textPrimary);
  static TextStyle get caption => TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.textSecondary);
  static TextStyle get overline => TextStyle(
      fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.0, color: AppColors.textSecondary);
  static TextStyle get mono => TextStyle(
      fontFeatures: const [FontFeature.tabularFigures()], fontWeight: FontWeight.w700, color: AppColors.textPrimary);

  static List<BoxShadow> get liftShadow => [
        BoxShadow(
          color: AppColors.bannerMid.withValues(alpha: 0.22),
          blurRadius: 30,
          spreadRadius: -20,
          offset: const Offset(0, 14),
        ),
      ];
}

// ═══════════════════════════════════════════════════════════════════════════
// AppBanner — one structure everywhere. Only slot content changes.
// ═══════════════════════════════════════════════════════════════════════════
class AppBanner extends StatelessWidget {
  final String title;
  final String eyebrow;
  final String? subtitle;
  final Widget? leading;
  final Widget? action;
  final double? width;
  /// 17 Oct (owner's design): one row — back, title, action (no eyebrow / subtitle).
  final bool compact;

  const AppBanner({
    super.key,
    required this.title,
    required this.eyebrow,
    this.subtitle,
    this.leading,
    this.action,
    this.width,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Container(
      width: width ?? double.infinity,
      height: (compact ? AppUi.bannerCompactHeight : AppUi.bannerHeight) + top,
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: AppColors.bannerEnd.withValues(alpha: 0.55),
            blurRadius: 30,
            spreadRadius: -22,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        child: Stack(
          children: [
            // soft mint glow — top right
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(1.0, -1.0),
                    radius: 1.2,
                    colors: [AppColors.bannerGlow.withValues(alpha: 0.34), AppColors.bannerGlow.withValues(alpha: 0.0)],
                    stops: const [0.0, 0.55],
                  ),
                ),
              ),
            ),
            // gentle shade — bottom left
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-1.0, 1.0),
                    radius: 0.9,
                    colors: [const Color(0xFF042821).withValues(alpha: 0.55), const Color(0xFF042821).withValues(alpha: 0.0)],
                    stops: const [0.0, 0.6],
                  ),
                ),
              ),
            ),
            // ring motif (no dot)
            const Positioned(right: 0, top: 0, child: _BannerRings()),
            // 1px inner top highlight
            Positioned(
              left: 0, right: 0, top: 0,
              child: Container(height: 1, color: Colors.white.withValues(alpha: 0.10)),
            ),
            if (compact)
              Padding(
                padding: EdgeInsets.fromLTRB(18, top + 14, 18, 18),
                child: Row(children: [
                  leading ?? const SizedBox.shrink(),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(title,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: AppUi.bannerTitle.copyWith(fontSize: 24)),
                  ),
                  if (action != null) action!,
                ]),
              )
            else
            Padding(
              padding: EdgeInsets.fromLTRB(18, top + 10, 18, 22),   // no longer room for an overlapping list (16 Oct)
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 44,
                    child: Row(
                      children: [
                        leading ?? const SizedBox(width: 44),
                        // v10.10: the action may shrink (large text overflowed the sync pill)
                        if (action != null)
                          Expanded(child: Align(alignment: Alignment.centerRight, child: action!))
                        else
                          const Spacer(),
                      ],
                    ),
                  ),
                  // v10.10 (run 1, G5): a gap so a larger eyebrow never touches the back / menu button
                  const SizedBox(height: 8),
                  // Fixed-height banner: with a larger text size the texts scale down
                  // to fit instead of overflowing.
                  Expanded(
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.bottomLeft,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: math.max(0, MediaQuery.of(context).size.width - 36)),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(eyebrow.toUpperCase(), style: AppUi.eyebrow, maxLines: 1, overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 4),
                              Text(title, style: AppUi.bannerTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 3),
                              Text(subtitle ?? '', style: AppUi.bannerSub, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BannerRings extends StatelessWidget {
  const _BannerRings();
  @override
  Widget build(BuildContext context) =>
      const IgnorePointer(child: CustomPaint(size: Size(220, 200), painter: _RingsPainter()));
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = Colors.white.withValues(alpha: 0.075);
    final c = Offset(size.width - 42, 18);
    for (final r in const [44.0, 82.0, 120.0, 158.0]) {
      canvas.drawCircle(c, r, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Frosted icon button used in the banner's leading / action slots.
class BannerIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  const BannerIconButton({super.key, required this.icon, this.onTap, this.tooltip});

  @override
  Widget build(BuildContext context) {
    final btn = Material(
      color: Colors.white.withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.20)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(width: 44, height: 44, child: Icon(icon, color: Colors.white, size: 21)),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// Back button for the banner leading slot (pops the current route).
class BannerBackButton extends StatelessWidget {
  final VoidCallback? onTap;
  const BannerBackButton({super.key, this.onTap});
  @override
  Widget build(BuildContext context) => BannerIconButton(
        icon: Icons.arrow_back_rounded,
        tooltip: 'Back',
        onTap: () {
          // Phase 0 (17 Oct audit): a double tap on Back closed two screens (the second tap
          // popped the screen underneath). Back acts only while its own screen is on top — not
          // while it is already closing.
          final own = ModalRoute.of(context);
          if (own != null && !own.isCurrent) return;
          // Phase 1 (A32 test): the second tap also landed on the screen underneath (its menu
          // button sits in the same corner) — taps are held for a moment while this one closes
          blockTapsBriefly(context);
          (onTap ?? () => Navigator.of(context).maybePop())();
        },
      );
}

/// Frosted pill for short status text in the banner action slot.
class BannerPill extends StatelessWidget {
  final String label;
  final Color dot;
  final IconData? icon;
  final VoidCallback? onTap;
  const BannerPill({super.key, required this.label, this.dot = const Color(0xFF6EE7B7), this.icon, this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
            if (icon != null) ...[const SizedBox(width: 8), Icon(icon, size: 15, color: Colors.white)],
          ]),
        ),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// BannerScaffold — banner + body lifting 36 px over the banner edge.
// ═══════════════════════════════════════════════════════════════════════════
class BannerScaffold extends StatelessWidget {
  final AppBanner banner;
  final List<Widget>? children;
  final Widget? body;
  final Widget? bottomBar;
  final Widget? bottomNavigationBar;
  final Widget? floatingActionButton;
  final Widget? drawer;
  final GlobalKey<ScaffoldState>? scaffoldKey;
  final Future<void> Function()? onRefresh;
  final EdgeInsets padding;
  // UI (15 Oct): opt-in connectivity bar (OfflineBanner) under the banner; off by default.
  final bool showOfflineBanner;

  const BannerScaffold({
    super.key,
    required this.banner,
    this.children,
    this.body,
    this.bottomBar,
    this.bottomNavigationBar,
    this.floatingActionButton,
    this.drawer,
    this.scaffoldKey,
    this.onRefresh,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 24),
    this.showOfflineBanner = false,
  }) : assert(children != null || body != null);

  @override
  Widget build(BuildContext context) {
    Widget content;
    if (body != null) {
      content = body!;
    } else {
      final list = ListView(
        padding: padding,
        physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
        children: _spaced(children!),
      );
      content = onRefresh == null
          ? list
          : RefreshIndicator(color: AppColors.tealLight, onRefresh: onRefresh!, child: list);
    }
    return Scaffold(
      key: scaffoldKey,
      backgroundColor: AppColors.surface,
      drawer: drawer,
      floatingActionButton: floatingActionButton,
      bottomNavigationBar: bottomNavigationBar,
      body: Column(
        children: [
          banner,
          // Owner 16 Oct: the list starts BELOW the banner and is clipped there — lifted over the
          // curved banner, scrolled cards slid over the header on every screen (Timekeeper first)
          Expanded(
            child: ClipRect(
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(children: [
                  if (showOfflineBanner)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: const OfflineBanner()),
                    ),
                  // Owner (17 Oct): never an error — a saved copy is shown with when it was saved
                  const LastUpdatedNote(),
                  Expanded(child: content),
                ]),
              ),
            ),
          ),
          if (bottomBar != null) bottomBar!,
        ],
      ),
    );
  }

  static List<Widget> _spaced(List<Widget> items) {
    final out = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      if (i > 0) out.add(const SizedBox(height: 12));
      out.add(items[i]);
    }
    return out;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Cards & sections
// ═══════════════════════════════════════════════════════════════════════════
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool lifted;
  final Color? color;
  final Color? borderColor;
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.onTap,
    this.lifted = false,
    this.color,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: color ?? AppColors.cardBg,
        borderRadius: BorderRadius.circular(AppUi.rCard),
        border: Border.all(color: borderColor ?? AppColors.divider),
        boxShadow: lifted ? AppUi.liftShadow : AppColors.cardShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppUi.rCard),
          onTap: onTap,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

class SectionCard extends StatelessWidget {
  final int? number;
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  const SectionCard({super.key, this.number, required this.title, this.trailing, required this.children});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            if (number != null) ...[
              Container(
                width: 26, height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(gradient: AppColors.primaryButtonGradient, borderRadius: BorderRadius.circular(9)),
                child: Text('$number',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.white)),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(child: Text(title, style: AppUi.title.copyWith(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2))),
            if (trailing != null) trailing!,
          ]),
          for (final c in children) ...[const SizedBox(height: 12), c],
        ],
      ),
    );
  }
}

/// White summary strip of existing counts (always directly under the banner).
class StatStrip extends StatelessWidget {
  final List<StatItem> items;
  const StatStrip({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(AppUi.rCard),
        border: Border.all(color: AppColors.divider),
        boxShadow: AppUi.liftShadow,
      ),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++)
            Expanded(
              child: Container(
                padding: EdgeInsets.only(left: i == 0 ? 0 : 12),
                decoration: i == 0
                    ? null
                    : BoxDecoration(border: Border(left: BorderSide(color: AppColors.subtleLine))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Scale down instead of cutting long values/labels ("0 · 0 days", "Leave approved")
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(items[i].value,
                          maxLines: 1,
                          style: AppUi.mono.copyWith(fontSize: 21, fontWeight: FontWeight.w300, height: 1.1, color: items[i].color ?? AppColors.textPrimary)),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(items[i].label,
                          maxLines: 1,
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class StatItem {
  final String value;
  final String label;
  final Color? color;
  const StatItem(this.value, this.label, {this.color});
}

// ═══════════════════════════════════════════════════════════════════════════
// Status chip — icon + label, never colour alone
// ═══════════════════════════════════════════════════════════════════════════
enum ChipTone { success, warning, danger, info, neutral }

class StatusChip extends StatelessWidget {
  final String label;
  final ChipTone tone;
  final IconData? icon;
  const StatusChip({super.key, required this.label, this.tone = ChipTone.neutral, this.icon});

  static ChipTone toneFor(String status) {
    final s = status.toLowerCase();
    if (s.contains('approv') || s.contains('complet') || s.contains('sync') && !s.contains('not') ||
        s.contains('present') || s.contains('verified') || s.contains('paid') || s == 'done' || s.contains('success')) {
      return ChipTone.success;
    }
    if (s.contains('reject') || s.contains('fail') || s.contains('cancel') || s.contains('absent') ||
        s.contains('error') || s.contains('overdue')) {
      return ChipTone.danger;
    }
    if (s.contains('pend') || s.contains('late') || s.contains('wait') || s.contains('due') || s.contains('not synced')) {
      return ChipTone.warning;
    }
    if (s.contains('progress') || s.contains('active') || s.contains('offline') || s.contains('leave')) {
      return ChipTone.info;
    }
    return ChipTone.neutral;
  }

  static IconData iconFor(ChipTone t) {
    switch (t) {
      case ChipTone.success:
        return Icons.check_rounded;
      case ChipTone.warning:
        return Icons.hourglass_empty_rounded;
      case ChipTone.danger:
        return Icons.close_rounded;
      case ChipTone.info:
        return Icons.autorenew_rounded;
      case ChipTone.neutral:
        return Icons.circle_outlined;
    }
  }

  factory StatusChip.auto(String status, {Key? key}) {
    final t = toneFor(status);
    return StatusChip(key: key, label: status, tone: t, icon: iconFor(t));
  }

  @override
  Widget build(BuildContext context) {
    late Color bg, fg;
    switch (tone) {
      case ChipTone.success:
        bg = AppColors.successBg; fg = AppColors.success; break;
      case ChipTone.warning:
        bg = AppColors.warningBg; fg = AppColors.warning; break;
      case ChipTone.danger:
        bg = AppColors.errorBg; fg = AppColors.error; break;
      case ChipTone.info:
        bg = AppColors.infoBg; fg = AppColors.info; break;
      case ChipTone.neutral:
        bg = AppColors.neutralBg; fg = AppColors.textSecondary; break;
    }
    final chip = Container(
      key: ValueKey('$label|$tone'),
      // v10.10 (run 1, G5): grows with a larger text size instead of clipping the label
      constraints: const BoxConstraints(minHeight: 24),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 5)],
        Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
      ]),
    );
    // v10.10 (feel): a status change cross-fades (none when the phone asks for no animations)
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return chip;
    return AnimatedSwitcher(duration: const Duration(milliseconds: 220), child: chip);
  }
}

/// v10.10 (feel): an animated check mark for success sheets ("Visit saved", "Order booked").
/// Draws itself once in ~450 ms; shows the finished mark when animations are off.
class AnimatedCheck extends StatefulWidget {
  final double size;
  final Color? color;
  const AnimatedCheck({super.key, this.size = 56, this.color});
  @override
  State<AnimatedCheck> createState() => _AnimatedCheckState();
}

class _AnimatedCheckState extends State<AnimatedCheck> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = 1;
    } else if (!_c.isAnimating && _c.value == 0) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? AppColors.success;
    return Semantics(
      label: 'Done',
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) => CustomPaint(
          size: Size.square(widget.size),
          painter: _CheckPainter(Curves.easeOutCubic.transform(_c.value), color),
        ),
      ),
    );
  }
}

class _CheckPainter extends CustomPainter {
  final double t;
  final Color color;
  _CheckPainter(this.t, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final c = Offset(r, r);
    canvas.drawCircle(c, r * (0.6 + 0.4 * t.clamp(0, 1)), Paint()..color = color.withValues(alpha: 0.16 * t));
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.08
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(size.width * 0.28, size.height * 0.52)
      ..lineTo(size.width * 0.44, size.height * 0.67)
      ..lineTo(size.width * 0.73, size.height * 0.36);
    for (final m in path.computeMetrics()) {
      canvas.drawPath(m.extractPath(0, m.length * t), stroke);
    }
  }

  @override
  bool shouldRepaint(_CheckPainter o) => o.t != t || o.color != color;
}

/// Rounded tinted icon tile.
class IconTile extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final Color? background;
  final double size;
  const IconTile({
    super.key,
    required this.icon,
    this.color,
    this.background,
    this.size = 40,
  });
  @override
  Widget build(BuildContext context) {
    // Default brand tile = clock-card teal gradient with a white icon.
    final brand = color == null && background == null;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: brand ? null : (background ?? AppColors.tealSurface),
        gradient: brand ? AppColors.primaryButtonGradient : null,
        borderRadius: BorderRadius.circular(size * 0.34),
      ),
      child: Icon(icon, color: brand ? Colors.white : (color ?? AppColors.tealLight), size: size * 0.5),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Buttons
// ═══════════════════════════════════════════════════════════════════════════
enum AppButtonKind { primary, secondary, danger, ghost }

class AppButton extends StatefulWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final AppButtonKind kind;
  final bool loading;
  final double height;
  const AppButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.kind = AppButtonKind.primary,
    this.loading = false,
    this.height = 52,
  });

  @override
  State<AppButton> createState() => _AppButtonState();
}

class _AppButtonState extends State<AppButton> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null && !widget.loading;
    late Color bg, fg;
    BorderSide side = BorderSide.none;
    switch (widget.kind) {
      case AppButtonKind.primary:
        bg = AppColors.tealLight; fg = Colors.white; break;
      case AppButtonKind.secondary:
        bg = AppColors.cardBg; fg = AppColors.textPrimary; side = BorderSide(color: AppColors.border); break;
      case AppButtonKind.danger:
        bg = AppColors.isDark ? const Color(0xFFD64545) : AppColors.error; fg = Colors.white; break;
      case AppButtonKind.ghost:
        bg = Colors.transparent; fg = AppColors.tealLight; break;
    }
    return AnimatedScale(
      scale: _down ? 0.97 : 1,
      duration: const Duration(milliseconds: 120),
      child: Opacity(
        opacity: enabled || widget.loading ? 1 : 0.45,
        child: GestureDetector(
          onTapDown: enabled ? (_) => setState(() => _down = true) : null,
          onTapUp: enabled ? (_) => setState(() => _down = false) : null,
          onTapCancel: () => setState(() => _down = false),
          onTap: enabled ? () { AppFeedback.play(FeedbackKind.tap); widget.onPressed!(); } : null,
          child: Container(
            height: widget.height,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: widget.height <= 46 ? 10 : 16),
            decoration: BoxDecoration(
              color: widget.kind == AppButtonKind.primary ? null : bg,
              gradient: widget.kind == AppButtonKind.primary ? AppColors.primaryButtonGradient : null,
              borderRadius: BorderRadius.circular(AppUi.rButton),
              border: side == BorderSide.none ? null : Border.fromBorderSide(side),
              boxShadow: widget.kind == AppButtonKind.primary && enabled
                  ? [BoxShadow(color: AppColors.bannerEnd.withValues(alpha: 0.45), blurRadius: 22, spreadRadius: -10, offset: const Offset(0, 10))]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.loading)
                  AppBusyMarker(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg)))
                else if (widget.icon != null)
                  Icon(widget.icon, color: fg, size: 19),
                if (widget.loading || widget.icon != null) const SizedBox(width: 8),
                // v10.10 (run 1, G5/CR4): a long label (or a larger text size) shrinks to fit
                // instead of being cut ("Open s…", "Wha…").
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(widget.label,
                        maxLines: 1,
                        style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Sticky bottom action area with optional summary line.
class AppBottomBar extends StatelessWidget {
  final Widget child;
  final Widget? summary;
  const AppBottomBar({super.key, required this.child, this.summary});
  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding.bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(16, 10, 16, 14 + pad),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [BoxShadow(color: AppColors.bannerEnd.withValues(alpha: 0.10), blurRadius: 24, offset: const Offset(0, -8))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (summary != null) ...[summary!, const SizedBox(height: 8)],
        child,
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Tabs (lifted white segmented control)
// ═══════════════════════════════════════════════════════════════════════════
class AppTabs extends StatelessWidget {
  final List<String> labels;
  final List<IconData>? icons;
  final int index;
  final ValueChanged<int> onChanged;
  final bool lifted;
  const AppTabs({super.key, required this.labels, this.icons, required this.index, required this.onChanged, this.lifted = true});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.divider),
        boxShadow: lifted ? AppUi.liftShadow : AppColors.cardShadow,
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () { if (i != index) AppFeedback.play(FeedbackKind.selection); onChanged(i); },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  constraints: const BoxConstraints(minHeight: 40),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    gradient: i == index ? AppColors.primaryButtonGradient : null,
                    color: i == index ? null : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (icons != null && i < icons!.length) ...[
                        Icon(icons![i], size: 15, color: i == index ? Colors.white : AppColors.textSecondary),
                        const SizedBox(width: 6),
                      ],
                      // v10.10 (run 1, G5): "Resolved (12)" shrinks to fit instead of "Resolved (…"
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(labels[i],
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: i == index ? Colors.white : AppColors.textSecondary,
                              )),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Filter chips row (existing filters only).
class AppFilterChips extends StatelessWidget {
  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  const AppFilterChips({super.key, required this.labels, required this.index, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(right: 28), // last chip fully visible when scrolled
      child: Row(children: [
        for (var i = 0; i < labels.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: GestureDetector(
              onTap: () => onChanged(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                constraints: const BoxConstraints(minHeight: 32),   // v10.10 (run 1, G5): grows with the text size
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: i == index ? AppColors.tealDarkLt : AppColors.cardBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: i == index ? AppColors.tealLight.withValues(alpha: 0.35) : AppColors.divider),
                ),
                child: Text(labels[i],
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: i == index ? AppColors.mintText : AppColors.textSecondary)),
              ),
            ),
          ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// States
// ═══════════════════════════════════════════════════════════════════════════
class AppEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
  });
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76, height: 76,
            decoration: BoxDecoration(color: AppColors.tealSurface, borderRadius: BorderRadius.circular(26)),
            child: Icon(icon, size: 32, color: AppColors.tealLight),
          ),
          const SizedBox(height: 14),
          Text(title, textAlign: TextAlign.center, style: AppUi.title.copyWith(fontSize: 17)),
          const SizedBox(height: 6),
          Text(message, textAlign: TextAlign.center, style: AppUi.caption),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            AppButton(label: actionLabel!, icon: actionIcon, onPressed: onAction, height: 44),
          ],
        ],
      ),
    );
  }
}

/// Skeleton list for loading states.
class AppLoadingList extends StatefulWidget {
  final int count;
  final String? message;
  const AppLoadingList({super.key, this.count = 3, this.message});
  @override
  State<AppLoadingList> createState() => _AppLoadingListState();
}

class _AppLoadingListState extends State<AppLoadingList> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _bar(double w, double h) => AnimatedBuilder(
        animation: _c,
        builder: (_, __) => FractionallySizedBox(
          widthFactor: w,
          child: Container(
            height: h,
            decoration: BoxDecoration(
              color: Color.lerp(AppColors.divider, AppColors.subtleLine, _c.value),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return AppBusyMarker(child: Column(
      children: [
        for (var i = 0; i < widget.count; i++) ...[
          AppCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _bar(0.55, 14), const SizedBox(height: 8), _bar(0.8, 12), const SizedBox(height: 8), _bar(0.35, 12),
            ]),
          ),
          const SizedBox(height: 12),
        ],
        if (widget.message != null) Text(widget.message!, style: AppUi.caption),
      ],
    ));
  }
}

enum InfoTone { info, success, warning, danger }

class AppInfoBanner extends StatelessWidget {
  final IconData icon;
  final String message;
  final InfoTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;
  const AppInfoBanner({super.key, required this.icon, required this.message, this.tone = InfoTone.info, this.actionLabel, this.onAction});
  @override
  Widget build(BuildContext context) {
    late Color bg, fg;
    switch (tone) {
      case InfoTone.info:
        bg = AppColors.infoBg; fg = AppColors.info; break;
      case InfoTone.success:
        bg = AppColors.successBg; fg = AppColors.success; break;
      case InfoTone.warning:
        bg = AppColors.warningBg; fg = AppColors.warning; break;
      case InfoTone.danger:
        bg = AppColors.errorBg; fg = AppColors.error; break;
    }
    final action = actionLabel == null
        ? null
        : GestureDetector(
            onTap: onAction,
            child: Text(actionLabel!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: fg)),
          );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      // owner (17 Oct): a long action beside the message squeezed it to one word per line on a
      // narrow phone — then the action goes under the message
      child: LayoutBuilder(builder: (context, box) {
        final below = action != null && (actionLabel!.length > 10 || box.maxWidth < 340);
        return Row(crossAxisAlignment: below ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
          Icon(icon, size: 17, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: below
                ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(message, style: TextStyle(fontSize: 12.5, color: fg)),
                    const SizedBox(height: 6),
                    action,
                  ])
                : Text(message, style: TextStyle(fontSize: 12.5, color: fg)),
          ),
          if (action != null && !below) ...[const SizedBox(width: 8), action],
        ]);
      }),
    );
  }
}

/// Monogram avatar used in lists.
class AppAvatar extends StatelessWidget {
  final String name;
  final double size;
  final bool dark;
  const AppAvatar({super.key, required this.name, this.size = 40, this.dark = false});
  @override
  Widget build(BuildContext context) {
    final parts = name.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    final initials = parts.isEmpty ? '?' : parts.take(2).map((e) => e[0].toUpperCase()).join();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: dark ? null : AppColors.tealSurface,
        gradient: dark ? AppColors.primaryButtonGradient : null,
        shape: BoxShape.circle,
      ),
      child: Text(initials,
          style: TextStyle(
              fontSize: math.max(11, size / 3), fontWeight: FontWeight.w800, color: dark ? Colors.white : AppColors.mintText)),
    );
  }
}

/// Standard dialog body: tinted icon, title, message, actions.
class AppDialog extends StatelessWidget {
  final IconData icon;
  final ChipTone tone;
  final String title;
  final String message;
  final List<Widget> actions;
  const AppDialog({super.key, required this.icon, this.tone = ChipTone.success, required this.title, required this.message, required this.actions});
  @override
  Widget build(BuildContext context) {
    final bg = {
      ChipTone.success: AppColors.tealSurface,
      ChipTone.warning: AppColors.warningBg,
      ChipTone.danger: AppColors.errorBg,
      ChipTone.info: AppColors.infoBg,
      ChipTone.neutral: AppColors.neutralBg,
    }[tone]!;
    final fg = {
      ChipTone.success: AppColors.tealLight,
      ChipTone.warning: AppColors.warning,
      ChipTone.danger: AppColors.error,
      ChipTone.info: AppColors.info,
      ChipTone.neutral: AppColors.textSecondary,
    }[tone]!;
    return Dialog(
      backgroundColor: AppColors.cardBg,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: AppColors.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconTile(icon: icon, color: fg, background: bg, size: 56),
          const SizedBox(height: 12),
          Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text(message, style: AppUi.caption.copyWith(fontSize: 13.5)),
          const SizedBox(height: 16),
          Row(children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: actions[i]),
            ],
          ]),
        ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// DateBlock — approved history-card date tile (day over month). Parses common
// date strings; falls back to an icon when the value isn't a date.
// ═══════════════════════════════════════════════════════════════════════════
class DateBlock extends StatelessWidget {
  final String date;
  final IconData fallbackIcon;
  final Color? _color;
  Color get color => _color ?? AppColors.tealLight;
  const DateBlock({super.key, required this.date, this.fallbackIcon = Icons.calendar_today_rounded, Color? color}) : _color = color;

  static const _months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

  static ({int day, int month})? parse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final iso = DateTime.tryParse(s);
    if (iso != null) return (day: iso.day, month: iso.month);
    final dmy = RegExp(r'^(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{2,4})').firstMatch(s);
    if (dmy != null) {
      final d = int.tryParse(dmy.group(1)!), m = int.tryParse(dmy.group(2)!);
      if (d != null && m != null && m >= 1 && m <= 12 && d >= 1 && d <= 31) return (day: d, month: m);
    }
    final ymd = RegExp(r'^(\d{4})[-/. ](\d{1,2})[-/. ](\d{1,2})').firstMatch(s);
    if (ymd != null) {
      final m = int.tryParse(ymd.group(2)!), d = int.tryParse(ymd.group(3)!);
      if (d != null && m != null && m >= 1 && m <= 12 && d >= 1 && d <= 31) return (day: d, month: m);
    }
    final named = RegExp(r'^(\d{1,2})\s+([A-Za-z]{3})').firstMatch(s);
    if (named != null) {
      final d = int.tryParse(named.group(1)!);
      final mi = _months.indexOf(named.group(2)!.toUpperCase());
      if (d != null && mi >= 0) return (day: d, month: mi + 1);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = parse(date);
    return Container(
      width: 48,
      height: 52,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.tealSurface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: p == null
          ? Icon(fallbackIcon, size: 20, color: color)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${p.day}',
                    style: AppUi.mono.copyWith(fontSize: 17, height: 1.05)),
                Text(_months[p.month - 1],
                    style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: AppColors.textSecondary)),
              ],
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// AuthHero — taller welcome banner for the sign-in flow (company code, sign in).
// Big app logo + name, step pill, title and subtitle, centred. The form card
// below lifts [AuthHero.overlap] px over its rounded edge.
// ═══════════════════════════════════════════════════════════════════════════
// PermissionReasons — short "why we need this" list for the permission screens.
// ═══════════════════════════════════════════════════════════════════════════
class PermissionReasons extends StatelessWidget {
  final List<(IconData, String)> items;
  const PermissionReasons({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.tealSurface.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            Row(children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(10)),
                child: Icon(items[i].$1, size: 16, color: AppColors.tealLight),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(items[i].$2,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
              ),
            ]),
          ],
        ],
      ),
    );
  }
}

/// v10.10 (run 1, P6): Android 15 draws every app edge to edge. On a screen whose banner scrolls
/// away, the content would then run under the clock and the white status-bar icons would vanish
/// on the white cards. This keeps a strip of the banner colour under the status bar.
class StatusBarScrim extends StatelessWidget {
  final Widget child;
  const StatusBarScrim({super.key, required this.child});
  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Stack(children: [
      Positioned.fill(child: child),
      if (top > 0)
        Positioned(
          left: 0, right: 0, top: 0, height: top,
          child: const IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(gradient: AppColors.brandGradient))),
        ),
    ]);
  }
}

/// Phase 1 (A32 test, 17 Oct): swallows every tap on the app for [d] — while a screen closes, a
/// fast second tap must not land on the screen underneath (Back and the menu share a corner).
void blockTapsBriefly(BuildContext context, [Duration d = const Duration(milliseconds: 450)]) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final entry = OverlayEntry(builder: (_) => const Positioned.fill(child: AbsorbPointer(child: SizedBox.expand())));
  overlay.insert(entry);
  Future.delayed(d, () {
    if (entry.mounted) entry.remove();
  });
}

/// Owner (17 Oct): "Last updated 03:02 PM" while the screen shows the copy saved on the phone
/// (WfReadCache) because the latest could not be loaded. Quiet, never an error.
/// Infinix offline test (30 Oct): the note shows THIS screen's oldest saved copy (its route, kept by
/// WfReadCache per read), not the last copy any read used.
class LastUpdatedNote extends StatefulWidget {
  const LastUpdatedNote({super.key});

  static String text(DateTime at, DateTime now) {
    final sameDay = at.year == now.year && at.month == now.month && at.day == now.day;
    return 'Last updated ${sameDay ? AppDateFmt.time(at) : AppDateFmt.dateTime(at)}';
  }

  @override
  State<LastUpdatedNote> createState() => _LastUpdatedNoteState();
}

class _LastUpdatedNoteState extends State<LastUpdatedNote> {
  // the route on top when this screen first builds — the same name its reads are filed under
  late final String _route = WfReadCache.routeNow();

  @override
  void initState() {
    super.initState();
    // A screen opened again starts without its old ages. Build 97 (METAX1, debug builds:
    // "setState() or markNeedsBuild() called during build", reported as critical): initState runs
    // inside a build, and the screen underneath has its own note listening to staleChanged. The
    // ages go now (this note builds without them); the other notes hear it after the frame.
    if (WfReadCache.resetRoute(_route, notify: false)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => WfReadCache.notifyChanged());
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: WfReadCache.staleChanged,
        builder: (_, __, ___) => WfReadCache.staleFor(_route) == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Row(children: [
                  Icon(Icons.history_rounded, size: 14, color: AppColors.textMuted),
                  const SizedBox(width: 6),
                  Expanded(child: Text(LastUpdatedNote.text(WfReadCache.staleFor(_route)!, DateTime.now()), style: TextStyle(fontSize: 12, color: AppColors.textMuted))),
                ]),
              ),
      );
}

/// Owner (17 Oct): what a screen shows when it has NEVER had its data on this phone and cannot
/// load it now (offline, server down, any passing problem). Neutral — never an error.
/// With data saved before, the screen shows that copy instead (WfReadCache + LastUpdatedNote).
class AppNoDataYet extends StatelessWidget {
  final String what;   // "your attendance", "tasks" …
  final VoidCallback? onRefresh;
  const AppNoDataYet({super.key, this.what = 'this', this.onRefresh});

  @override
  Widget build(BuildContext context) => AppEmptyState(
        icon: Icons.cloud_sync_outlined,
        title: 'Nothing to show yet',
        message: 'We’ll show $what here as soon as the phone is connected.',
        actionLabel: onRefresh == null ? null : 'Refresh',
        actionIcon: onRefresh == null ? null : Icons.refresh_rounded,
        onAction: onRefresh == null ? null : () => _refresh(onRefresh!),
      );

  /// Build 97 (A16 23 Nov, offline): Refresh with no network gave no sign at all (people tap again
  /// and again). A quiet note says it is still offline; the refresh runs anyway.
  static Future<void> _refresh(VoidCallback refresh) async {
    refresh();
    try {
      final r = await WfNet.check().timeout(const Duration(seconds: 2));
      if (r.isEmpty || r.every((x) => x == ConnectivityResult.none)) {
        AppToast.getSnackbar('Still offline', 'This will load by itself once the phone is connected.',
            snackPosition: SnackPosition.BOTTOM, duration: const Duration(seconds: 3));
      }
    } catch (_) {}
  }
}

/// Owner (17 Oct): "UI should auto fit in all types of phones". A grid whose rows are as tall as
/// their tallest tile's CONTENT — never sized from the screen width (a width-based aspect ratio cut
/// labels off on a 360 dp Tecno). Tiles in a row share one height. For small grids (hubs, menus).
class AppGrid extends StatelessWidget {
  final int columns;
  final double spacing, runSpacing;
  final List<Widget> children;
  const AppGrid({super.key, this.columns = 2, this.spacing = 12, double? runSpacing, required this.children})
      : runSpacing = runSpacing ?? spacing;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i += columns) {
      final cells = <Widget>[];
      for (var j = 0; j < columns; j++) {
        if (j > 0) cells.add(SizedBox(width: spacing));
        cells.add(Expanded(child: i + j < children.length ? children[i + j] : const SizedBox.shrink()));
      }
      if (rows.isNotEmpty) rows.add(SizedBox(height: runSpacing));
      rows.add(IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: cells)));
    }
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }
}
