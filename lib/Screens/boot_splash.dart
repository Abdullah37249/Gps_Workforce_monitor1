import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Branded launch + loading screen shown while `main()` prepares the app.
///
/// Android's own splash (brand teal + white logo tile, res/drawable-*/splash_*)
/// can only show a colour and an icon. This screen's first frame is identical
/// to it — same teal, same tile, same place — so the hand-off is invisible and
/// the user sees ONE splash that comes alive: a GPS "radar" pulse behind the
/// logo, the name, a slim progress line with the real start-up steps, and the
/// maker line. Only cheap animations (fade/slide/one CustomPaint) are used.
/// MainActivity holds the native splash until this screen has drawn, so there
/// is no black frame in between.
///
/// Usage from `main()`:
///   BootSplash.show();                       // right after ensureInitialized()
///   BootSplash.step(0.4, 'Loading your settings…');
///   await BootSplash.finish();               // just before runApp(MyApp())
class BootSplash {
  BootSplash._();

  static final ValueNotifier<double> _progress = ValueNotifier<double>(0.05);
  static final ValueNotifier<String> _message = ValueNotifier<String>('Starting…');
  static final Stopwatch _shown = Stopwatch();

  /// Shortest time the screen stays up, so the entrance always completes.
  static const Duration _minVisible = Duration(milliseconds: 1800);

  static void show() {
    _shown
      ..reset()
      ..start();
    // Hold the first frame until the logo is decoded, so it never shows an empty tile.
    WidgetsBinding.instance.deferFirstFrame();
    _firstFrameHeld = true;
    Timer(const Duration(seconds: 2), _allowFirstFrame); // safety
    runApp(const _BootSplashApp());
  }

  static bool _firstFrameHeld = false;

  static void _allowFirstFrame() {
    if (!_firstFrameHeld) return;
    _firstFrameHeld = false;
    WidgetsBinding.instance.allowFirstFrame();
  }

  static void step(double progress, String message) {
    if (progress > _progress.value) _progress.value = progress.clamp(0.0, 1.0);
    _message.value = message;
  }

  /// Completes the progress line, then returns once the screen has been
  /// visible long enough to read as intentional.
  static Future<void> finish() async {
    step(1.0, 'Ready');
    final left = _minVisible - _shown.elapsed;
    await Future.delayed(left > const Duration(milliseconds: 450) ? left : const Duration(milliseconds: 450));
  }
}

// Brand palette (AppColors teal family).
const Color _bg = Color(0xFF0A5F4D); // == native splash colour (res/values/colors.xml)
const Color _accent = Color(0xFF5EE0B5);

/// Logo tile — must match res/drawable-*/splash_tile.png (124dp, radius 32, padding 14).
const double _tile = 124;

class _BootSplashApp extends StatelessWidget {
  const _BootSplashApp();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'GPS Workforce Monitor',
      color: _bg,
      home: _BootSplashScreen(),
    );
  }
}

class _BootSplashScreen extends StatefulWidget {
  const _BootSplashScreen();

  @override
  State<_BootSplashScreen> createState() => _BootSplashScreenState();
}

class _BootSplashScreenState extends State<_BootSplashScreen> with TickerProviderStateMixin {
  late final AnimationController _intro =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1000));
  late final AnimationController _radar =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1200)); // == native icon loop

  late final Animation<double> _shadow = CurvedAnimation(parent: _intro, curve: const Interval(0.0, 0.5, curve: Curves.easeOut));
  late final Animation<double> _rings = CurvedAnimation(parent: _intro, curve: const Interval(0.1, 0.6, curve: Curves.easeOut));
  late final Animation<double> _name = CurvedAnimation(parent: _intro, curve: const Interval(0.15, 0.7, curve: Curves.easeOutCubic));
  late final Animation<double> _footer = CurvedAnimation(parent: _intro, curve: const Interval(0.4, 1.0, curve: Curves.easeOut));
  late final Animation<Offset> _nameSlide = Tween(begin: const Offset(0, 0.3), end: Offset.zero).animate(_name);
  late final Animation<Offset> _footerSlide = Tween(begin: const Offset(0, 0.15), end: Offset.zero).animate(_footer);

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: _bg,
      systemNavigationBarIconBrightness: Brightness.light,
    ));
    // First frame = the native splash exactly. The pulse continues at once; the
    // rest starts once Android has handed over (MainActivity removes its splash
    // ~120ms after this frame), so it fades in fully on screen.
    _radar.repeat();
    Future.delayed(const Duration(milliseconds: 200), () {
      if (mounted) _intro.forward();
    });
  }

  bool _precached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_precached) return;
    _precached = true;
    precacheImage(const AssetImage('assets/images/splash_logo.png'), context)
        .whenComplete(BootSplash._allowFirstFrame);
  }

  @override
  void dispose() {
    _intro.dispose();
    _radar.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // GPS radar pulse behind the logo.
          Center(
            child: RepaintBoundary(
              child: CustomPaint(
                size: const Size.square(340),
                painter: _RadarPainter(_radar, _rings),
              ),
            ),
          ),
          // Logo tile: exactly screen-centred, like the native splash icon — it never moves.
          Center(
            child: Stack(
              alignment: Alignment.center,
              children: [
                FadeTransition(
                  opacity: _shadow,
                  child: Container(
                    width: _tile,
                    height: _tile,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(32),
                      boxShadow: const [
                        BoxShadow(color: Color(0x40000000), blurRadius: 30, offset: Offset(0, 14)),
                      ],
                    ),
                  ),
                ),
                Container(
                  width: _tile,
                  height: _tile,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(32),
                  ),
                  child: Image.asset('assets/images/splash_logo.png',
                      filterQuality: FilterQuality.medium, gaplessPlayback: true),
                ),
              ],
            ),
          ),
          // Name, under the tile.
          Align(
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.only(top: _tile + 2 * 108),
              child: RepaintBoundary(
                child: FadeTransition(
                  opacity: _name,
                  child: SlideTransition(position: _nameSlide, child: const _Name()),
                ),
              ),
            ),
          ),
          // Progress + maker, at the bottom.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 30),
                child: RepaintBoundary(
                  child: FadeTransition(
                    opacity: _footer,
                    child: SlideTransition(position: _footerSlide, child: const _Footer()),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// GPS "radar" pulse: two rings leaving the logo half a period apart. It starts
/// exactly like the native animated splash icon (res/drawable/splash_icon_animated:
/// radius 66→94dp, 1.2s, easeOut, 2dp mint stroke) and then widens as the
/// splash opens up, so the native part flows straight into this one.
class _RadarPainter extends CustomPainter {
  _RadarPainter(this.t, this.open) : super(repaint: Listenable.merge([t, open]));
  final Animation<double> t;
  final Animation<double> open;

  static const double _start = 66;
  static const double _nativeEnd = 94;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final end = _nativeEnd + (size.width / 2 - _nativeEnd) * open.value;
    for (var k = 0; k < 2; k++) {
      final p = (t.value + k * 0.5) % 1.0;
      final e = 1 - (1 - p) * (1 - p);
      canvas.drawCircle(
        c,
        _start + (end - _start) * e,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = _accent.withValues(alpha: (1 - p) * 0.55),
      );
    }
  }

  @override
  bool shouldRepaint(_RadarPainter old) => false;
}

class _Name extends StatelessWidget {
  const _Name();

  @override
  Widget build(BuildContext context) {
    final line = Container(width: 18, height: 1.5, color: _accent.withValues(alpha: 0.7));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'GPS Workforce',
          style: TextStyle(
            color: Colors.white,
            fontSize: 28,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.4,
            height: 1.1,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            line,
            const SizedBox(width: 10),
            Text(
              'MONITOR',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.8),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 4,
              ),
            ),
            const SizedBox(width: 10),
            line,
          ],
        ),
        const SizedBox(height: 14),
        Text(
          'Smart attendance & field tracking',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.62),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer();

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _ProgressLine(),
        const SizedBox(height: 12),
        ValueListenableBuilder<String>(
          valueListenable: BootSplash._message,
          builder: (context, m, _) => AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            // Only the new step is laid out, so two messages never overlap.
            layoutBuilder: (current, previous) => current ?? const SizedBox.shrink(),
            child: Text(
              m,
              key: ValueKey(m),
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.72),
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
        const SizedBox(height: 34),
        Text(
          'from',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11.5, letterSpacing: 0.3),
        ),
        const SizedBox(height: 3),
        const Text(
          'MetaXperts',
          style: TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
          ),
        ),
      ],
    );
  }
}

class _ProgressLine extends StatelessWidget {
  const _ProgressLine();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 140,
      height: 3,
      child: ValueListenableBuilder<double>(
        valueListenable: BootSplash._progress,
        builder: (context, p, _) => TweenAnimationBuilder<double>(
          tween: Tween(end: p),
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOutCubic,
          builder: (context, v, _) => ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: v,
              minHeight: 3,
              backgroundColor: Colors.white.withValues(alpha: 0.16),
              valueColor: const AlwaysStoppedAnimation<Color>(_accent),
            ),
          ),
        ),
      ),
    );
  }
}
