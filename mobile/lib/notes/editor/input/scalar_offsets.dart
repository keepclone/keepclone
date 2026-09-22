/// The two counting systems that meet at a text field, and the mapping
/// between them.
///
/// The bug they cause is silent, so they are named apart everywhere:
/// **units** are Dart's UTF-16 code units, what `String.length` and
/// `TextEditingValue` count; **scalars** are Unicode scalar values, what
/// every `at`, `end` and `caret` the core takes counts
/// (`core/doc/architecture/application-api.md`). An emoji is one scalar
/// and two units; a flag is two scalars and four units; a ZWJ family is
/// as many scalars as it has joined parts plus the joiners.
///
/// Nothing here knows about Flutter, a note or the core. That is what
/// lets the checklist's per-row fields reuse it unchanged.
library;

/// How many scalars lie before `units` code units of `text`.
///
/// A `units` landing inside a surrogate pair counts the pair it is
/// inside: half a scalar is not a position the core has, and rounding
/// down would name a character the field is not at.
int scalarsBefore(String text, int units) {
  var scalars = 0;
  var unit = 0;
  while (unit < units && unit < text.length) {
    unit += unitsAt(text, unit);
    scalars += 1;
  }
  return scalars;
}

/// Where `scalars` scalars into `text` lands, in code units.
///
/// Past the end of the text it answers the text's length, because an
/// offset the core names in a body the field has not caught up with is
/// a state to clamp, not to throw on.
int unitsBefore(String text, int scalars) {
  var unit = 0;
  for (var counted = 0; counted < scalars && unit < text.length; counted++) {
    unit += unitsAt(text, unit);
  }
  return unit;
}

/// The scalars in the whole of `text`.
int scalarLength(String text) => scalarsBefore(text, text.length);

/// Two for a surrogate pair starting here, one otherwise.
///
/// An unpaired high surrogate counts as one: it is not a scalar value,
/// but a text field can hold one for a frame and a mapping that walked
/// past the end of the string would be worse than one that is off by a
/// unit nobody can type.
int unitsAt(String text, int unit) {
  final first = text.codeUnitAt(unit);
  final isHigh = first >= 0xD800 && first <= 0xDBFF;
  if (!isHigh || unit + 1 >= text.length) {
    return 1;
  }
  return isLowSurrogateAt(text, unit + 1) ? 2 : 1;
}

/// Whether the unit at `unit` is the second half of a surrogate pair.
///
/// A position with a low surrogate on it splits a pair, which is the
/// boundary every diff in this layer has to snap off.
bool isLowSurrogateAt(String text, int unit) {
  if (unit <= 0 || unit >= text.length) {
    return false;
  }
  final code = text.codeUnitAt(unit);
  return code >= 0xDC00 && code <= 0xDFFF;
}
