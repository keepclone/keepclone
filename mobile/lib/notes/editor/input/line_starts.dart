import 'scalar_offsets.dart';

/// Where a line of the body starts, which is what a field holding one
/// line adds to every offset it reports.
///
/// Both counts are over the body as one string, the lines joined by
/// `\n` (`note_text.dart`), and both count the separators: line `n`
/// starts one past the `n`th `\n`. Nothing here knows what a line is
/// *for* — a field per line is the only caller, and it is the core that
/// says which lines it draws.

/// The unit offset line `line` starts at in `bodyText`.
///
/// A line past the last answers the body's length, for the reason
/// `unitsBefore` clamps: a field the core has not caught up with is a
/// state to draw, not to throw on.
int lineStartUnits(String bodyText, int line) {
  var seen = 0;
  for (var unit = 0; unit < bodyText.length; unit++) {
    if (seen == line) {
      return unit;
    }
    if (bodyText.codeUnitAt(unit) == 0x0A) {
      seen += 1;
    }
  }
  return bodyText.length;
}

/// The scalar offset line `line` starts at — what an operation from a
/// field holding that line passes as `baseScalars`.
int lineStartScalars(String bodyText, int line) =>
    scalarsBefore(bodyText, lineStartUnits(bodyText, line));

/// Where a unit offset of the body falls: the line it is in and how far
/// into that line, in units. The inverse of [lineStartUnits] plus an
/// offset, and what puts a caret the core answers into the right field.
({int line, int units}) lineAndOffsetAt(String bodyText, int units) {
  final upTo = units.clamp(0, bodyText.length);
  var line = 0;
  var start = 0;
  for (var unit = 0; unit < upTo; unit++) {
    if (bodyText.codeUnitAt(unit) == 0x0A) {
      line += 1;
      start = unit + 1;
    }
  }
  return (line: line, units: upTo - start);
}
