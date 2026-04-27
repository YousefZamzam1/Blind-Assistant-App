// coco_labels.dart
//
// Bilingual translation layer for COCO-SSD class names.
// The ML model (whether COCO-SSD via tflite_flutter, MediaPipe, or
// google_mlkit_object_detection) returns English labels like "person"
// and "car". This file maps each label to its Arabic equivalent so the
// app can speak naturally in either language.
//
// Includes:
//   - kCocoLabelsAr      : English → Arabic (singular)
//   - kCocoPluralAr      : English → Arabic (plural, irregular nouns)
//   - kEnglishPlural     : irregular English plurals
//   - translateLabel()   : look up an Arabic label, fall back to English
//   - pluralizeEn()      : naive English pluraliser
//   - kProximityClasses  : labels that should trigger the "too close" alert

/// Two-letter language codes the app understands.
class AppLang {
  static const String en = 'en';
  static const String ar = 'ar';
}

/// English COCO label → Arabic singular.
/// Source: COCO 2017 80-class label set.
const Map<String, String> kCocoLabelsAr = {
  'person': 'شخص',
  'bicycle': 'دراجة',
  'car': 'سيارة',
  'motorcycle': 'دراجة نارية',
  'airplane': 'طائرة',
  'bus': 'حافلة',
  'train': 'قطار',
  'truck': 'شاحنة',
  'boat': 'قارب',
  'traffic light': 'إشارة مرور',
  'fire hydrant': 'صنبور حريق',
  'stop sign': 'إشارة توقف',
  'parking meter': 'عداد ركن',
  'bench': 'مقعد',
  'bird': 'طائر',
  'cat': 'قطة',
  'dog': 'كلب',
  'horse': 'حصان',
  'sheep': 'خروف',
  'cow': 'بقرة',
  'elephant': 'فيل',
  'bear': 'دب',
  'zebra': 'حمار وحشي',
  'giraffe': 'زرافة',
  'backpack': 'حقيبة ظهر',
  'umbrella': 'مظلة',
  'handbag': 'حقيبة يد',
  'tie': 'ربطة عنق',
  'suitcase': 'حقيبة سفر',
  'frisbee': 'قرص طائر',
  'skis': 'زلاجات',
  'snowboard': 'لوح تزلج',
  'sports ball': 'كرة رياضية',
  'kite': 'طائرة ورقية',
  'baseball bat': 'مضرب بيسبول',
  'baseball glove': 'قفاز بيسبول',
  'skateboard': 'لوح تزلج بعجلات',
  'surfboard': 'لوح ركمجة',
  'tennis racket': 'مضرب تنس',
  'bottle': 'زجاجة',
  'wine glass': 'كأس نبيذ',
  'cup': 'فنجان',
  'fork': 'شوكة',
  'knife': 'سكين',
  'spoon': 'ملعقة',
  'bowl': 'وعاء',
  'banana': 'موزة',
  'apple': 'تفاحة',
  'sandwich': 'شطيرة',
  'orange': 'برتقالة',
  'broccoli': 'بروكلي',
  'carrot': 'جزرة',
  'hot dog': 'هوت دوغ',
  'pizza': 'بيتزا',
  'donut': 'دونات',
  'cake': 'كعكة',
  'chair': 'كرسي',
  'couch': 'أريكة',
  'potted plant': 'نبتة',
  'bed': 'سرير',
  'dining table': 'طاولة',
  'toilet': 'مرحاض',
  'tv': 'تلفاز',
  'laptop': 'حاسوب محمول',
  'mouse': 'فأرة',
  'remote': 'جهاز تحكم',
  'keyboard': 'لوحة مفاتيح',
  'cell phone': 'هاتف',
  'microwave': 'ميكروويف',
  'oven': 'فرن',
  'toaster': 'محمصة',
  'sink': 'حوض',
  'refrigerator': 'ثلاجة',
  'book': 'كتاب',
  'clock': 'ساعة',
  'vase': 'مزهرية',
  'scissors': 'مقص',
  'teddy bear': 'دب دمية',
  'hair drier': 'مجفف شعر',
  'toothbrush': 'فرشاة أسنان',
};

/// Irregular Arabic plurals for high-frequency classes.
/// Other classes fall back to "<count> <singular>" which is still
/// understandable Arabic even if not perfectly grammatical.
const Map<String, String> kCocoPluralAr = {
  'person': 'أشخاص',
  'car': 'سيارات',
  'dog': 'كلاب',
  'cat': 'قطط',
  'chair': 'كراسي',
  'book': 'كتب',
  'bottle': 'زجاجات',
  'cup': 'فناجين',
  'cell phone': 'هواتف',
  'laptop': 'حواسيب',
  'bicycle': 'دراجات',
  'truck': 'شاحنات',
  'bird': 'طيور',
  'dining table': 'طاولات',
  'apple': 'تفاحات',
  'orange': 'برتقالات',
  'horse': 'خيول',
};

/// Irregular English plurals.
const Map<String, String> kEnglishPlural = {
  'person': 'people',
  'mouse': 'mice',
  'sheep': 'sheep',
  'broccoli': 'broccoli',
  'skis': 'skis',
  'scissors': 'scissors',
};

/// Classes considered hazardous when they fill > 60% of the camera frame.
/// Used to trigger the proximity warning beep + vibration + speech.
const Set<String> kProximityClasses = {
  'person', 'car', 'truck', 'bus', 'motorcycle', 'bicycle',
  'dog', 'horse', 'bear',
};

/// Returns the Arabic translation if [lang] starts with `ar`, otherwise
/// the original English label. Falls back to the English label whenever
/// no Arabic mapping exists (e.g., a future label the dictionary
/// doesn't cover yet) so the app never displays an empty string.
String translateLabel(String englishLabel, String lang) {
  if (lang.startsWith(AppLang.ar)) {
    return kCocoLabelsAr[englishLabel] ?? englishLabel;
  }
  return englishLabel;
}

/// Naive English pluraliser. Covers the irregulars in [kEnglishPlural]
/// and the common -es / -ies / -s rules.
String pluralizeEn(String noun, int count) {
  if (count == 1) return noun;
  final irregular = kEnglishPlural[noun];
  if (irregular != null) return irregular;
  if (RegExp(r'(s|x|z|ch|sh)$').hasMatch(noun)) return '${noun}es';
  if (RegExp(r'[^aeiou]y$').hasMatch(noun)) {
    return '${noun.substring(0, noun.length - 1)}ies';
  }
  return '${noun}s';
}

/// Returns the Arabic plural for the given class. If no irregular
/// plural is registered, returns the singular form so the caller can
/// build "<count> <singular>" — still grammatical for numbers ≥ 3.
String pluralizeAr(String englishClass, int count) {
  if (count == 1) return kCocoLabelsAr[englishClass] ?? englishClass;
  return kCocoPluralAr[englishClass] ??
      kCocoLabelsAr[englishClass] ??
      englishClass;
}

/// Convert an Arabic singular noun to its accusative indefinite form
/// (مفعول به منصوب نكرة) — the case used after the verb أرى.
///
/// Rules applied:
///   - Words ending in ة (taa marbuta), ا (alif), or ى (alif maqsura)
///     stay unchanged. The accusative tanwin is technically present
///     but isn't visibly written — modern Arabic typography (and
///     every TTS engine) treats them as identical.
///   - Words ending in ء (hamza) take a tanwin fatha mark: ءً.
///   - Multi-word entries like "حقيبة ظهر" (idafa construction) stay
///     unchanged so we don't break the genitive relationship.
///   - Everything else gets the alif + tanwin fatha suffix: ـاً.
///
/// Examples:
///   شخص   → شخصاً    (person)
///   كلب   → كلباً    (dog)
///   كرسي  → كرسياً   (chair)
///   طاولة → طاولة    (table — ends in ة, no visible change)
///   سيارة → سيارة    (car   — ends in ة, no visible change)
///   حصان  → حصاناً   (horse)
///   فنجان → فنجاناً  (cup)
String toAccusativeAr(String word) {
  if (word.isEmpty) return word;
  if (word.contains(' ')) return word; // multi-word idafa stays as-is
  final last = word[word.length - 1];
  if (last == 'ة' || last == 'ا' || last == 'ى') return word;
  if (last == 'ء') return '${word}ً';
  return '${word}اً';
}

/// Arabic dual accusative form (المثنى المنصوب).
/// `طاولة → طاولتين`, `شخص → شخصين`, `كرسي → كرسيين`.
/// Used for n=2 in the scene-summary phrase builder.
String toDualAccusativeAr(String singular) {
  if (singular.isEmpty) return singular;
  if (singular.contains(' ')) return singular; // skip compound nouns
  final last = singular[singular.length - 1];
  // ة (taa marbuta) becomes regular ت in dual: طاولة → طاولتين
  if (last == 'ة') {
    return '${singular.substring(0, singular.length - 1)}تين';
  }
  // Alif maqsura → ى + ين doesn't read well; revert to ـاتين isn't right
  // either. Most COCO classes don't end in ى, so just append.
  return '${singular}ين';
}
