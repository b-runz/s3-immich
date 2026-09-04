/// The single text-folding function shared by the search indexer and the
/// query builder (see the unified-asset-model spec, "FTS5 stays in sync by
/// trigger" / Task 2). Both sides MUST fold text identically: if the indexer
/// and the query builder ever diverge, an FTS5 `MATCH` silently returns no
/// rows instead of erroring, which is exactly the failure mode this function
/// exists to prevent.
///
/// Behaviour: Unicode NFD-normalise, strip combining marks (diacritics),
/// lowercase, replace every character that is not a letter or digit with a
/// space, collapse runs of whitespace to one space, and trim.
///
/// Dart's `String` has no built-in Unicode normalisation, and no
/// normalization package is a dependency of this app (see `pubspec.yaml`).
/// Rather than pull in a new dependency for this one function, diacritic
/// stripping is done with a lookup table of precomposed accented Latin
/// characters mapped to their unaccented base letter. This covers the
/// realistic input for this app (photo filenames, camera/device names, OCR
/// text, place names), which is overwhelmingly Latin-script. A character not
/// in the table (e.g. CJK, Cyrillic, Arabic script) is left as-is by the
/// diacritic-stripping step. The letter-or-digit-or-space folding that
/// follows uses Unicode property escapes (`\p{L}`, `\p{Nd}`), not an
/// ASCII-only character class, so those scripts' own letters and digits are
/// recognised and preserved rather than being treated as punctuation and
/// collapsed to nothing.
library;

/// Maps precomposed accented/ligature Latin-1 Supplement, Latin Extended-A/B
/// and other common accented characters to their unaccented ASCII base
/// letter. Covers both cases explicitly rather than relying on lowercasing
/// before the strip, since some accented uppercase forms don't lowercase to
/// an entry that would otherwise be in a smaller table.
const Map<String, String> _diacriticMap = {
  // A
  'À': 'A', 'Á': 'A', 'Â': 'A', 'Ã': 'A', 'Ä': 'A', 'Å': 'A', 'Ā': 'A', 'Ă': 'A', 'Ą': 'A',
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a',
  // AE
  'Æ': 'AE', 'æ': 'ae',
  // C
  'Ç': 'C', 'Ć': 'C', 'Ĉ': 'C', 'Ċ': 'C', 'Č': 'C',
  'ç': 'c', 'ć': 'c', 'ĉ': 'c', 'ċ': 'c', 'č': 'c',
  // D
  'Ð': 'D', 'Ď': 'D', 'Đ': 'D',
  'ð': 'd', 'ď': 'd', 'đ': 'd',
  // E
  'È': 'E', 'É': 'E', 'Ê': 'E', 'Ë': 'E', 'Ē': 'E', 'Ĕ': 'E', 'Ė': 'E', 'Ę': 'E', 'Ě': 'E',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ĕ': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e',
  // G
  'Ĝ': 'G', 'Ğ': 'G', 'Ġ': 'G', 'Ģ': 'G',
  'ĝ': 'g', 'ğ': 'g', 'ġ': 'g', 'ģ': 'g',
  // H
  'Ĥ': 'H', 'Ħ': 'H',
  'ĥ': 'h', 'ħ': 'h',
  // I
  'Ì': 'I', 'Í': 'I', 'Î': 'I', 'Ï': 'I', 'Ĩ': 'I', 'Ī': 'I', 'Ĭ': 'I', 'Į': 'I', 'İ': 'I',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ĩ': 'i', 'ī': 'i', 'ĭ': 'i', 'į': 'i', 'ı': 'i',
  // IJ
  'Ĳ': 'IJ', 'ĳ': 'ij',
  // J
  'Ĵ': 'J', 'ĵ': 'j',
  // K
  'Ķ': 'K', 'ķ': 'k',
  // L
  'Ĺ': 'L', 'Ļ': 'L', 'Ľ': 'L', 'Ŀ': 'L', 'Ł': 'L',
  'ĺ': 'l', 'ļ': 'l', 'ľ': 'l', 'ŀ': 'l', 'ł': 'l',
  // N
  'Ñ': 'N', 'Ń': 'N', 'Ņ': 'N', 'Ň': 'N', 'Ŋ': 'N',
  'ñ': 'n', 'ń': 'n', 'ņ': 'n', 'ň': 'n', 'ŋ': 'n', 'ŉ': 'n',
  // O
  'Ò': 'O', 'Ó': 'O', 'Ô': 'O', 'Õ': 'O', 'Ö': 'O', 'Ø': 'O', 'Ō': 'O', 'Ŏ': 'O', 'Ő': 'O',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'ŏ': 'o', 'ő': 'o',
  // OE
  'Œ': 'OE', 'œ': 'oe',
  // R
  'Ŕ': 'R', 'Ŗ': 'R', 'Ř': 'R',
  'ŕ': 'r', 'ŗ': 'r', 'ř': 'r',
  // S
  'Ś': 'S', 'Ŝ': 'S', 'Ş': 'S', 'Š': 'S',
  'ś': 's', 'ŝ': 's', 'ş': 's', 'š': 's', 'ß': 'ss',
  // T
  'Ţ': 'T', 'Ť': 'T', 'Ŧ': 'T',
  'ţ': 't', 'ť': 't', 'ŧ': 't',
  // U
  'Ù': 'U', 'Ú': 'U', 'Û': 'U', 'Ü': 'U', 'Ũ': 'U', 'Ū': 'U', 'Ŭ': 'U', 'Ů': 'U', 'Ű': 'U', 'Ų': 'U',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ũ': 'u', 'ū': 'u', 'ŭ': 'u', 'ů': 'u', 'ű': 'u', 'ų': 'u',
  // W
  'Ŵ': 'W', 'ŵ': 'w',
  // Y
  'Ý': 'Y', 'Ŷ': 'Y', 'Ÿ': 'Y',
  'ý': 'y', 'ŷ': 'y', 'ÿ': 'y',
  // Z
  'Ź': 'Z', 'Ż': 'Z', 'Ž': 'Z',
  'ź': 'z', 'ż': 'z', 'ž': 'z',
};

/// Strips characters from [_diacriticMap] to their unaccented base letter,
/// leaving anything not in the map (including ordinary ASCII and non-Latin
/// scripts) untouched.
String _stripDiacritics(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    final char = String.fromCharCode(rune);
    buffer.write(_diacriticMap[char] ?? char);
  }
  return buffer.toString();
}

// `\p{L}` (any Unicode letter) and `\p{Nd}` (any Unicode decimal digit)
// require `unicode: true` for Dart's RegExp to accept property escapes.
// An ASCII-only class like `[^a-z0-9]` would treat every non-Latin letter
// (Cyrillic, Greek, CJK, ...) as punctuation and fold the whole string to
// nothing.
final RegExp _nonAlphanumeric = RegExp(r'[^\p{L}\p{Nd}]+', unicode: true);

/// Folds [input] into the normalised form used for FTS5 indexing and
/// querying: diacritics stripped, lowercased, non-alphanumeric runs replaced
/// by a single space, and leading/trailing whitespace trimmed.
String foldForSearch(String input) {
  final stripped = _stripDiacritics(input).toLowerCase();
  return stripped.replaceAll(_nonAlphanumeric, ' ').trim();
}
