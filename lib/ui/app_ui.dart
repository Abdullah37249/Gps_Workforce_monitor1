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
import 'package:flutter/material.dart';
import '../AppColors.dart';

// ── Tokens ──────────────────────────────────────────────────────────────────
class AppUi {
  AppUi._();
  static const double bannerHeight = 208;
  static const double overlap = 36;
  static const double gutter = 16;
  static const double rCard = 18;
  static const double rInput = 14;
  static const double rButton = 16;
  static const double rSheet = 28;

  static const TextStyle eyebrow = TextStyle(
      fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.3, color: AppColors.bannerEyebrow);
  static const TextStyle bannerTitle = TextStyle(
      fontSize: 23, fontWeight: FontWeight.w800, letterSpacing: -0.4, height: 1.15, color: Colors.white);
  static const TextStyle bannerSub = TextStyle(fontSize: 13, color: Color(0xC7FFFFFF));
  static const TextStyle title = TextStyle(
      fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary);
  static const TextStyle body = TextStyle(fontSize: 14, color: AppColors.textPrimary);
  static const TextStyle caption = TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.textSecondary);
  static const TextStyle overline = TextStyle(
      fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.0, color: AppColors.textSecondary);
  static const TextStyle mono = TextStyle(
      fontFeatures: [FontFeature.tabularFigures()], fontWeight: FontWeight.w700, color: AppColors.textPrimary);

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

  const AppBanner({
    super.key,
    required this.title,
    required this.eyebrow,
    this.subtitle,
    this.leading,
    this.action,
    this.width,
  });

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Container(
      width: width ?? double.infinity,
      height: AppUi.bannerHeight + top,
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(32)),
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
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(32)),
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
            Padding(
              padding: EdgeInsets.fromLTRB(18, top + 14, 18, 50),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 44,
                    child: Row(
                      children: [
                        leading ?? const SizedBox(width: 44),
                        const Spacer(),
                        if (action != null) action!,
                      ],
                    ),
                  ),
                  const Spacer(),
                  Text(eyebrow.toUpperCase(), style: AppUi.eyebrow, maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Text(title, style: AppUi.bannerTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 3),
                  Text(subtitle ?? '', style: AppUi.bannerSub, maxLines: 1, overflow: TextOverflow.ellipsis),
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
        onTap: onTap ?? () => Navigator.of(context).maybePop(),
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
          Expanded(
            child: Transform.translate(
              offset: const Offset(0, -AppUi.overlap),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 0),
                child: content,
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
        boxShadow: lifted ? AppUi.liftShadow : null,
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
                width: 22, height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: AppColors.tealSurface, borderRadius: BorderRadius.circular(7)),
                child: Text('$number',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.tealLight)),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(child: Text(title, style: AppUi.title.copyWith(fontSize: 14))),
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
                    : const BoxDecoration(border: Border(left: BorderSide(color: Color(0xFFEDF1EF)))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(items[i].value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppUi.mono.copyWith(fontSize: 18, color: items[i].color ?? AppColors.textPrimary)),
                    const SizedBox(height: 2),
                    Text(items[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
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
        bg = AppColors.warningBg; fg = const Color(0xFF8A4204); break;
      case ChipTone.danger:
        bg = AppColors.errorBg; fg = const Color(0xFF9C1717); break;
      case ChipTone.info:
        bg = AppColors.infoBg; fg = AppColors.info; break;
      case ChipTone.neutral:
        bg = AppColors.neutralBg; fg = const Color(0xFF3F4F4A); break;
    }
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 9),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 5)],
        Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
      ]),
    );
  }
}

/// Rounded tinted icon tile.
class IconTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color background;
  final double size;
  const IconTile({
    super.key,
    required this.icon,
    this.color = AppColors.tealLight,
    this.background = AppColors.tealSurface,
    this.size = 40,
  });
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(size * 0.3)),
        child: Icon(icon, color: color, size: size * 0.5),
      );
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
        bg = Colors.white; fg = AppColors.textPrimary; side = const BorderSide(color: AppColors.border); break;
      case AppButtonKind.danger:
        bg = AppColors.error; fg = Colors.white; break;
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
          onTap: enabled ? widget.onPressed : null,
          child: Container(
            height: widget.height,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(AppUi.rButton),
              border: side == BorderSide.none ? null : Border.fromBorderSide(side),
              boxShadow: widget.kind == AppButtonKind.primary && enabled
                  ? [BoxShadow(color: AppColors.tealLight.withValues(alpha: 0.45), blurRadius: 22, spreadRadius: -12, offset: const Offset(0, 10))]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.loading)
                  SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                else if (widget.icon != null)
                  Icon(widget.icon, color: fg, size: 19),
                if (widget.loading || widget.icon != null) const SizedBox(width: 8),
                Flexible(
                  child: Text(widget.label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700)),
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
        color: Colors.white,
        border: const Border(top: BorderSide(color: AppColors.divider)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 24, offset: const Offset(0, -8))],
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
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
        boxShadow: lifted ? AppUi.liftShadow : null,
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  height: 40,
                  decoration: BoxDecoration(
                    color: i == index ? AppColors.tealLight : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (icons != null && i < icons!.length) ...[
                        Icon(icons![i], size: 15, color: i == index ? Colors.white : const Color(0xFF44544F)),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(labels[i],
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: i == index ? Colors.white : const Color(0xFF44544F),
                            )),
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
      child: Row(children: [
        for (var i = 0; i < labels.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: GestureDetector(
              onTap: () => onChanged(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: i == index ? AppColors.infoBg : Colors.white,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: i == index ? const Color(0xFFBFD0F5) : AppColors.divider),
                ),
                child: Text(labels[i],
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: i == index ? AppColors.info : const Color(0xFF3F4F4A))),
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
            width: 72, height: 72,
            decoration: BoxDecoration(color: AppColors.neutralBg, borderRadius: BorderRadius.circular(24)),
            child: Icon(icon, size: 30, color: const Color(0xFF3F4F4A)),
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
              color: Color.lerp(const Color(0xFFE3E8E6), const Color(0xFFEFF2F1), _c.value),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Column(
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
    );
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
        bg = AppColors.warningBg; fg = const Color(0xFF8A4204); break;
      case InfoTone.danger:
        bg = AppColors.errorBg; fg = const Color(0xFF7A1414); break;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Icon(icon, size: 17, color: fg),
        const SizedBox(width: 10),
        Expanded(child: Text(message, style: TextStyle(fontSize: 12.5, color: fg))),
        if (actionLabel != null)
          GestureDetector(
            onTap: onAction,
            child: Text(actionLabel!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: fg)),
          ),
      ]),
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
        color: dark ? AppColors.tealLight : AppColors.neutralBg,
        borderRadius: BorderRadius.circular(size / 3),
      ),
      child: Text(initials,
          style: TextStyle(
              fontSize: math.max(11, size / 3), fontWeight: FontWeight.w800, color: dark ? Colors.white : AppColors.textPrimary)),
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
      ChipTone.warning: const Color(0xFF9A4A06),
      ChipTone.danger: const Color(0xFFA31B1B),
      ChipTone.info: AppColors.info,
      ChipTone.neutral: const Color(0xFF3F4F4A),
    }[tone]!;
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconTile(icon: icon, color: fg, background: bg, size: 56),
          const SizedBox(height: 12),
          Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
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
  final Color color;
  const DateBlock({super.key, required this.date, this.fallbackIcon = Icons.calendar_today_rounded, this.color = AppColors.tealLight});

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
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.divider),
      ),
      child: p == null
          ? Icon(fallbackIcon, size: 20, color: color)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${p.day}',
                    style: AppUi.mono.copyWith(fontSize: 17, height: 1.05)),
                Text(_months[p.month - 1],
                    style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: AppColors.textSecondary)),
              ],
            ),
    );
  }
}
