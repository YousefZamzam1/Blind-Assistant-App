// phrase_builder.dart
//
// Natural-language phrase generation for detections, in either
// English or Arabic. Mirrors the logic in the Phase 2 web PoC so
// migration parity is preserved.

import 'coco_labels.dart';

class PhraseBuilder {
  /// "I see a phone" / "أرى هاتفاً".
  ///
  /// In Arabic mode the noun is converted to its accusative indefinite
  /// form (مفعول به منصوب) because it's the direct object of أرى. So
  /// "person" becomes "شخصاً", "cup" becomes "فنجاناً", and "table"
  /// stays as "طاولة" (the tanwin is unwritten on ة-ending words).
  static String seePhrase(String englishLabel, String lang) {
    if (lang.startsWith(AppLang.ar)) {
      final word = kCocoLabelsAr[englishLabel] ?? englishLabel;
      return 'أرى ${toAccusativeAr(word)}';
    }
    final article = RegExp(r'^[aeiou]', caseSensitive: false)
            .hasMatch(englishLabel)
        ? 'an'
        : 'a';
    return 'I see $article $englishLabel';
  }

  /// Builds a one-sentence scene summary from a list of (label, count)
  /// pairs. The caller should already have grouped detections by class
  /// and sorted them descending by count.
  ///
  /// English: "There are two people, a laptop, and a chair."
  /// Arabic:  "أرى شخصاً وطاولة." (one person, one table)
  ///          "أرى شخصين وكرسياً." (two persons, one chair)
  ///          "أرى ٣ أشخاصاً وحاسوباً محمولاً." (three persons, one laptop)
  ///
  /// All Arabic nouns are emitted in the accusative because they're
  /// objects of أرى. Singulars get tanwin fatha (or stay unchanged if
  /// they end in ة / ا / ى). For two-of-X we use the dual accusative
  /// (ـين). For 3+ we use "<count> <plural>" in accusative.
  static String sceneSentence(List<MapEntry<String, int>> items, String lang) {
    if (items.isEmpty) {
      return lang.startsWith(AppLang.ar)
          ? 'لا أرى شيئاً واضحاً.'
          : "I don't see anything notable.";
    }

    if (lang.startsWith(AppLang.ar)) {
      final parts = items.map((e) {
        final cls = e.key;
        final n = e.value;
        return _arabicQuantityPhrase(cls, n);
      }).toList();

      if (parts.length == 1) return 'أرى ${parts[0]}.';
      // Arabic conjunction "و" is prefixed directly to the next word
      // (no space): "X و Y" → "X وY". Commas are arabic-style "،".
      if (parts.length == 2) return 'أرى ${parts[0]} و${parts[1]}.';
      final last = parts.removeLast();
      return 'أرى ${parts.join('، ')} و$last.';
    }

    // English
    final parts = items.map((e) {
      final cls = e.key;
      final n = e.value;
      if (n == 1) {
        final article =
            RegExp(r'^[aeiou]', caseSensitive: false).hasMatch(cls)
                ? 'an'
                : 'a';
        return '$article $cls';
      }
      return '${_numWordEn(n)} ${pluralizeEn(cls, n)}';
    }).toList();

    final lead = (items.length == 1 && items[0].value == 1)
        ? 'There is'
        : 'There are';
    if (parts.length == 1) return '$lead ${parts[0]}.';
    if (parts.length == 2) return '$lead ${parts[0]} and ${parts[1]}.';
    final last = parts.removeLast();
    return '$lead ${parts.join(', ')}, and $last.';
  }

  static const _enNumWords = [
    'zero', 'one', 'two', 'three', 'four', 'five',
    'six', 'seven', 'eight', 'nine', 'ten',
  ];
  static String _numWordEn(int n) =>
      (n >= 0 && n < _enNumWords.length) ? _enNumWords[n] : '$n';

  /// Build the Arabic phrase for "<count> of <englishClass>" in a form
  /// grammatically appropriate as the object of أرى:
  ///   1  → singular accusative   ("شخصاً", "طاولة")
  ///   2  → dual accusative        ("شخصين", "طاولتين")
  ///   3+ → "<n> <plural>"         ("3 أشخاص", "3 طاولات")
  ///
  /// For n ≥ 3 we deliberately DON'T add an accusative marker — after
  /// numbers 3–10 the counted noun is grammatically in plural genitive,
  /// which looks identical to the bare plural without diacritics. The
  /// number provides the case context, so adding ـاً would be wrong.
  static String _arabicQuantityPhrase(String englishClass, int n) {
    final singular = kCocoLabelsAr[englishClass] ?? englishClass;
    if (n == 1) return toAccusativeAr(singular);
    if (n == 2) return toDualAccusativeAr(singular);
    final plural = kCocoPluralAr[englishClass] ?? singular;
    return '$n $plural';
  }

  /// "Warning, person is very close" / "تحذير، شخصاً قريب جداً".
  /// The Arabic noun is given in accusative (object of an implicit
  /// "I see" / "أرى") for grammatical consistency with the other
  /// announcements.
  static String proximityWarning(String englishLabel, String lang) {
    if (lang.startsWith(AppLang.ar)) {
      final word = kCocoLabelsAr[englishLabel] ?? englishLabel;
      return 'تحذير، ${toAccusativeAr(word)} قريب جداً';
    }
    return 'Warning, $englishLabel is very close';
  }
}
