// main.dart
//
// Entry point for the Eyes app — bilingual real-time object detection
// with Gemini-powered scene description, designed for blind users.
//
// Module map (everything else lives under lib/):
//
//   i18n/
//     coco_labels.dart      — English ⇄ Arabic translation map for
//                             the 80 COCO-SSD classes + accusative
//                             helpers + proximity-class set.
//     phrase_builder.dart   — natural-language phrase generation
//                             ("I see a phone" / "أرى هاتفاً" /
//                              "There are two people and a chair." /
//                              "أرى شخصين وكرسياً.").
//
//   models/
//     detection.dart        — Detection value class.
//
//   services/
//     tts_service.dart      — flutter_tts wrapper. Forces Google TTS
//                             on Android, sets iOS playback category
//                             so it speaks on silent, ar-EG → ar-SA
//                             → ar fallback chain, voice catalog
//                             diagnostics.
//     gemini_service.dart   — POSTs frame + prompt to gemini-1.5-flash,
//                             returns one-sentence description.
//     detector_service.dart — long-lived background isolate with the
//                             TFLite SSD-MobileNet interpreter.
//     audio_cues.dart       — distinctive vibration patterns for
//                             start chime / proximity warning /
//                             long-press confirm / thinking tick.
//
//   controllers/
//     detection_controller.dart — orchestrator. Owns active language,
//                                 latest detections, gesture handlers,
//                                 proximity rising/falling-edge logic,
//                                 cooldown gating. Notifies the UI.
//
//   widgets/
//     camera_screen.dart    — full-viewport camera preview + gesture
//                             surface + edge pulse + status bubble.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controllers/detection_controller.dart';
import 'i18n/coco_labels.dart';
import 'services/detector_service.dart';
import 'services/gemini_service.dart';
import 'services/tts_service.dart';
import 'widgets/camera_screen.dart';

/// =====================================================================
/// CONFIG — secrets & runtime constants.
///
/// ⚠ The Gemini key sits in client code today. Acceptable for a local
/// PoC; for a public/production build, route through a server proxy
/// that holds the key and expose only your own endpoint to the app.
/// =====================================================================
class AppConfig {
  static const String geminiApiKey =
      'AIzaSyCxVaWoE4efyuki8p7LpjFaMNRV5g7T3Hk';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Lock to portrait — landscape doesn't add value for this app and
  // would change the camera aspect ratio unpredictably.
  await SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.portraitUp,
  ]);

  // Build the dependency graph eagerly so the first frame already
  // has a TTS voice picked and the detector isolate booted.
  final tts = TtsService();
  await tts.init(initialLang: AppLang.en);

  final gemini = GeminiService(apiKey: AppConfig.geminiApiKey);

  final detector = DetectorService();

  final controller = DetectionController(
    tts: tts,
    gemini: gemini,
    detector: detector,
  );

  runApp(EyesApp(controller: controller));
}

class EyesApp extends StatelessWidget {
  const EyesApp({super.key, required this.controller});

  final DetectionController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Eyes',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFFEB00), // high-contrast yellow
          secondary: Color(0xFF00FF66),
          surface: Colors.black,
          error: Color(0xFFFF3030),
        ),
      ),
      home: CameraScreen(controller: controller),
    );
  }
}
