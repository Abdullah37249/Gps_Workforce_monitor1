// ═══════════════════════════════════════════════════════════════════════════
// hd_signature_pad.dart — the customer signs on the phone at a field job check-out
// (v10.10, HD 3, MOBILE_API §26.8). Drawn with a CustomPainter; exported as a PNG on a white
// background (≤ 2 MB — the server's limit for kind helpdesk_signature).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../AppColors.dart';
import '../../ui/app_ui.dart';

/// The strokes drawn so far (each stroke = the points of one finger move).
class HdSignatureController extends ChangeNotifier {
  final List<List<Offset>> strokes = [];

  bool get isEmpty => strokes.every((s) => s.isEmpty);

  /// A real signature, not a tap: at least [minPoints] points in all.
  bool hasSignature({int minPoints = 8}) => strokes.fold<int>(0, (n, s) => n + s.length) >= minPoints;

  void start(Offset p) { strokes.add([p]); notifyListeners(); }
  void add(Offset p) { if (strokes.isNotEmpty) { strokes.last.add(p); notifyListeners(); } }
  void clear() { strokes.clear(); notifyListeners(); }
}

/// Paints [strokes] (black ink); the background is drawn by the caller.
void hdPaintStrokes(Canvas canvas, List<List<Offset>> strokes, {double width = 3}) {
  final paint = Paint()
    ..color = Colors.black
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;
  for (final s in strokes) {
    if (s.length == 1) {
      canvas.drawCircle(s.first, width / 2, paint..style = PaintingStyle.fill);
      paint.style = PaintingStyle.stroke;
      continue;
    }
    final path = Path()..moveTo(s.first.dx, s.first.dy);
    for (final p in s.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(path, paint);
  }
}

/// The signature as a PNG on white, scaled so the longest side is at most [maxSide] px.
/// Null when nothing was drawn.
Future<Uint8List?> hdSignaturePng(List<List<Offset>> strokes, Size size, {double maxSide = 1000}) async {
  if (strokes.every((s) => s.isEmpty) || size.isEmpty) return null;
  final scale = (maxSide / (size.width > size.height ? size.width : size.height)).clamp(0.1, 3.0);
  final w = (size.width * scale).round(), h = (size.height * scale).round();
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = Colors.white);
  c.scale(scale);
  hdPaintStrokes(c, strokes, width: 3);
  final img = await rec.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return bytes?.buffer.asUint8List();
}

class HdSignaturePad extends StatefulWidget {
  final HdSignatureController controller;
  final double height;
  const HdSignaturePad({super.key, required this.controller, this.height = 200});

  @override
  State<HdSignaturePad> createState() => HdSignaturePadState();
}

class HdSignaturePadState extends State<HdSignaturePad> {
  Size _size = Size.zero;

  /// The size the customer drew on (for [hdSignaturePng]).
  Size get size => _size;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (_, c) {
        _size = Size(c.maxWidth, widget.height);
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Container(
            height: widget.height,
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: AppColors.tealTint, width: 1.5),
                borderRadius: BorderRadius.circular(12)),
            // drawing from raw pointer events. v10.10 (run 1, H8): an eager recognizer claims every
            // touch on the pad at once, so the page never scrolls under a stroke (the drag handlers
            // used before lost the first stroke to the page when the pad was partly off screen)
            child: Listener(
              onPointerDown: (e) => widget.controller.start(e.localPosition),
              onPointerMove: (e) {
                final p = e.localPosition;
                if (p.dx >= 0 && p.dy >= 0 && p.dx <= _size.width && p.dy <= _size.height) widget.controller.add(p);
              },
              child: RawGestureDetector(
              gestures: {
                EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(EagerGestureRecognizer.new, (_) {}),
              },
              child: AnimatedBuilder(
                animation: widget.controller,
                builder: (_, __) => CustomPaint(
                  size: Size(c.maxWidth, widget.height),
                  painter: _SignaturePainter(widget.controller.strokes),
                  child: widget.controller.isEmpty
                      ? Center(child: Text('Customer signs here', style: TextStyle(color: Colors.grey.shade500, fontSize: 13)))
                      : null,
                ),
              ),
              ),
            ),
          ),
        );
      }),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          onPressed: widget.controller.clear,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text('Clear', style: AppUi.caption.copyWith(fontWeight: FontWeight.w700)),
        ),
      ),
    ]);
  }
}

class _SignaturePainter extends CustomPainter {
  final List<List<Offset>> strokes;
  _SignaturePainter(this.strokes);
  @override
  void paint(Canvas canvas, Size size) => hdPaintStrokes(canvas, strokes);
  @override
  bool shouldRepaint(covariant _SignaturePainter old) => true;
}
