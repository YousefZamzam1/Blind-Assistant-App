// camera_screen.dart
//
// Full-viewport camera + gesture surface. Zero buttons by design —
// every interaction is a gesture on the same full-screen target.
//
//   onTap         → controller.onSingleTap()    (most-prominent)
//   onDoubleTap   → controller.onDoubleTap()    (Gemini scene desc)
//   onLongPress   → controller.onLongPress()    (lang toggle)
//
// GestureDetector handles single/double-tap disambiguation natively —
// no click-vs-dblclick timer pattern needed (unlike the JS version).

import 'dart:io' show Platform;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../controllers/detection_controller.dart';

class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.controller});

  final DetectionController controller;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver {
  CameraController? _camera;
  bool _initializing = true;
  String? _initError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initCamera();
  }

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() {
          _initError = 'No camera available on this device.';
          _initializing = false;
        });
        return;
      }
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      _camera = CameraController(
        back,
        ResolutionPreset.medium, // 480p — best perf/accuracy trade-off
        enableAudio: false,
        imageFormatGroup: !kIsWeb && Platform.isIOS
            ? ImageFormatGroup.bgra8888
            : ImageFormatGroup.yuv420,
      );
      await _camera!.initialize();
      await _camera!.startImageStream(widget.controller.onCameraImage);
      await widget.controller.start(camera: _camera!);

      setState(() => _initializing = false);
    } catch (e) {
      setState(() {
        _initError = 'Camera init failed: $e';
        _initializing = false;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final cam = _camera;
    if (cam == null || !cam.value.isInitialized) return;
    // Free the camera when backgrounded; reinit when foregrounded.
    if (state == AppLifecycleState.inactive) {
      _camera?.stopImageStream();
    } else if (state == AppLifecycleState.resumed) {
      if (cam.value.isStreamingImages == false) {
        cam.startImageStream(widget.controller.onCameraImage);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camera?.dispose();
    widget.controller.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: CircularProgressIndicator(color: Colors.amber),
        ),
      );
    }

    if (_initError != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Text(
              _initError!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFFFFEB00),
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      );
    }

    final ctrl = widget.controller;

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap:        ctrl.onSingleTap,
        onDoubleTap:  ctrl.onDoubleTap,
        onLongPress:  ctrl.onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Full-bleed camera preview. CameraPreview honours the camera
            // controller's aspect ratio; we wrap it so it covers the
            // viewport without distortion.
            _FullBleedPreview(controller: _camera!),

            // High-contrast inset border that pulses on detections /
            // flashes red on proximity warnings.
            AnimatedBuilder(
              animation: ctrl,
              builder: (_, __) => _EdgePulse(
                active: ctrl.hasObjects,
                warn:   ctrl.isProximityWarning,
              ),
            ),

            // "Thinking…" / "Camera ready." / scene description bubble.
            Positioned(
              left: 0, right: 0,
              bottom: MediaQuery.of(context).padding.bottom + 24,
              child: AnimatedBuilder(
                animation: ctrl,
                builder: (_, __) => _StatusBubble(
                  message:  ctrl.statusMessage,
                  thinking: ctrl.thinking,
                ),
              ),
            ),

            // Proximity warning banner.
            Positioned(
              top: MediaQuery.of(context).padding.top + 16,
              left: 0, right: 0,
              child: AnimatedBuilder(
                animation: ctrl,
                builder: (_, __) => _ProximityBanner(
                  visible: ctrl.isProximityWarning,
                  lang: ctrl.lang,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ----- Full-bleed CameraPreview -----

class _FullBleedPreview extends StatelessWidget {
  const _FullBleedPreview({required this.controller});
  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return ClipRect(
          child: Container(
            child: Transform.scale(
              // الحسبة دي بتخلي الصورة تحافظ على أبعادها وتملى الشاشة بالقص (Crop) بدل المط
              scale: 1 /
                  (controller.value.aspectRatio *
                      constraints.maxWidth /
                      constraints.maxHeight),
              alignment: Alignment.topCenter,
              child: Center(
                child: CameraPreview(controller),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ----- Edge pulse -----

class _EdgePulse extends StatelessWidget {
  const _EdgePulse({required this.active, required this.warn});
  final bool active;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    Color border;
    double width;
    if (warn) {
      border = const Color(0xFFFF3030);
      width = 14;
    } else if (active) {
      border = const Color(0xFF00FF66);
      width = 8;
    } else {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          border: Border.all(color: border, width: width),
        ),
      ),
    );
  }
}

// ----- Status bubble (model loading, scene summary, errors) -----

class _StatusBubble extends StatelessWidget {
  const _StatusBubble({required this.message, required this.thinking});
  final String message;
  final bool thinking;

  @override
  Widget build(BuildContext context) {
    if (message.isEmpty) return const SizedBox.shrink();
    return Center(
      child: AnimatedScale(
        scale: thinking ? 1.04 : 1.0,
        duration: const Duration(milliseconds: 550),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 20),
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.black,
            border: Border.all(
              color: thinking ? const Color(0xFF00FF66) : const Color(0xFFFFEB00),
              width: 3,
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Color(0xFFFFEB00),
              fontSize: 18,
              fontWeight: FontWeight.w700,
              height: 1.4,
            ),
          ),
        ),
      ),
    );
  }
}

// ----- Proximity warning banner -----

class _ProximityBanner extends StatelessWidget {
  const _ProximityBanner({required this.visible, required this.lang});
  final bool visible;
  final String lang;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    final text = lang == 'ar' ? '⚠ قريب جداً' : '⚠ TOO CLOSE';
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFF3030),
          border: Border.all(color: const Color(0xFFFFEB00), width: 4),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Color(0xFFFFEB00),
            fontSize: 22,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }
}
