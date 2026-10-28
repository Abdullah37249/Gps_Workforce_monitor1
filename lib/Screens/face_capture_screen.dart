// ══════════════════════════════════════════════════════════════════════════
// FaceCaptureScreen
// ──────────────────────────────────────────────────────────────────────────
// A full-screen, in-app selfie capture flow used for BOTH clock-in and
// clock-out. It replaces the old `image_picker` call (which just opened the
// phone's stock camera app) with a custom live preview that:
//
//   • Shows an oval "face guide" overlay (like a phone's Face Unlock screen).
//   • Runs live face detection (Google ML Kit) on the camera stream.
//   • Only lets the photo be taken once a single face is: detected, roughly
//     centered inside the oval, an acceptable distance from the camera, and
//     facing forward (not turned/tilted away).
//   • Auto-captures once that alignment is held steady for ~0.9s, with a
//     progress ring drawn around the oval — mirroring native face-unlock UX.
//   • Also exposes a manual "Capture manually" fallback (enabled once a
//     single face is detected) in case auto-detection struggles in poor
//     lighting, so the user is never completely stuck.
//
// Returns:
//   Navigator.pop(bytes)  → Uint8List of the captured JPEG when successful
//   Navigator.pop(null)   → user cancelled (tapped the close button)
//
// Dependencies (add to pubspec.yaml — not included in this trimmed lib/ zip):
//   camera: ^0.10.6                     (or latest 0.10.x/0.11.x)
//   google_mlkit_face_detection: ^0.11.0 (or latest)
//
// Android manifest: camera permission is assumed to already be granted
// earlier in the app's onboarding (see PermissionScreens/camera_screen.dart).
// iOS Info.plist: NSCameraUsageDescription must be present.
//
// NOTE ON COORDINATE MATH: ML Kit returns each face's bounding box in the
// *raw, unrotated* camera-buffer coordinate space, not the rotated/portrait
// space the preview is drawn in. Precisely re-mapping that box onto screen
// pixels needs per-device sensor-orientation handling. To avoid shipping
// fragile, untested rotation math, the alignment checks below are built only
// from ROTATION-INVARIANT quantities:
//   • face area ÷ image area           → distance from camera (near/far)
//   • |centerX/width  - 0.5|           → how far off-centre horizontally
//   • |centerY/height - 0.5|           → how far off-centre vertically
//   • head Euler yaw / roll            → whether the user is facing forward
// A 90°/270° rotation swaps which raw axis is "horizontal" vs "vertical" on
// screen, but centeredness (closeness to the frame's midpoint) is preserved
// per axis regardless of that swap, so "both axes within tolerance" stays
// correct without needing the exact rotation transform. The thresholds below
// are reasonable starting points — tune `_kMin/MaxFaceAreaRatio`,
// `_kMaxCenterDeviation`, `_kMaxYawDegrees`, `_kMaxRollDegrees` after testing
// on real target devices.
// ══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import '../Services/wf_usage.dart';
import '../Services/wf_permission_request.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import '../ui/secure_screen.dart';   // owner (19 Oct, MASVS): no screenshots here
import 'package:flutter/services.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:permission_handler/permission_handler.dart';

import '../AppColors.dart';

// ── Tunable alignment thresholds ────────────────────────────────────────
const double _kMinFaceAreaRatio = 0.08; // face too small in frame → "move closer"
const double _kMaxFaceAreaRatio = 0.45; // face too large in frame → "move back"
const double _kMaxCenterDeviation = 0.18; // 0..0.5 — how far off-centre is tolerated
const double _kMaxYawDegrees = 20.0; // left/right head turn tolerance
const double _kMaxRollDegrees = 20.0; // head tilt tolerance
const Duration _kHoldDuration = Duration(milliseconds: 900); // steady-hold time before auto-capture
const Duration _kMinFrameGap = Duration(milliseconds: 120); // throttle ML Kit calls

enum _FaceState {
  noFace,
  multipleFaces,
  tooFar,
  tooClose,
  notCentered,
  notFacingForward,
  aligned,
}

class FaceCaptureScreen extends StatefulWidget {
  /// Shown at the top of the screen — pass a different title for clock-out
  /// if you'd like the two flows to read differently.
  final String title;

  const FaceCaptureScreen({super.key, this.title = 'Face Verification'});

  @override
  State<FaceCaptureScreen> createState() => _FaceCaptureScreenState();
}

class _FaceCaptureScreenState extends State<FaceCaptureScreen>
    with WidgetsBindingObserver, SecureScreenMixin<FaceCaptureScreen> {
  CameraController? _controller;
  FaceDetector? _faceDetector;

  bool _cameraReady = false;
  bool _isDetecting = false;
  bool _isCapturing = false;
  bool _isDisposed = false;
  bool _permanentlyDenied = false;
  String? _errorMessage;
  DateTime _lastFrameAt = DateTime.fromMillisecondsSinceEpoch(0);

  _FaceState _faceState = _FaceState.noFace;
  DateTime? _alignedSince;
  double _holdProgress = 0.0;
  Timer? _progressTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _faceDetector = FaceDetector(
      options: FaceDetectorOptions(
        performanceMode: FaceDetectorMode.fast,
        enableClassification: false,
        enableLandmarks: false,
        enableContours: false,
        enableTracking: false,
        minFaceSize: 0.15,
      ),
    );
    _initCamera();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Audit 23 Oct (F6-01): release the camera when backgrounded and build a
    // fresh one on resume, so controllers are never leaked/overwritten.
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      if (_isCapturing) return;
      _releaseCamera();
    } else if (state == AppLifecycleState.resumed &&
        !_isCapturing &&
        !_isDisposed &&
        _controller == null) {
      _initCamera();
    }
  }

  // Audit 23 Oct (F6-01): stop the stream, dispose and null the controller.
  Future<void> _releaseCamera() async {
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    if (mounted) setState(() => _cameraReady = false);
    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {}
    try {
      await controller.dispose();
    } catch (_) {}
  }

  // Audit 23 Oct (F6-01): guards against two concurrent inits.
  bool _initInProgress = false;

  Future<void> _initCamera() async {
    if (_initInProgress || _isDisposed) return;
    _initInProgress = true;
    try {
      await _releaseCamera();

      // ── Check permission explicitly first ──────────────────────────────
      // Relying on the camera plugin to sort out permissions itself can be
      // inconsistent across devices/OEMs (it may silently fail, or re-prompt
      // even when already granted at the OS level). Checking status up front
      // — same pattern as PermissionScreens/camera_screen.dart — means we
      // only ever ask again when the OS says it's actually needed, and we
      // can tell the difference between "not asked yet", "denied", and
      // "permanently denied" so the right guidance is shown each time.
      _permanentlyDenied = false;
      PermissionStatus status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.requestOnce();
      }

      if (!status.isGranted) {
        if (mounted) {
          setState(() {
            _permanentlyDenied = status.isPermanentlyDenied;
            _errorMessage = status.isPermanentlyDenied
                ? 'Camera permission is turned off for this app. Please enable it from Settings to continue.'
                : 'Camera permission is required to take the attendance selfie.';
          });
        }
        return;
      }

      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (!mounted) return;   // v10.5: the screen may be closed by now
        setState(() => _errorMessage = 'No camera found on this device.');
        return;
      }

      final frontCamera = cameras.firstWhere(
            (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );

      final controller = CameraController(
        frontCamera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );

      await controller.initialize();
      if (_isDisposed || _controller != null) {
        await controller.dispose();
        return;
      }

      _controller = controller;
      await controller.startImageStream(_onCameraFrame);

      if (mounted) {
        setState(() {
          _cameraReady = true;
          _errorMessage = null;
        });
      }
    } catch (e) {
      debugPrint('❌ [FACE-CAPTURE] Camera init error: $e');
      if (mounted) {
        setState(() {
          _errorMessage =
          'Unable to access the camera. Please check camera permission and try again.';
        });
      }
    } finally {
      _initInProgress = false;
    }
  }

  Future<void> _stopStream() async {
    try {
      final controller = _controller;
      if (controller != null && controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {
      // Stream may already be stopped — safe to ignore.
    }
  }

  InputImageRotation _rotationForCamera(CameraDescription camera) {
    switch (camera.sensorOrientation) {
      case 90:
        return InputImageRotation.rotation90deg;
      case 180:
        return InputImageRotation.rotation180deg;
      case 270:
        return InputImageRotation.rotation270deg;
      default:
        return InputImageRotation.rotation0deg;
    }
  }

  void _onCameraFrame(CameraImage image) {
    if (_isDetecting || _isCapturing || _isDisposed || _controller == null) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastFrameAt) < _kMinFrameGap) return;
    _lastFrameAt = now;
    _isDetecting = true;
    _detectFace(image);
  }

  Future<void> _detectFace(CameraImage image) async {
    try {
      final inputImage = _buildInputImage(image);
      if (inputImage == null || _faceDetector == null) return;

      final faces = await _faceDetector!.processImage(inputImage);
      if (!mounted || _isDisposed) return;

      _evaluateFaces(
        faces,
        Size(image.width.toDouble(), image.height.toDouble()),
      );
    } catch (e) {
      debugPrint('⚠️ [FACE-CAPTURE] Detection error: $e');
    } finally {
      _isDetecting = false;
    }
  }

  InputImage? _buildInputImage(CameraImage image) {
    final camera = _controller?.description;
    if (camera == null || image.planes.isEmpty) return null;

    final rotation = _rotationForCamera(camera);
    final plane = image.planes.first;

    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: Platform.isAndroid
            ? InputImageFormat.nv21
            : InputImageFormat.bgra8888,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  static double _area(Face f) => f.boundingBox.width * f.boundingBox.height;

  void _evaluateFaces(List<Face> faces, Size imageSize) {
    if (_isCapturing) return;

    if (faces.isEmpty) {
      _updateState(_FaceState.noFace);
      return;
    }
    // Run 2 (F11): a framed portrait on the wall behind the employee counted as a second face.
    // Only faces at least a quarter the size of the biggest one count as another person.
    final main = faces.reduce((a, b) => _area(a) >= _area(b) ? a : b);
    if (faces.where((f) => !identical(f, main) && _area(f) >= _area(main) * 0.25).isNotEmpty) {
      _updateState(_FaceState.multipleFaces);
      return;
    }

    final imgW = imageSize.width;
    final imgH = imageSize.height;
    if (imgW <= 0 || imgH <= 0) return;

    final face = main;
    final box = face.boundingBox;

    // Distance check — rotation-invariant since area is unaffected by a
    // 90°/270° swap of width/height.
    final areaRatio = (box.width * box.height) / (imgW * imgH);
    if (areaRatio < _kMinFaceAreaRatio) {
      _updateState(_FaceState.tooFar);
      return;
    }
    if (areaRatio > _kMaxFaceAreaRatio) {
      _updateState(_FaceState.tooClose);
      return;
    }

    // Centering check — see the coordinate-math note at the top of this file.
    final centerXRatio = (box.left + box.width / 2) / imgW;
    final centerYRatio = (box.top + box.height / 2) / imgH;
    final devX = (centerXRatio - 0.5).abs();
    final devY = (centerYRatio - 0.5).abs();
    if (devX > _kMaxCenterDeviation || devY > _kMaxCenterDeviation) {
      _updateState(_FaceState.notCentered);
      return;
    }

    // Facing-forward check (yaw = left/right turn, roll = head tilt).
    final yaw = face.headEulerAngleY ?? 0;
    final roll = face.headEulerAngleZ ?? 0;
    if (yaw.abs() > _kMaxYawDegrees || roll.abs() > _kMaxRollDegrees) {
      _updateState(_FaceState.notFacingForward);
      return;
    }

    _updateState(_FaceState.aligned);
  }

  void _updateState(_FaceState state) {
    if (_isCapturing || _isDisposed) return;

    if (state == _FaceState.aligned) {
      if (_faceState != _FaceState.aligned) {
        _alignedSince = DateTime.now();
        _startProgressTimer();
      }
    } else {
      _alignedSince = null;
      _holdProgress = 0.0;
      _progressTimer?.cancel();
    }

    if (mounted && _faceState != state) {
      setState(() => _faceState = state);
    } else {
      _faceState = state;
    }
  }

  void _startProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (_alignedSince == null || _isCapturing || _isDisposed) {
        timer.cancel();
        return;
      }
      final elapsed = DateTime.now().difference(_alignedSince!);
      final progress =
      (elapsed.inMilliseconds / _kHoldDuration.inMilliseconds).clamp(0.0, 1.0);
      if (mounted) setState(() => _holdProgress = progress);
      if (progress >= 1.0) {
        timer.cancel();
        _captureNow();
      }
    });
  }

  Future<void> _captureNow() async {
    if (_isCapturing) return;
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;

    setState(() => _isCapturing = true);
    HapticFeedback.mediumImpact();

    try {
      await _stopStream();
      final XFile file = await controller.takePicture();
      final bytes = await file.readAsBytes();
      // owner (19 Oct, MASVS): the camera's plaintext JPEG is not left in the cache folder
      try { await File(file.path).delete(); } catch (_) {}
      if (!mounted) return;
      WfUsage.note('selfie_capture');   // Phase D (28 Oct)
      Navigator.of(context).pop<Uint8List>(bytes);
    } catch (e) {
      debugPrint('❌ [FACE-CAPTURE] takePicture error: $e');
      if (mounted) {
        setState(() {
          _isCapturing = false;
          _errorMessage = 'Could not capture the photo. Please try again.';
        });
      }
      try {
        await controller.startImageStream(_onCameraFrame);
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _progressTimer?.cancel();
    _stopStream();
    _controller?.dispose();
    _faceDetector?.close();
    super.dispose();
  }

  // ── UI helpers ──────────────────────────────────────────────────────────

  String get _statusMessage {
    switch (_faceState) {
      case _FaceState.noFace:
        return 'Position your face inside the oval';
      case _FaceState.multipleFaces:
        return 'Only one face should be in the frame';
      case _FaceState.tooFar:
        return 'Move closer';
      case _FaceState.tooClose:
        return 'Move back a little';
      case _FaceState.notCentered:
        return 'Center your face in the oval';
      case _FaceState.notFacingForward:
        return 'Look straight at the camera';
      case _FaceState.aligned:
        return _isCapturing ? 'Capturing…' : 'Hold still…';
    }
  }

  Color get _stateColor {
    switch (_faceState) {
      case _FaceState.aligned:
        return const Color(0xFF8FE3C6);
      case _FaceState.noFace:
      case _FaceState.multipleFaces:
        return Colors.white70;
      default:
        return AppColors.warning;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isCapturing,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildCameraPreview(),
            CustomPaint(
              size: Size.infinite,
              painter: _OvalOverlayPainter(
                borderColor: _stateColor,
                progress: _holdProgress,
                progressColor: const Color(0xFF3DAF93),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  _buildTopBar(),
                  const Spacer(),
                  _buildStatusPill(),
                  const SizedBox(height: 18),
                  _buildManualCaptureButton(),
                  const SizedBox(height: 24),
                ],
              ),
            ),
            if (_errorMessage != null) _buildErrorOverlay(),
            if (!_cameraReady && _errorMessage == null) _buildLoadingOverlay(),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraPreview() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const ColoredBox(color: Colors.black);
    }
    final previewSize = controller.value.previewSize;
    final w = previewSize?.height ?? 1;
    final h = previewSize?.width ?? 1;

    return Transform(
      alignment: Alignment.center,
      // Mirror horizontally so the preview feels like looking in a mirror,
      // same as a phone's native front-camera / face-unlock preview.
      transform: Matrix4.rotationY(math.pi),
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: w,
          height: h,
          child: CameraPreview(controller),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          _circleIconButton(
            icon: Icons.close_rounded,
            onTap: _isCapturing ? null : () => Navigator.of(context).pop(null),
          ),
          Expanded(
            child: Text(
              widget.title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 40), // balances the close button visually
        ],
      ),
    );
  }

  Widget _circleIconButton({required IconData icon, VoidCallback? onTap}) {
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.35),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }

  Widget _buildStatusPill() {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF083C32).withOpacity(0.72),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: _stateColor.withOpacity(0.6), width: 1.2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _faceState == _FaceState.aligned
                ? Icons.check_circle_rounded
                : Icons.face_retouching_natural_rounded,
            color: _stateColor,
            size: 20,
          ),
          const SizedBox(width: 10),
          Text(
            _statusMessage,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildManualCaptureButton() {
    final enabled = !_isCapturing &&
        _faceState != _FaceState.noFace &&
        _faceState != _FaceState.multipleFaces;
    return TextButton.icon(
      onPressed: enabled ? _captureNow : null,
      icon: Icon(
        Icons.camera_alt_rounded,
        color: enabled ? Colors.white : Colors.white38,
        size: 20,
      ),
      label: Text(
        'Capture manually',
        style: TextStyle(
          color: enabled ? Colors.white : Colors.white38,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildLoadingOverlay() {
    return Container(
      color: Colors.black.withOpacity(0.6),
      alignment: Alignment.center,
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: Colors.white),
          SizedBox(height: 16),
          Text('Starting camera…', style: TextStyle(color: Colors.white)),
        ],
      ),
    );
  }

  Widget _buildErrorOverlay() {
    return Container(
      color: Colors.black.withOpacity(0.85),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.videocam_off_rounded, color: Colors.white70, size: 48),
          const SizedBox(height: 16),
          Text(
            _errorMessage ?? 'Something went wrong.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 15),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(null),
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white, minimumSize: const Size(0, 46), side: const BorderSide(color: Colors.white54)),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                onPressed: () async {
                  if (_permanentlyDenied) {
                    await openAppSettings();
                    return;
                  }
                  if (!mounted) return;   // v10.5: the screen may be closed by now
                  setState(() => _errorMessage = null);
                  _initCamera();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.tealLight,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 46),
                ),
                child: Text(_permanentlyDenied ? 'Open Settings' : 'Try Again'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Draws a full-screen dark scrim with an oval "cut-out" (the face guide),
/// an outline whose color reflects the current alignment state, and a
/// progress arc that fills in as the user holds a good position — the same
/// visual language as a phone's Face Unlock screen.
class _OvalOverlayPainter extends CustomPainter {
  final Color borderColor;
  final double progress; // 0.0 – 1.0
  final Color progressColor;

  _OvalOverlayPainter({
    required this.borderColor,
    required this.progress,
    required this.progressColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final ovalWidth = size.width * 0.72;
    final ovalHeight = ovalWidth * 1.35;
    final center = Offset(size.width / 2, size.height * 0.42);
    final ovalRect = Rect.fromCenter(
      center: center,
      width: ovalWidth,
      height: ovalHeight,
    );

    final fullPath = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height));
    final ovalPath = Path()..addOval(ovalRect);
    final maskPath = Path.combine(PathOperation.difference, fullPath, ovalPath);

    canvas.drawPath(maskPath, Paint()..color = Colors.black.withOpacity(0.55));

    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5;
    canvas.drawOval(ovalRect, borderPaint);

    if (progress > 0) {
      final progressPaint = Paint()
        ..color = progressColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        ovalRect,
        -math.pi / 2,
        2 * math.pi * progress,
        false,
        progressPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _OvalOverlayPainter oldDelegate) {
    return oldDelegate.borderColor != borderColor ||
        oldDelegate.progress != progress;
  }
}