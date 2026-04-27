// audio_cues.dart
//
// Non-speech feedback channel — distinct vibration patterns for the
// app's "system events". Vibration is the right primary cue for
// blind users because:
//   - It works through earbuds, in noisy rooms, and on muted phones.
//   - No audio assets to bundle or codec to decode.
//   - Patterns are universally distinct (start ≠ warning ≠ tick).
//
// If you want classic "ding" sounds too, drop three short WAV files
// in `assets/audio/` and add an `audioplayers` AudioPlayer alongside
// these calls — the API stays the same.

import 'package:vibration/vibration.dart';

class AudioCues {
  static bool? _hasVibrator;
  static bool? _hasAmplitudeControl;

  static Future<void> init() async {
    _hasVibrator = await Vibration.hasVibrator();
    _hasAmplitudeControl = await Vibration.hasAmplitudeControl();
  }

  static bool get _canVibrate => _hasVibrator ?? false;
  static bool get _canAmp     => _hasAmplitudeControl ?? false;

  /// Camera ready: short rising rhythm — three quick pulses.
  /// Pairs with a TTS "Camera ready" announcement.
  static Future<void> startChime() async {
    if (!_canVibrate) return;
    Vibration.vibrate(pattern: const [0, 60, 80, 60, 80, 120]);
  }

  /// Proximity warning: longer, more urgent rhythm.
  static Future<void> warning() async {
    if (!_canVibrate) return;
    if (_canAmp) {
      Vibration.vibrate(
        pattern:    const [0, 130, 60, 130, 60, 200],
        intensities: const [0, 255, 0, 255, 0, 255],
      );
    } else {
      Vibration.vibrate(pattern: const [0, 130, 60, 130, 60, 200]);
    }
  }

  /// Long-press confirmation: a single short tap so the user knows
  /// the gesture registered before TTS announces the new language.
  static Future<void> longPressConfirm() async {
    if (!_canVibrate) return;
    Vibration.vibrate(duration: 60);
  }

  /// "Thinking" tick used while Gemini is responding. Subtle — should
  /// feel like a clock ticking, not an alert.
  static Future<void> thinkingTick() async {
    if (!_canVibrate) return;
    if (_canAmp) {
      Vibration.vibrate(duration: 30, amplitude: 90);
    } else {
      Vibration.vibrate(duration: 30);
    }
  }

  /// Stop any currently-playing pattern.
  static Future<void> cancel() async {
    if (!_canVibrate) return;
    Vibration.cancel();
  }
}
