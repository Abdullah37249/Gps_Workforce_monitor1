import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shows GPS accuracy while clocked in.
/// Returns [SizedBox.shrink] when not clocked in — zero overhead.
///
/// v10.10 (audit P1, battery): no GPS request of its own. It used to run a second high-accuracy
/// position stream (distanceFilter 0, a rebuild on every fix) next to the tracker. It now reads the
/// tracker's last good fix (`wf_last_fix`, written by LocationBulkTracker) every [pollEvery] while
/// it is on screen. The tracker itself is unchanged.
class LocationAccuracyIndicator extends StatefulWidget {
  final bool isClockedIn;

  const LocationAccuracyIndicator({
    super.key,
    required this.isClockedIn,
  });

  static const Duration pollEvery = Duration(seconds: 12);
  /// A fix older than this is "waiting for GPS" (the tracker only stores fixes within its limit).
  static const Duration staleAfter = Duration(minutes: 2);
  static const String prefLastFix = 'wf_last_fix';

  /// Pure: the accuracy (m) of the stored last fix, or null when missing, unreadable or stale.
  static double? accuracyOf(String? raw, DateTime now) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw) as Map;
      final at = DateTime.fromMillisecondsSinceEpoch((j['atMs'] as num).toInt());
      if (now.difference(at) > staleAfter) return null;
      final acc = (j['acc'] as num?)?.toDouble();
      return (acc == null || acc <= 0) ? null : acc;
    } catch (_) {
      return null;
    }
  }

  @override
  State<LocationAccuracyIndicator> createState() =>
      _LocationAccuracyIndicatorState();
}

class _LocationAccuracyIndicatorState extends State<LocationAccuracyIndicator>
    with SingleTickerProviderStateMixin {

  // ── State ───────────────────────────────────────────────────────────────────
  Timer? _poll;
  double? _accuracyMeters;
  bool _isAcquiring = true;
  bool _hasError    = false;

  // ── Pulse animation ─────────────────────────────────────────────────────────
  late AnimationController _pulseCtrl;
  late Animation<double>   _pulseAnim;

  // ── Design constants (matched to TimerCard theme) ────────────────────────────

  static const Color _clrExcellent = Color(0xFF6EE7B7); // green
  static const Color _clrGood      = Color(0xFF5EE0B5); // light green
  static const Color _clrFair      = Color(0xFFFCD34D); // amber
  static const Color _clrPoor      = Color(0xFFFF8A7A); // red
  static const Color _clrUnknown   = Color(0xFFB8D8CF); // muted teal

  // ══════════════════════════════════════════════════════════════════════════
  // LIFECYCLE
  // ══════════════════════════════════════════════════════════════════════════

  @override
  void initState() {
    super.initState();

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);

    _pulseAnim = Tween<double>(begin: 0.45, end: 1.0).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );

    if (widget.isClockedIn) _startTracking();
  }

  @override
  void didUpdateWidget(covariant LocationAccuracyIndicator old) {
    super.didUpdateWidget(old);
    if (widget.isClockedIn && !old.isClockedIn) {
      _startTracking();
    } else if (!widget.isClockedIn && old.isClockedIn) {
      _stopTracking();
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _stopTracking();
    super.dispose();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // LAST FIX (read only — the tracker owns GPS)
  // ══════════════════════════════════════════════════════════════════════════

  void _startTracking() {
    _poll?.cancel();
    _read();
    _poll = Timer.periodic(LocationAccuracyIndicator.pollEvery, (_) => _read());
  }

  Future<void> _read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();   // the tracker may write from the background isolate
      final acc = LocationAccuracyIndicator.accuracyOf(
          prefs.getString(LocationAccuracyIndicator.prefLastFix), DateTime.now());
      final serviceOn = acc != null || await Geolocator.isLocationServiceEnabled();
      if (!mounted) return;
      if (acc == _accuracyMeters && _hasError == !serviceOn && _isAcquiring == (acc == null && serviceOn)) return;
      setState(() {
        _accuracyMeters = acc;
        _hasError       = !serviceOn;
        _isAcquiring    = acc == null && serviceOn;
      });
    } catch (_) {
      // keep the last state
    }
  }

  void _stopTracking() {
    _poll?.cancel();
    _poll = null;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ACCURACY LEVEL HELPERS
  // ══════════════════════════════════════════════════════════════════════════

  _AccLevel get _level {
    final m = _accuracyMeters;
    if (m == null)  return _AccLevel.unknown;
    if (m <= 10)    return _AccLevel.excellent;
    if (m <= 25)    return _AccLevel.good;
    if (m <= 60)    return _AccLevel.fair;
    return           _AccLevel.poor;
  }

  Color _levelColor(_AccLevel l) {
    switch (l) {
      case _AccLevel.excellent: return _clrExcellent;
      case _AccLevel.good:      return _clrGood;
      case _AccLevel.fair:      return _clrFair;
      case _AccLevel.poor:      return _clrPoor;
      case _AccLevel.unknown:   return _clrUnknown;
    }
  }

  String _levelLabel(_AccLevel l) {
    switch (l) {
      case _AccLevel.excellent: return 'EXCELLENT';
      case _AccLevel.good:      return 'GOOD';
      case _AccLevel.fair:      return 'FAIR';
      case _AccLevel.poor:      return 'POOR';
      case _AccLevel.unknown:   return '';
    }
  }

  int _levelBars(_AccLevel l) {
    switch (l) {
      case _AccLevel.excellent: return 4;
      case _AccLevel.good:      return 3;
      case _AccLevel.fair:      return 2;
      case _AccLevel.poor:      return 1;
      case _AccLevel.unknown:   return 0;
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // BUILD
  // ══════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    if (!widget.isClockedIn) return const SizedBox.shrink();

    final lvl  = _level;
    final clr  = _levelColor(lvl);
    final bars = _levelBars(lvl);
    final lbl  = _levelLabel(lvl);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.10),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [

          // ── Signal Bars ────────────────────────────────────────────────
          _SignalBars(activeBars: bars, activeColor: clr),

          const SizedBox(width: 14),

          // ── Label + Value ──────────────────────────────────────────────
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [

                // Value row
                if (_hasError)
                  const Text(
                    'GPS unavailable',
                    style: TextStyle(
                      fontSize   : 15,
                      fontWeight : FontWeight.w700,
                      color      : Color(0xFFFFB4A8),
                    ),
                  )
                else if (_isAcquiring)
                  const Text(
                    'Acquiring signal…',
                    style: TextStyle(
                      fontSize   : 15,
                      fontWeight : FontWeight.w700,
                      color      : Colors.white,
                    ),
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [

                      // Meter value
                      Text(
                        '±${_accuracyMeters!.toStringAsFixed(1)} m',
                        style: const TextStyle(
                          fontSize     : 17,
                          fontWeight   : FontWeight.w700,
                          color        : Colors.white,
                          letterSpacing: 0.2,
                        ),
                      ),

                      const SizedBox(width: 10),

                      // Quality word
                      Text(
                        lbl,
                        style: TextStyle(
                          fontSize     : 13,
                          fontWeight   : FontWeight.w800,
                          color        : clr,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ],
                  ),

                const SizedBox(height: 2),

                // Caption (+ spinner while acquiring)
                Row(
                  children: [
                    Text(
                      _hasError
                          ? 'Turn on location to clock in'
                          : _isAcquiring
                              ? 'Finding your location'
                              : lbl.isEmpty ? 'Checking GPS accuracy' : 'GPS accuracy is ${lbl.toLowerCase()}',
                      style: TextStyle(
                        fontSize  : 13,
                        fontWeight: FontWeight.w500,
                        color     : Colors.white.withOpacity(0.8),
                      ),
                    ),
                    if (_isAcquiring) ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 10, height: 10,
                        child: CircularProgressIndicator(strokeWidth: 1.5, color: clr),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),

          // ── Live Pulse Dot ─────────────────────────────────────────────
          if (!_isAcquiring && !_hasError)
            AnimatedBuilder(
              animation: _pulseAnim,
              builder: (_, __) => Container(
                width: 7, height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: clr.withOpacity(_pulseAnim.value),
                  boxShadow: [
                    BoxShadow(
                      color     : clr.withOpacity(0.35 * _pulseAnim.value),
                      blurRadius: 6,
                      spreadRadius: 1,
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

// ══════════════════════════════════════════════════════════════════════════════
// ENUM
// ══════════════════════════════════════════════════════════════════════════════

enum _AccLevel { excellent, good, fair, poor, unknown }

// ══════════════════════════════════════════════════════════════════════════════
// SIGNAL BARS WIDGET
// ══════════════════════════════════════════════════════════════════════════════

class _SignalBars extends StatelessWidget {
  final int   activeBars;   // 0–4
  final Color activeColor;

  const _SignalBars({
    required this.activeBars,
    required this.activeColor,
  });

  @override
  Widget build(BuildContext context) {
    // Heights: 6, 10, 14, 18 px — shortest on left, tallest on right
    const heights = [8.0, 13.0, 18.0, 23.0];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: List.generate(4, (i) {
        final isActive = i < activeBars;
        return Padding(
          padding: EdgeInsets.only(right: i < 3 ? 2.5 : 0),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width : 5,
            height: heights[i],
            decoration: BoxDecoration(
              color: isActive
                  ? activeColor
                  : Colors.white.withOpacity(0.22), // inactive bar on the card
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        );
      }),
    );
  }
}
