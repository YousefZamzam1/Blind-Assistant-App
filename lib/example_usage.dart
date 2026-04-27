// example_usage.dart
//
// Reference snippet showing how the i18n + TTS pieces fit together
// inside a Flutter detection screen. This is intentionally minimal —
// drop the helper calls into your existing camera / detection state
// class. (Not a full app; assumes you already have an ML pipeline
// producing `Detection` objects with .label, .score, .bbox.)

import 'package:flutter/material.dart';

import 'i18n/coco_labels.dart';
import 'i18n/phrase_builder.dart';
import 'services/tts_service.dart';

/// Pretend ML output. Replace with whatever your detector emits
/// (tflite_flutter, google_mlkit_object_detection, etc.).
class Detection {
  final String label; // raw English label from the model
  final double score; // 0.0–1.0
  final Rect bbox;    // pixel coords in the camera frame

  const Detection({
    required this.label,
    required this.score,
    required this.bbox,
  });
}

class DetectionController extends ChangeNotifier {
  DetectionController(this.tts);

  final TtsService tts;

  /// Active app language. Toggled by the long-press gesture.
  String _lang = AppLang.en;
  String get lang => _lang;

  /// Camera frame size — needed for the proximity ratio.
  Size frameSize = Size.zero;

  /// Detections from the most recent inference.
  List<Detection> latest = const [];

  /// Confidence floor (matches the web PoC default).
  double minScore = 0.6;

  /// Proximity threshold: bbox area / frame area.
  static const double _proximityRatio = 0.6;

  // ----- Language toggle (long-press handler) -----
  Future<void> toggleLanguage() async {
    _lang = _lang == AppLang.en ? AppLang.ar : AppLang.en;
    await tts.setLanguage(_lang);
    // Confirm the change in the new language.
    await tts.speakRaw(_lang == AppLang.ar ? 'العربية' : 'English');
    notifyListeners();
  }

  // ----- Per-frame ingestion -----
  /// Called from your inference loop with the latest detections.
  /// Drives the auto-announcement + proximity warning logic.
  Future<void> onDetections(List<Detection> detections) async {
    latest = detections;

    // 1. Continuous announcement: speak each visible class once,
    // gated by TtsService's per-class cooldown.
    for (final d in detections) {
      if (d.score < 0.75) continue; // higher bar than the on-screen threshold
      await tts.announceLabel(d.label);
    }

    // 2. Proximity check: largest hazardous bbox > 60% of frame.
    if (frameSize == Size.zero) return;
    final frameArea = frameSize.width * frameSize.height;
    for (final d in detections) {
      if (!kProximityClasses.contains(d.label)) continue;
      if (d.score < minScore) continue;
      final ratio = (d.bbox.width * d.bbox.height) / frameArea;
      if (ratio >= _proximityRatio) {
        await tts.warnProximity(d.label);
        break; // one warning per frame is enough.
      }
    }

    notifyListeners();
  }

  // ----- Single-tap: announce most prominent object -----
  Future<void> announceMostProminent() async {
    Detection? best;
    double bestScore = 0;
    for (final d in latest) {
      if (d.score < minScore) continue;
      final s = d.score * d.bbox.width * d.bbox.height;
      if (s > bestScore) {
        bestScore = s;
        best = d;
      }
    }
    if (best == null) {
      await tts.speakRaw(_lang == AppLang.ar
          ? 'لا أرى شيئاً بعد.'
          : "I don't see anything yet.");
      return;
    }
    await tts.announceLabel(best.label, force: true);
  }

  // ----- Double-tap: scene summary (local fallback path) -----
  /// In production, call Gemini here and fall back to this when the
  /// network is unreachable. The phrasing is identical to the web PoC.
  Future<void> describeScene() async {
    final visible =
        latest.where((d) => d.score >= minScore).toList();
    final counts = <String, int>{};
    for (final d in visible) {
      counts[d.label] = (counts[d.label] ?? 0) + 1;
    }
    final items = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = items.take(5).toList();
    final sentence = PhraseBuilder.sceneSentence(top, _lang);
    await tts.speakRaw(sentence);
  }
}

/// Minimal app shell showing where to wire it in:
/// ```
/// final tts = TtsService();
/// await tts.init(initialLang: AppLang.en);
/// final controller = DetectionController(tts);
/// ```
/// Then in your camera widget:
/// ```
/// onTap:        controller.announceMostProminent,
/// onDoubleTap:  controller.describeScene,
/// onLongPress:  controller.toggleLanguage,
/// ```
