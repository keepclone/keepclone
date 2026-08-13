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

/// Whether two names are the same name, by the rule [compareNames] orders
/// by.
///
/// Ordering and equality have to agree. Sorting through the fold while
/// matching with `toLowerCase()` leaves "Strasse" and "Straße" filed as one
/// thing and counted as two: the list shows them side by side, and typing
/// either mints a second label.
///
/// So this asks what the comparison's primary key asks -- do the names fold
/// alike -- and stops there. `compareNames(a, b) == 0` is **stricter**: it
/// goes on to break that tie with the originals, so the two spellings sort
/// adjacent yet compare non-zero. It is not a substitute for this.
///
/// Whitespace is not trimmed, because [compareNames] does not trim either
/// and a rule that disagreed with itself is what this pair exists to avoid.
/// Trim typed input where it is read, before asking.
bool namesMatch(String a, String b) => _fold(a) == _fold(b);

/// Whether [name] contains [query], by the fold [compareNames] orders by.
///
/// The filtering counterpart of [namesMatch], and it exists for the same
/// reason: a list filtered with `toLowerCase().contains` while it is ordered
/// and de-duplicated through the fold disagrees with itself. Typing "strasse"
/// would hide the "Straße" that typing it again would refuse to create.
///
/// An empty [query] matches everything, which is what an untouched filter
/// field should do.
///
/// Whitespace is not trimmed, for the reason [namesMatch] does not trim
/// either. Trim typed input where it is read.
bool nameContains(String name, String query) =>
    _fold(name).contains(_fold(query));

/// Lower-cased and stripped of accents.
///
/// `ß` is expanded before the table runs because `removeDiacritics` maps it
/// to a single `s`, which would sort "Straße" beside "Strase" rather than
/// beside "Strasse". Everything else the package's table handles, including
/// the ligatures (æ, œ) and the letters with strokes (ø, ł).
String _fold(String value) =>
    removeDiacritics(value.toLowerCase().replaceAll('ß', 'ss'));
