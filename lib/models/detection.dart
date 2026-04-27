// detection.dart
//
// Plain value class for one COCO-SSD detection. Used everywhere
// (detector → controller → TTS / Gemini / overlays) so the rest of
// the app doesn't depend on the tflite_flutter types directly.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Rect;

@immutable
class Detection {
  /// Raw English label as the COCO-SSD model produces it
  /// (`'person'`, `'cell phone'`, etc.). Translation to Arabic
  /// happens in PhraseBuilder/TtsService — keep the raw label
  /// here so the rest of the pipeline can stay language-agnostic.
  final String label;

  /// Confidence in 0.0–1.0.
  final double score;

  /// Bounding box in PIXELS of the source camera frame
  /// (NOT normalised). Detector does the un-normalisation so
  /// callers can do area / proximity math directly.
  final Rect bbox;

  const Detection({
    required this.label,
    required this.score,
    required this.bbox,
  });

  double get area => bbox.width * bbox.height;

  /// Score weighted by box area — used to pick the "most prominent"
  /// detection on single-tap.
  double get prominence => score * area;

  @override
  String toString() =>
      'Detection($label ${(score * 100).toStringAsFixed(0)}% '
      '@ ${bbox.width.toInt()}×${bbox.height.toInt()})';
}
