import 'package:diacritic/diacritic.dart';

/// Compares two names the way someone reading an alphabetical list expects.
///
/// Dart's `String.compareTo` compares UTF-16 code units, which puts every
/// accented letter after `z`: "Ärzte" lands past "Zoo" instead of next to
/// "Arzt". That is wrong in German and in most languages that decorate Latin
/// letters at all, and it is wrong in a way users notice immediately.
///
/// So the comparison folds first. Accents are stripped to their base letter,
/// and case is ignored, which gives the order German calls DIN 5007-1 --
/// ä sorts as a, ö as o, ü as u, ß as ss:
///
/// ```
/// Apfel, Ärzte, Öl, Ost, Stramm, Strasse, Straße, Übel, Uhr, Zoo
/// ```
///
/// Names that fold alike fall back to comparing the originals, so the order
/// is **total and stable**: "Strasse" and "Straße" always land the same way
/// round rather than depending on which the list met first.
///
/// What this is not: a locale-aware collator. Swedish sorts ä after z on
/// purpose, and this will get that wrong. Doing it properly needs ICU
/// collation, which Dart's `intl` does not ship; the trade is deliberate,
/// because one wrong locale beats every locale being wrong.
int compareNames(String a, String b) {
  final folded = _fold(a).compareTo(_fold(b));
  return folded != 0 ? folded : a.toLowerCase().compareTo(b.toLowerCase());
}

/// Lower-cased and stripped of accents.
///
/// `ß` is expanded before the table runs because `removeDiacritics` maps it
/// to a single `s`, which would sort "Straße" beside "Strase" rather than
/// beside "Strasse". Everything else the package's table handles, including
/// the ligatures (æ, œ) and the letters with strokes (ø, ł).
String _fold(String value) =>
    removeDiacritics(value.toLowerCase().replaceAll('ß', 'ss'));
