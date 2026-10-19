// ═══════════════════════════════════════════════════════════════════════════
// auth_flow.dart — "Live Radar" look for the sign-in flow
// (company code → location → camera → notifications → sign in).
//
//   • AuthBackdrop — full-screen deep-green night map: dotted grid, radar rings,
//     a slow sweep and location blips that light up as it passes; the app logo
//     glows at the radar centre.
//   • AuthHero     — wordmark, the GPS-route stepper (waypoints joined by a
//     dashed path) and the screen title, on the dark map.
//
// Presentation only — no business logic.
// ═══════════════════════════════════════════════════════════════════════════
import '../Services/wf_server.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../AppColors.dart';

const _mint = Color(0xFF8FE3C6);
const _mintDeep = Color(0xFF3DAF93);

/// Radar centre, shared by the painter and the logo so they line up.
Offset _radarCentre(Size size, double top) => Offset(size.width - 78, top + 74);

class AuthBackdrop extends StatefulWidget {
  final Widget child;
  const AuthBackdrop({super.key, required this.child});

  @override
  State<AuthBackdrop> createState() => _AuthBackdropState();
}

class _AuthBackdropState extends State<AuthBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _sweep =
      AnimationController(vsync: this, duration: const Duration(seconds: 5))..repeat();

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final centre = _radarCentre(mq.size, mq.padding.top);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
      child: Stack(
        children: [
          // Night-map gradient
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF0A5F4D), Color(0xFF084A3D), Color(0xFF06332B)], // starts at the splash colour
                  stops: [0.0, 0.45, 1.0],
                ),
              ),
            ),
          ),
          // Grid, rings, sweep, blips
          Positioned.fill(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _sweep,
                builder: (_, __) => CustomPaint(painter: _RadarPainter(centre: centre, t: _sweep.value)),
              ),
            ),
          ),
          // App logo glowing at the radar centre
          Positioned(
            left: centre.dx - 38,
            top: centre.dy - 38,
            child: IgnorePointer(
              // Keyboard open → the title moves up into this corner; fade the logo out.
              child: AnimatedOpacity(
                opacity: View.of(context).viewInsets.bottom > 0 ? 0 : 1,
                duration: const Duration(milliseconds: 180),
                child: Container(
                width: 76,
                height: 76,
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  // owner (19 Oct): the DEV app's tile matches its launcher icon (light orange + DEV band)
                  color: WfServer.isDevelopment ? const Color(0xFFFFE0B2) : Colors.white,
                  borderRadius: BorderRadius.circular(22), // same tile as the splash logo
                  border: Border.all(color: _mint, width: 2),
                  boxShadow: [
                    BoxShadow(color: _mint.withValues(alpha: 0.45), blurRadius: 28, spreadRadius: 2),
                  ],
                ),
                child: Image.asset(WfServer.isDevelopment ? 'assets/images/applogo_dev.png' : 'assets/images/applogo.png', fit: BoxFit.contain),
              ),
              ),
            ),
          ),
          Positioned.fill(child: widget.child),
        ],
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final Offset centre;
  final double t; // 0..1 sweep progress
  _RadarPainter({required this.centre, required this.t});

  static const _blips = [
    Offset(-120, 40), Offset(-60, -38), Offset(48, 96), Offset(-170, 130), Offset(-24, 160),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    // Dotted map grid
    final dot = Paint()..color = Colors.white.withValues(alpha: 0.05);
    for (double y = 12; y < size.height; y += 22) {
      for (double x = 12; x < size.width; x += 22) {
        canvas.drawCircle(Offset(x, y), 1.0, dot);
      }
    }

    // Rings
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = Colors.white.withValues(alpha: 0.08);
    for (final r in const [52.0, 96.0, 140.0, 184.0, 228.0]) {
      canvas.drawCircle(centre, r, ring);
    }
    // Cross-hair
    final hair = Paint()
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: 0.05);
    canvas.drawLine(Offset(centre.dx - 228, centre.dy), Offset(centre.dx + 228, centre.dy), hair);
    canvas.drawLine(Offset(centre.dx, centre.dy - 228), Offset(centre.dx, centre.dy + 228), hair);

    // Sweep wedge
    final angle = t * 2 * math.pi;
    final rect = Rect.fromCircle(center: centre, radius: 228);
    final sweep = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: 2 * math.pi,
        colors: [_mint.withValues(alpha: 0.0), _mint.withValues(alpha: 0.0), _mint.withValues(alpha: 0.22)],
        stops: const [0.0, 0.82, 1.0],
        transform: GradientRotation(angle - 2 * math.pi),
      ).createShader(rect);
    canvas.drawCircle(centre, 228, sweep);

    // Blips light up as the sweep passes, then fade
    for (final b in _blips) {
      final p = centre + b;
      var a = math.atan2(b.dy, b.dx);
      if (a < 0) a += 2 * math.pi;
      var since = angle - a;
      if (since < 0) since += 2 * math.pi;
      final glow = (1 - since / (math.pi * 0.9)).clamp(0.0, 1.0);
      canvas.drawCircle(p, 7, Paint()..color = _mint.withValues(alpha: 0.18 * glow));
      canvas.drawCircle(p, 2.6, Paint()..color = _mint.withValues(alpha: 0.25 + 0.65 * glow));
    }
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) => old.t != t || old.centre != centre;
}

/// Wordmark, GPS-route stepper and title — sits on [AuthBackdrop].
class AuthHero extends StatefulWidget {
  /// 0 Company · 1 Location · 2 Camera · 3 Alerts · 4 Sign in
  final int stepIndex;
  final String title;
  final String subtitle;
  const AuthHero({super.key, required this.stepIndex, required this.title, required this.subtitle});

  static const steps = ['Company', 'Location', 'Camera', 'Alerts', 'Sign in'];
  static const double gap = 18; // space between hero and the form card

  @override
  State<AuthHero> createState() => _AuthHeroState();
}

// Stateful only to rebuild when the keyboard opens/closes (didChangeMetrics):
// nothing above it rebuilds on that, because the Scaffold hides the insets.
class _AuthHeroState extends State<AuthHero> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final stepIndex = widget.stepIndex, title = widget.title, subtitle = widget.subtitle;
    final mq = MediaQuery.of(context);
    // Keyboard open → keep the form in view. Read the raw view insets: the Scaffold
    // strips viewInsets from its body's MediaQuery, so mq.viewInsets is always 0 here.
    final compact = View.of(context).viewInsets.bottom > 0;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, mq.padding.top + 18, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Wordmark
          Row(children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: _mint.withValues(alpha: 0.6), blurRadius: 8)],
              ),
            ),
            const SizedBox(width: 8),
            Text('GPS WORKFORCE MONITOR',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.6)),
          ]),
          SizedBox(height: compact ? 14 : 92),
          if (!compact) ...[
            _RouteStepper(index: stepIndex),
            const SizedBox(height: 22),
          ],
          Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Colors.white, fontSize: 27, fontWeight: FontWeight.w800, letterSpacing: -0.6, height: 1.1)),
          const SizedBox(height: 6),
          Text(subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 13.5, height: 1.4)),
        ],
      ),
    );
  }
}

/// Waypoints joined by a dashed route: done = mint, current = glowing, next = hollow.
class _RouteStepper extends StatelessWidget {
  final int index;
  const _RouteStepper({required this.index});

  @override
  Widget build(BuildContext context) {
    final n = AuthHero.steps.length;
    return Column(children: [
      SizedBox(
        height: 22,
        child: CustomPaint(
          painter: _RoutePainter(index: index, count: n),
          child: const SizedBox.expand(),
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        for (var i = 0; i < n; i++)
          Expanded(
            child: Text(AuthHero.steps[i],
                textAlign: i == 0 ? TextAlign.left : (i == n - 1 ? TextAlign.right : TextAlign.center),
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: i == index ? FontWeight.w800 : FontWeight.w600,
                  letterSpacing: 0.2,
                  color: i == index
                      ? _mint
                      : (i < index ? Colors.white.withValues(alpha: 0.75) : Colors.white.withValues(alpha: 0.4)),
                )),
          ),
      ]),
    ]);
  }
}

class _RoutePainter extends CustomPainter {
  final int index;
  final int count;
  _RoutePainter({required this.index, required this.count});

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    // Waypoint x positions match the labels: first left-aligned, last right-aligned.
    final cell = size.width / count;
    double xOf(int i) => i == 0 ? 7 : (i == count - 1 ? size.width - 7 : cell * i + cell / 2);

    // Dashed route; travelled part solid mint
    for (var i = 0; i < count - 1; i++) {
      final a = xOf(i) + 8, b = xOf(i + 1) - 8;
      final done = i < index;
      final p = Paint()
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..color = done ? _mintDeep : Colors.white.withValues(alpha: 0.25);
      if (done) {
        canvas.drawLine(Offset(a, y), Offset(b, y), p);
      } else {
        for (double x = a; x < b; x += 7) {
          canvas.drawLine(Offset(x, y), Offset(math.min(x + 3, b), y), p);
        }
      }
    }

    for (var i = 0; i < count; i++) {
      final c = Offset(xOf(i), y);
      if (i < index) {
        canvas.drawCircle(c, 6, Paint()..color = _mintDeep);
        final tick = Paint()
          ..color = Colors.white
          ..strokeWidth = 1.6
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        final path = Path()
          ..moveTo(c.dx - 2.6, c.dy + 0.2)
          ..lineTo(c.dx - 0.6, c.dy + 2.2)
          ..lineTo(c.dx + 2.8, c.dy - 1.8);
        canvas.drawPath(path, tick);
      } else if (i == index) {
        canvas.drawCircle(c, 11, Paint()..color = _mint.withValues(alpha: 0.22));
        canvas.drawCircle(c, 6.5, Paint()..color = _mint);
        canvas.drawCircle(c, 2.6, Paint()..color = AppColors.bannerEnd);
      } else {
        canvas.drawCircle(
            c,
            5,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6
              ..color = Colors.white.withValues(alpha: 0.4));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RoutePainter old) => old.index != index;
}
