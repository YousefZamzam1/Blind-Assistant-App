// detection_controller.dart
//
// The brain. Owns:
//   - the active list of Detections (used by overlays, gestures, Gemini)
//   - language state + per-frame announcements (with cooldown)
//   - proximity warnings (rising/falling edge)
//   - the three gesture handlers (tap / double-tap / long-press)
//
// The widget tree only watches this ChangeNotifier — it does NOT do
// any inference, TTS, or HTTP work directly.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:camera/camera.dart' show CameraImage, CameraController;
import 'package:flutter/foundation.dart';

import '../i18n/coco_labels.dart';
import '../i18n/phrase_builder.dart';
import '../models/detection.dart';
import '../services/audio_cues.dart';
import '../services/detector_service.dart';
import '../services/gemini_service.dart';
import '../services/tts_service.dart';

class DetectionController extends ChangeNotifier {
  DetectionController({
    required this.tts,
    required this.gemini,
    required this.detector,
  });

  final TtsService tts;
  final GeminiService gemini;
  final DetectorService detector;

  /// Camera reference — used to capture a still JPEG for Gemini.
  CameraController? cameraController;

  // ----- State that the UI observes -----

  String _lang = AppLang.en;
  String get lang => _lang;

  bool _ready = false;
  bool get ready => _ready;

  bool _thinking = false;
  bool get thinking => _thinking;

  String _statusMessage = '';
  String get statusMessage => _statusMessage;

  bool _isProximity = false;
  bool get isProximityWarning => _isProximity;

  bool _hasObjects = false;
  bool get hasObjects => _hasObjects;

  List<Detection> _latest = const [];
  List<Detection> get latest => _latest;

  // ----- Inference tuning (matches app.js phase-3 defaults) -----

  static const double _minScore       = 0.60;
  static const double _announceMin    = 0.75;
  static const double _proximityRatio = 0.60;

  Size _frameSize = Size.zero;
  bool _processEvenFrame = false;

  // ----- Announce-most-prominent timestamps (cooldown gate) -----
  // (TtsService also has its own per-class cooldown; this is a UI-side
  // safeguard so the proximity speech doesn't piggy-back on auto.)

  bool _running = false;
  Timer? _statusClear;

  Future<void> start({required CameraController camera}) async {
    cameraController = camera;
    _frameSize = Size(camera.value.previewSize?.height ?? 0,
                      camera.value.previewSize?.width ?? 0);
    await detector.start();
    await AudioCues.init();
    _running = true;

    AudioCues.startChime();
    _setStatus(_lang == AppLang.ar ? 'الكاميرا جاهزة.' : 'Camera ready.',
               clearAfter: const Duration(seconds: 3));
    // Tiny delay so the chime plays before the speech.
    Future.delayed(const Duration(milliseconds: 600), () {
      if (_running) tts.speakRaw(_lang == AppLang.ar
          ? 'الكاميرا جاهزة.'
          : 'Camera ready.');
    });

    _ready = true;
    notifyListeners();
  }

  Future<void> stop() async {
    _running = false;
    detector.stop();
    gemini.cancel();
    AudioCues.cancel();
    await tts.stop();
    _statusClear?.cancel();
    _ready = false;
    notifyListeners();
  }

  // --------------------------------------------------------------
  // Per-frame ingestion (called from CameraController.startImageStream)
  // --------------------------------------------------------------

  Future<void> onCameraImage(CameraImage image) async {
    if (!_running) return;

    // Frame skipping: process every 2nd frame. Together with isolate
    // back-pressure (the detector drops frames while busy) this
    // sustains 60fps preview on lower-end devices.
    _processEvenFrame = !_processEvenFrame;
    if (!_processEvenFrame) return;

    final detections = await detector.detect(image);
    if (detections == null) return; // dropped (worker busy)

    _latest = detections;

    // Auto-announce per class (TtsService gates with 3s cooldown).
    final visible = detections.where((d) => d.score >= _minScore).toList();
    final announceable =
        detections.where((d) => d.score >= _announceMin);
    for (final d in announceable) {
      tts.announceLabel(d.label);
    }

    _hasObjects = visible.isNotEmpty;

    // Proximity check.
    _checkProximity(detections);

    notifyListeners();
  }

  void _checkProximity(List<Detection> detections) {
    if (_frameSize == Size.zero) return;
    final frameArea = _frameSize.width * _frameSize.height;
    Detection? hit;
    for (final d in detections) {
      if (!kProximityClasses.contains(d.label)) continue;
      if (d.score < _minScore) continue;
      if (d.area / frameArea >= _proximityRatio) { hit = d; break; }
    }

    if (hit != null && !_isProximity) {
      _isProximity = true;
      AudioCues.warning();
      tts.warnProximity(hit.label);
    } else if (hit == null && _isProximity) {
      _isProximity = false;
    }
  }

  // --------------------------------------------------------------
  // Gestures
  // --------------------------------------------------------------

  /// SINGLE TAP — speak the most prominent object in the current frame.
  Future<void> onSingleTap() async {
    if (!_ready) return;
    if (_thinking) return; // don't talk over the Gemini thinking flow

    final visible = _latest.where((d) => d.score >= _minScore).toList();
    if (visible.isEmpty) {
      final phrase = _lang == AppLang.ar
          ? 'لا أرى شيئاً بعد.'
          : "I don't see anything yet.";
      _setStatus(phrase, clearAfter: const Duration(seconds: 3));
      await tts.speakRaw(phrase);
      return;
    }
    visible.sort((a, b) => b.prominence.compareTo(a.prominence));
    final top = visible.first;
    final phrase = PhraseBuilder.seePhrase(top.label, _lang);
    _setStatus(phrase, clearAfter: const Duration(seconds: 3));
    await tts.announceLabel(top.label, force: true);
  }

  /// DOUBLE TAP — capture frame, send to Gemini, speak the description.
  /// Falls back to the local PhraseBuilder.sceneSentence if Gemini fails.
  Future<void> onDoubleTap() async {
    if (!_ready) return;
    if (cameraController == null) return;

    _thinking = true;
    _setStatus(_lang == AppLang.ar ? 'جارٍ التفكير…' : 'Thinking…');
    notifyListeners();

    // Periodic vibration tick while we wait.
    final tickTimer =
        Timer.periodic(const Duration(milliseconds: 1100), (_) {
      AudioCues.thinkingTick();
    });

    final predictionsSnapshot = List<Detection>.from(_latest);

    String sentence;
    try {
      // Capture a still JPEG. takePicture() pauses the image stream
      // briefly on iOS — acceptable for a one-off user-initiated action.
      final file = await cameraController!.takePicture();
      final jpegBytes = await file.readAsBytes();
      sentence = await gemini.describeScene(
        imageJpegBytes: Uint8List.fromList(jpegBytes),
        predictions: predictionsSnapshot,
        lang: _lang,
      );
      // Restart the image stream if `takePicture` paused it.
      // (camera plugin auto-resumes on Android; iOS may need this.)
    } on GeminiException catch (e) {
      debugPrint('[ctrl] gemini failed: $e — falling back to local summary');
      sentence = _localSceneSentence(predictionsSnapshot);
    } catch (e) {
      debugPrint('[ctrl] describe error: $e');
      sentence = _localSceneSentence(predictionsSnapshot);
    } finally {
      tickTimer.cancel();
      _thinking = false;
    }

    _setStatus(sentence,
        clearAfter: Duration(milliseconds: 3000 + sentence.length * 60));
    await tts.speakRaw(sentence);
    notifyListeners();
  }

  /// LONG PRESS — toggle EN ⇄ AR with haptic feedback + spoken confirm.
  Future<void> onLongPress() async {
    final next = _lang == AppLang.en ? AppLang.ar : AppLang.en;
    _lang = next;
    AudioCues.longPressConfirm();
    await tts.setLanguage(next);
    await tts.speakRaw(next == AppLang.ar ? 'العربية' : 'English');
    notifyListeners();
  }

  // --------------------------------------------------------------
  // Helpers
  // --------------------------------------------------------------

  String _localSceneSentence(List<Detection> predictions) {
    final visible = predictions.where((p) => p.score >= _minScore);
    final counts = <String, int>{};
    for (final d in visible) {
      counts[d.label] = (counts[d.label] ?? 0) + 1;
    }
    final items = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return PhraseBuilder.sceneSentence(items.take(5).toList(), _lang);
  }

  void _setStatus(String message, {Duration? clearAfter}) {
    _statusMessage = message;
    _statusClear?.cancel();
    if (clearAfter != null && message.isNotEmpty) {
      _statusClear = Timer(clearAfter, () {
        if (_statusMessage == message) {
          _statusMessage = '';
          notifyListeners();
        }
      });
    }
    notifyListeners();
  }

  @override
  void dispose() {
    stop();
    _statusClear?.cancel();
    super.dispose();
  }
}
