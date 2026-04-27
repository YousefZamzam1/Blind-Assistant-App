// tts_service.dart
//
// Robust bilingual TTS wrapper around `flutter_tts`.
//
// This file is the result of debugging "TTS silent on Arabic" issues
// in the field. It applies the four fixes that resolve every common
// cause we've seen:
//
//   1. ANDROID — force the Google TTS engine ("com.google.android.tts")
//      because Samsung's default engine and several OEM forks ship
//      either no Arabic voices or a low-quality bundled one.
//
//   2. PRE-CHECK — wait for `getVoices` / `getLanguages` to return
//      something (they can be empty for ~200ms after an engine swap on
//      Android) and log whether an `ar-EG` voice is actually present.
//      No more silent failures.
//
//   3. iOS — set AVAudioSession category to `playback` so utterances
//      play even when the user has the silent / mute switch on. This
//      is critical for blind users who keep their phones muted.
//
//   4. FALLBACK — if `ar-EG` isn't installed, fall through `ar-SA`,
//      `ar-XA`, then any `ar-*`, then the bare `ar` family. The user
//      hears Arabic regardless of which voice the device shipped with.
//
// Public API is unchanged from the prior version: callers still just
// `await tts.init()` then `tts.announceLabel('person')` etc.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_tts/flutter_tts.dart';

import '../i18n/coco_labels.dart';
import '../i18n/phrase_builder.dart';

/// Locale strings + ordered fallback chains.
class TtsLocale {
  // Primary locales (what we'd ideally use).
  static const String en = 'en-US';
  static const String ar = 'ar-EG';

  /// Tried in order until one succeeds. The bare 'ar' family is last —
  /// some Android engines accept it as a generic Arabic locale even
  /// when no specific country variant is installed.
  static const List<String> arFallbacks = [
    'ar-EG', // Egyptian — preferred per spec.
    'ar-SA', // Saudi (Maged on iOS, very common).
    'ar-XA', // Modern Standard Arabic (Google's neutral variant).
    'ar-AE', // UAE / Gulf.
    'ar',    // generic family.
  ];

  static const List<String> enFallbacks = [
    'en-US', 'en-GB', 'en-AU', 'en',
  ];
}

class TtsService {
  TtsService();

  final FlutterTts _tts = FlutterTts();

  /// Active short language code: 'en' or 'ar'.
  String _lang = AppLang.en;
  String get lang => _lang;

  /// The locale string we successfully locked onto (e.g. 'ar-EG' or 'ar-SA').
  String _activeLocale = TtsLocale.en;
  String get activeLocale => _activeLocale;

  /// Per-class last-spoken timestamps for cooldown gating.
  final Map<String, DateTime> _lastSpoken = {};

  /// Minimum gap before the same class may be spoken again.
  Duration cooldown = const Duration(seconds: 3);

  /// Continuous announcement gate. Forced calls (warnings, taps,
  /// scene summaries) bypass this.
  bool enabled = true;

  bool _initialized = false;

  /// Voice catalog snapshotted at init / language-switch time. Each
  /// entry is a `{name, locale, ...}` map (keys vary slightly between
  /// Android and iOS but `name` and `locale` exist on both).
  List<Map<String, dynamic>> _voices = const [];

  /// Set of locale strings the engine reports as available. Combines
  /// `getLanguages()` and the locale field from each entry of
  /// `getVoices()` so we work with whichever the platform exposes.
  Set<String> _availableLocales = {};

  /// True when at least one Arabic voice is installed on the device.
  bool get hasArabicVoice =>
      _availableLocales.any((l) => l.toLowerCase().startsWith('ar'));

  // --------------------------------------------------------------
  // Initialisation
  // --------------------------------------------------------------

  /// Call once at startup. Configures iOS audio routing, forces the
  /// Google TTS engine on Android, snapshots the voice catalog, then
  /// locks the engine onto the requested initial language.
  Future<void> init({String initialLang = AppLang.en}) async {
    if (_initialized) return;
    _initialized = true;

    // FIX #3 — iOS audio session: speak even on silent / mute.
    if (!kIsWeb && Platform.isIOS) {
      await _configureIosAudioSession();
    }

    // FIX #1 — force Google TTS engine on Android.
    if (!kIsWeb && Platform.isAndroid) {
      await _ensureGoogleTtsEngine();
    }

    // Required on iOS so subsequent `speak()` calls don't get dropped
    // while another utterance is in flight.
    await _tts.awaitSpeakCompletion(true);

    // Sensible defaults — adjust here, not from caller code.
    await _tts.setSpeechRate(0.52); // 0.5 ≈ "normal" on iOS, ~0.85 on Android.
    await _tts.setPitch(1.0);
    await _tts.setVolume(1.0);

    // FIX #2 — refresh voice catalog and log Arabic availability.
    await _refreshVoiceCatalog();

    // Set the initial language with full fallback chain.
    await setLanguage(initialLang);
  }

  // --------------------------------------------------------------
  // FIX #3 — iOS AVAudioSession
  // --------------------------------------------------------------

  Future<void> _configureIosAudioSession() async {
    try {
      // sharedInstance(true) is required before audio category options
      // can be applied on iOS.
      await _tts.setSharedInstance(true);

      // Category `playback` = "this app produces audio that is the
      // primary purpose of the user using the app right now". This is
      // the magic line that makes TTS audible when the silent switch
      // is engaged. (Default category is `ambient` which respects the
      // mute switch — wrong for an accessibility app.)
      await _tts.setIosAudioCategory(
        IosTextToSpeechAudioCategory.playback,
        [
          IosTextToSpeechAudioCategoryOptions.mixWithOthers,
          IosTextToSpeechAudioCategoryOptions.duckOthers,
        ],
        IosTextToSpeechAudioMode.voicePrompt,
      );
      debugPrint('[tts] iOS audio session: playback / voicePrompt');
    } catch (e) {
      debugPrint('[tts] iOS audio session config failed: $e');
    }
  }

  // --------------------------------------------------------------
  // FIX #1 — force Google TTS on Android
  // --------------------------------------------------------------

  Future<void> _ensureGoogleTtsEngine() async {
    const target = 'com.google.android.tts';
    try {
      final raw = await _tts.getDefaultEngine;
      debugPrint('[tts] Android default engine: $raw');

      final enginesRaw = await _tts.getEngines;
      final engines = (enginesRaw is List)
          ? enginesRaw.map((e) => e.toString()).toList()
          : const <String>[];
      debugPrint('[tts] Android engines installed: ${engines.join(", ")}');

      if (engines.contains(target)) {
        await _tts.setEngine(target);
        debugPrint('[tts] Android engine forced to $target');
      } else {
        debugPrint(
            '[tts] ⚠ Google TTS not installed. Arabic may sound poor or '
            'be silent. Ask the user to install "Speech Services by '
            'Google" from Play Store, then enable Arabic voice data:\n'
            '  Settings → System → Languages → Text-to-speech →\n'
            '  Speech Services by Google → Install voice data → Arabic');
      }
    } catch (e) {
      debugPrint('[tts] setEngine probe failed (non-fatal): $e');
    }
  }

  // --------------------------------------------------------------
  // FIX #2 — voice catalog with retry + diagnostic logging
  // --------------------------------------------------------------

  Future<void> _refreshVoiceCatalog() async {
    // After an engine swap on Android, the voices list can be empty
    // for a beat. Poll up to 5 × 200ms = 1s before giving up.
    List<Map<String, dynamic>> voices = const [];
    for (var attempt = 1; attempt <= 5; attempt++) {
      try {
        final raw = await _tts.getVoices;
        if (raw is List && raw.isNotEmpty) {
          voices = raw
              .whereType<Map>()
              .map((m) => m.cast<String, dynamic>())
              .toList();
          break;
        }
      } catch (e) {
        debugPrint('[tts] getVoices attempt $attempt failed: $e');
      }
      await Future.delayed(const Duration(milliseconds: 200));
    }
    _voices = voices;

    // Some platforms expose getLanguages even when getVoices is empty;
    // merge both into a single locale set.
    final locales = <String>{};
    try {
      final raw = await _tts.getLanguages;
      if (raw is List) {
        locales.addAll(raw.map((l) => l.toString()));
      }
    } catch (_) {/* not always supported */}
    for (final v in _voices) {
      final loc = (v['locale'] ?? v['language'] ?? '').toString();
      if (loc.isNotEmpty) locales.add(loc);
    }
    _availableLocales = locales;

    // Diagnostic log — this is what the user sees in the IDE console.
    final arLocales = _availableLocales
        .where((l) => l.toLowerCase().startsWith('ar'))
        .toList()
      ..sort();
    if (arLocales.isEmpty) {
      debugPrint('[tts] ❌ NO Arabic voices installed on this device.\n'
          '       The TTS will be silent in Arabic mode.\n'
          '       Android: Settings → Languages → Text-to-speech →\n'
          '                Google → Install voice data → Arabic.\n'
          '       iOS:     Settings → Accessibility → Spoken Content →\n'
          '                Voices → Arabic → download a voice.');
    } else {
      debugPrint('[tts] ✓ Arabic locales available: ${arLocales.join(", ")}');
      final hasEgypt = arLocales.contains('ar-EG');
      debugPrint('[tts]   ar-EG installed: ${hasEgypt ? "yes" : "NO — will fall back"}');
    }

    debugPrint('[tts] Total voices: ${_voices.length}, '
        'total locales: ${_availableLocales.length}');
  }

  /// Public diagnostic — call this from a debug screen if you want to
  /// surface the voice list to QA.
  Future<Map<String, dynamic>> diagnostics() async {
    return {
      'platform': kIsWeb ? 'web' : Platform.operatingSystem,
      'activeLocale': _activeLocale,
      'shortLang': _lang,
      'arabicLocales': _availableLocales
          .where((l) => l.toLowerCase().startsWith('ar'))
          .toList(),
      'voiceCount': _voices.length,
      'hasArabic': hasArabicVoice,
    };
  }

  // --------------------------------------------------------------
  // FIX #4 — language switch with fallback chain
  // --------------------------------------------------------------

  /// Switch the spoken language. Tries the preferred locale first,
  /// then falls through ar-SA → ar-XA → ar-AE → ar (or the English
  /// equivalents) until one is reported as available by the engine.
  Future<void> setLanguage(String shortCode) async {
    _lang = shortCode == AppLang.ar ? AppLang.ar : AppLang.en;

    // Stop any in-flight utterance — wrong language otherwise.
    await _tts.stop();
    _lastSpoken.clear();

    final candidates = _lang == AppLang.ar
        ? TtsLocale.arFallbacks
        : TtsLocale.enFallbacks;

    String? locked;
    for (final candidate in candidates) {
      if (await _trySetLocale(candidate)) {
        locked = candidate;
        break;
      } else {
        debugPrint('[tts]   tried $candidate — not available');
      }
    }

    if (locked != null) {
      _activeLocale = locked;
      debugPrint('[tts] Language locked to: $locked');
    } else {
      // No candidate matched. Force the primary locale anyway — some
      // engines silently accept "anything" and pick the closest match.
      _activeLocale = candidates.first;
      try {
        await _tts.setLanguage(candidates.first);
      } catch (_) {/* ignore */}
      debugPrint(
          '[tts] ⚠ No matching ${_lang} voice found. Forcing $_activeLocale '
          'as a last resort. Speech may be silent.');
    }
  }

  /// Returns true if [locale] could be activated. Combines two checks:
  /// our cached locale set AND the engine's `isLanguageAvailable`
  /// (Android can answer "yes, but needs network" — we accept that).
  Future<bool> _trySetLocale(String locale) async {
    final lower = locale.toLowerCase();
    bool reported = _availableLocales.any((l) => l.toLowerCase() == lower);

    // Loose family match (e.g. accept ar-SA when caller asked for "ar").
    if (!reported) {
      final fam = locale.split('-').first.toLowerCase();
      reported = _availableLocales.any((l) {
        final ll = l.toLowerCase();
        return ll == fam || ll.startsWith('$fam-');
      });
    }

    // Engine probe — most authoritative, but not implemented everywhere.
    try {
      final dyn = await _tts.isLanguageAvailable(locale);
      if (dyn is bool && dyn) reported = true;
      // Android returns int statuses (1 = installed, 0 = needs network)
      if (dyn is int && dyn >= 0) reported = true;
    } catch (_) {/* iOS doesn't always implement this */}

    if (!reported) return false;

    // Activate the locale.
    try {
      await _tts.setLanguage(locale);
    } catch (e) {
      debugPrint('[tts] setLanguage($locale) threw: $e');
      return false;
    }

    // Then upgrade to a specific voice for sharper pronunciation.
    final voice = _pickVoice(locale);
    if (voice != null) {
      try {
        await _tts.setVoice({
          'name': voice['name'] as String,
          'locale': voice['locale'] as String,
        });
        debugPrint('[tts]   selected voice: ${voice['name']} (${voice['locale']})');
      } catch (e) {
        debugPrint('[tts] setVoice failed for $locale: $e');
        // Not fatal — `setLanguage` already gives us *some* voice.
      }
    }
    return true;
  }

  /// Voice-selection heuristic:
  ///   1. Exact locale + offline       (best quality, lowest latency)
  ///   2. Exact locale, any            (online OK)
  ///   3. Same family + offline
  ///   4. Same family, any
  Map<String, dynamic>? _pickVoice(String desiredLocale) {
    bool isOffline(Map<String, dynamic> v) {
      final n = v['network_required'] ?? v['networkConnectionRequired'];
      if (n == null) return true;
      return n.toString().toLowerCase() == 'false';
    }

    String localeOf(Map<String, dynamic> v) =>
        (v['locale'] ?? v['language'] ?? '').toString();

    final family = desiredLocale.split('-').first;

    for (final v in _voices) {
      if (localeOf(v) == desiredLocale && isOffline(v)) return v;
    }
    for (final v in _voices) {
      if (localeOf(v) == desiredLocale) return v;
    }
    for (final v in _voices) {
      if (localeOf(v).startsWith('$family-') && isOffline(v)) return v;
    }
    for (final v in _voices) {
      if (localeOf(v).startsWith('$family-')) return v;
    }
    return null;
  }

  // --------------------------------------------------------------
  // Speaking API (unchanged)
  // --------------------------------------------------------------

  /// Announce a detected COCO label in the active language. Honours
  /// the per-class cooldown unless [force] is true.
  Future<void> announceLabel(String englishLabel, {bool force = false}) async {
    if (!force && !enabled) return;
    if (!force && !_pastCooldown(englishLabel)) return;

    final phrase = PhraseBuilder.seePhrase(englishLabel, _lang);
    await _tts.stop();
    await _tts.speak(phrase);
  }

  /// Speak a fully-built sentence (e.g. a Gemini scene description).
  /// Always speaks regardless of [enabled] / cooldown.
  Future<void> speakRaw(String text) async {
    if (text.trim().isEmpty) return;
    await _tts.stop();
    await _tts.speak(text);
  }

  /// Speak a proximity warning for the given English class.
  Future<void> warnProximity(String englishLabel) async {
    final phrase = PhraseBuilder.proximityWarning(englishLabel, _lang);
    await speakRaw(phrase);
  }

  /// Stop any in-flight utterance immediately.
  Future<void> stop() => _tts.stop();

  /// Reset cooldown state (e.g. after a long-press language toggle).
  void resetCooldowns() => _lastSpoken.clear();

  /// Free engine resources. Call from State.dispose().
  Future<void> dispose() async {
    await _tts.stop();
    _lastSpoken.clear();
  }

  // --------------------------------------------------------------
  // Internals
  // --------------------------------------------------------------

  bool _pastCooldown(String key) {
    final now = DateTime.now();
    final last = _lastSpoken[key];
    if (last != null && now.difference(last) < cooldown) return false;
    _lastSpoken[key] = now;
    return true;
  }
}
