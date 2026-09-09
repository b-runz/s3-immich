"""Text folding and derived-text helpers, ported byte-for-byte from the app.

- `fold_for_search`     <- lib/infrastructure/db/text_folding.dart  `foldForSearch`
- `compute_label_text`  <- lib/infrastructure/db/asset_writer.dart  `_computeLabelText`
- `month_day_of`        <- lib/infrastructure/db/asset_writer.dart  `_monthDayOf`

The app indexes `gallery_asset` into FTS5 by trigger and builds MATCH queries
with the same `foldForSearch`. If this importer folded text differently, a
search built by the app would silently return no rows for text this importer
indexed. Do not "improve" any of this without changing the Dart side too.
"""

from __future__ import annotations

from datetime import datetime

# Same table as text_folding.dart's _diacriticMap, transliterated.
_DIACRITIC_MAP = {
    # A
    "À": "A", "Á": "A", "Â": "A", "Ã": "A", "Ä": "A", "Å": "A", "Ā": "A", "Ă": "A", "Ą": "A",
    "à": "a", "á": "a", "â": "a", "ã": "a", "ä": "a", "å": "a", "ā": "a", "ă": "a", "ą": "a",
    # AE
    "Æ": "AE", "æ": "ae",
    # C
    "Ç": "C", "Ć": "C", "Ĉ": "C", "Ċ": "C", "Č": "C",
    "ç": "c", "ć": "c", "ĉ": "c", "ċ": "c", "č": "c",
    # D
    "Ð": "D", "Ď": "D", "Đ": "D",
    "ð": "d", "ď": "d", "đ": "d",
    # E
    "È": "E", "É": "E", "Ê": "E", "Ë": "E", "Ē": "E", "Ĕ": "E", "Ė": "E", "Ę": "E", "Ě": "E",
    "è": "e", "é": "e", "ê": "e", "ë": "e", "ē": "e", "ĕ": "e", "ė": "e", "ę": "e", "ě": "e",
    # G
    "Ĝ": "G", "Ğ": "G", "Ġ": "G", "Ģ": "G",
    "ĝ": "g", "ğ": "g", "ġ": "g", "ģ": "g",
    # H
    "Ĥ": "H", "Ħ": "H",
    "ĥ": "h", "ħ": "h",
    # I
    "Ì": "I", "Í": "I", "Î": "I", "Ï": "I", "Ĩ": "I", "Ī": "I", "Ĭ": "I", "Į": "I", "İ": "I",
    "ì": "i", "í": "i", "î": "i", "ï": "i", "ĩ": "i", "ī": "i", "ĭ": "i", "į": "i", "ı": "i",
    # IJ
    "Ĳ": "IJ", "ĳ": "ij",
    # J
    "Ĵ": "J", "ĵ": "j",
    # K
    "Ķ": "K", "ķ": "k",
    # L
    "Ĺ": "L", "Ļ": "L", "Ľ": "L", "Ŀ": "L", "Ł": "L",
    "ĺ": "l", "ļ": "l", "ľ": "l", "ŀ": "l", "ł": "l",
    # N
    "Ñ": "N", "Ń": "N", "Ņ": "N", "Ň": "N", "Ŋ": "N",
    "ñ": "n", "ń": "n", "ņ": "n", "ň": "n", "ŋ": "n", "ŉ": "n",
    # O
    "Ò": "O", "Ó": "O", "Ô": "O", "Õ": "O", "Ö": "O", "Ø": "O", "Ō": "O", "Ŏ": "O", "Ő": "O",
    "ò": "o", "ó": "o", "ô": "o", "õ": "o", "ö": "o", "ø": "o", "ō": "o", "ŏ": "o", "ő": "o",
    # OE
    "Œ": "OE", "œ": "oe",
    # R
    "Ŕ": "R", "Ŗ": "R", "Ř": "R",
    "ŕ": "r", "ŗ": "r", "ř": "r",
    # S
    "Ś": "S", "Ŝ": "S", "Ş": "S", "Š": "S",
    "ś": "s", "ŝ": "s", "ş": "s", "š": "s", "ß": "ss",
    # T
    "Ţ": "T", "Ť": "T", "Ŧ": "T",
    "ţ": "t", "ť": "t", "ŧ": "t",
    # U
    "Ù": "U", "Ú": "U", "Û": "U", "Ü": "U", "Ũ": "U", "Ū": "U", "Ŭ": "U", "Ů": "U", "Ű": "U", "Ų": "U",
    "ù": "u", "ú": "u", "û": "u", "ü": "u", "ũ": "u", "ū": "u", "ŭ": "u", "ů": "u", "ű": "u", "ų": "u",
    # W
    "Ŵ": "W", "ŵ": "w",
    # Y
    "Ý": "Y", "Ŷ": "Y", "Ÿ": "Y",
    "ý": "y", "ŷ": "y", "ÿ": "y",
    # Z
    "Ź": "Z", "Ż": "Z", "Ž": "Z",
    "ź": "z", "ż": "z", "ž": "z",
}


def fold_for_search(text: str | None) -> str:
    """Strip the mapped Latin diacritics, lowercase, replace every run of
    non-alphanumeric characters with one space, trim. `str.isalnum()` is
    Unicode-aware the same way Dart's `\p{L}\p{Nd}` is, so non-Latin
    scripts survive rather than folding to nothing."""
    if not text:
        return ""
    stripped = "".join(_DIACRITIC_MAP.get(ch, ch) for ch in text).lower()
    out: list[str] = []
    prev_space = False
    for ch in stripped:
        if ch.isalnum():
            out.append(ch)
            prev_space = False
        elif not prev_space:
            out.append(" ")
            prev_space = True
    return "".join(out).strip()


def compute_label_text(labels: list[tuple[str, float]]) -> str:
    """Sort by confidence descending, fold each label, drop duplicate folded
    terms (first occurrence after sorting wins), join with one space."""
    ordered = sorted(labels, key=lambda pair: -pair[1])
    seen: set[str] = set()
    folded: list[str] = []
    for text, _confidence in ordered:
        term = fold_for_search(text)
        if term not in seen:
            seen.add(term)
            folded.append(term)
    return " ".join(folded)


def month_day_of(utc_ms: int) -> str:
    """'MM-DD' of the local calendar day `utc_ms` falls on, computed once at
    write time so the app's onThisDay query can use an indexed equality
    instead of strftime on every row."""
    local_dt = datetime.fromtimestamp(utc_ms / 1000)
    return f"{local_dt.month:02d}-{local_dt.day:02d}"
