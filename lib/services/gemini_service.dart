// gemini_service.dart
//
// Wraps the Gemini 1.5 Flash REST API. Used by the double-tap
// gesture to produce a context-aware, language-aware one-sentence
// scene description for blind users.
//
// ⚠ SECURITY: this service holds the API key in client-side code.
// That's fine for a local PoC build. BEFORE shipping to production,
// move the call to a small server proxy (Cloudflare Worker / Firebase
// Function) that holds the key, and point GeminiService at the proxy
// URL instead of generativelanguage.googleapis.com.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../i18n/coco_labels.dart';
import '../models/detection.dart';

class GeminiException implements Exception {
  final String message;
  GeminiException(this.message);
  @override
  String toString() => 'GeminiException: $message';
}

class GeminiService {
  GeminiService({
    required this.apiKey,
    this.model = 'gemini-1.5-flash',
    this.timeout = const Duration(seconds: 15),
  });

  final String apiKey;
  final String model;
  final Duration timeout;

  static const String _endpoint =
      'https://generativelanguage.googleapis.com/v1beta/models';

  /// Active in-flight request — used so a quick second double-tap can
  /// abort the first one cleanly instead of double-speaking.
  http.Client? _client;

  /// Send the captured frame + current detections to Gemini and return
  /// a one-sentence description in [lang] ("en" / "ar"). Falls back to
  /// throwing a [GeminiException] which the controller catches and
  /// substitutes with the local PhraseBuilder.sceneSentence.
  Future<String> describeScene({
    required Uint8List imageJpegBytes,
    required List<Detection> predictions,
    required String lang,
  }) async {
    // Cancel any previous in-flight request.
    cancel();
    _client = http.Client();

    try {
      final detected = predictions
          .where((p) => p.score >= 0.4)
          .map((p) => p.label)
          .toSet()
          .toList();
      final list = detected.isEmpty ? 'none' : detected.join(', ');
      final langName = lang.startsWith(AppLang.ar) ? 'Arabic' : 'English';

      // Exact spec wording.
      final prompt = 'You are an assistant for a blind person. '
          'Based on this image and these detected objects [$list], '
          'give a very brief and helpful one-sentence description in '
          '$langName about what is happening in front of them. '
          'Focus on safety and context.';

      final url = Uri.parse(
        '$_endpoint/$model:generateContent?key=${Uri.encodeQueryComponent(apiKey)}',
      );

      final body = <String, dynamic>{
        'contents': [
          {
            'parts': [
              {'text': prompt},
              {
                'inlineData': {
                  'mimeType': 'image/jpeg',
                  'data': base64Encode(imageJpegBytes),
                }
              },
            ],
          }
        ],
        'generationConfig': {
          'temperature': 0.4,
          'maxOutputTokens': 120,
          'topP': 0.9,
        },
      };

      final res = await _client!
          .post(
            url,
            headers: const {'Content-Type': 'application/json'},
            body: json.encode(body),
          )
          .timeout(timeout);

      if (res.statusCode != 200) {
        final preview = res.body.length > 200
            ? '${res.body.substring(0, 200)}…'
            : res.body;
        throw GeminiException('HTTP ${res.statusCode}: $preview');
      }

      final data = json.decode(res.body) as Map<String, dynamic>;
      final candidates = data['candidates'] as List?;
      if (candidates == null || candidates.isEmpty) {
        throw GeminiException('Empty response (safety block?)');
      }
      final parts =
          (candidates.first as Map)['content']?['parts'] as List?;
      final text = parts?.first['text']?.toString().trim();
      if (text == null || text.isEmpty) {
        throw GeminiException('No text in response');
      }

      // Sometimes the model emits multiple sentences — keep the first.
      return text.split(RegExp(r'(?<=[.!?])\s+')).first.trim();
    } on TimeoutException {
      throw GeminiException('Timed out after ${timeout.inSeconds}s');
    } catch (e) {
      if (e is GeminiException) rethrow;
      debugPrint('[gemini] error: $e');
      throw GeminiException(e.toString());
    } finally {
      _client?.close();
      _client = null;
    }
  }

  /// Abort any in-flight request. Safe to call when nothing is pending.
  void cancel() {
    _client?.close();
    _client = null;
  }
}
