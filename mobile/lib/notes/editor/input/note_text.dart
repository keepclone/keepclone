import 'package:keepclone/core/core_bindings.dart';

import 'scalar_offsets.dart';

/// The note's lines and spans, read as the one text a field shows and
/// the runs that paint over it.
///
/// There is no plaintext field on [Note] — the core hands over lines
/// already split into spans so that no shell has to parse a body — so
/// the join is the shell's, and it is written once, here.

/// The body as one string: the lines joined by `\n`, with **no `\n`
/// after the last one**.
///
/// Every offset the core takes counts that separator, so the text this
/// builds and the scalars the core counts are the same sequence.
String bodyTextOf(Note note) => note.lines.map(textOfLine).join('\n');

/// One line's text, its spans run together and no `\n`: what a field
/// holding that line alone shows.
String textOfLine(Line line) => line.spans.map((span) => span.text).join();

/// One run of the body carrying one set of marks and one heading, in
/// **scalars**, flattened across the lines.
final class StyledRun {
  const StyledRun({
    required this.scalars,
    required this.bold,
    required this.italic,
    required this.underline,
    required this.heading,
  });

  final int scalars;
  final bool bold;
  final bool italic;
  final bool underline;
  final Heading heading;
}

/// The core's lines and spans, flattened into runs over the body.
///
/// The `\n` between two lines is a run of its own carrying the line
/// before it, so the runs cover the body exactly and whatever paints
/// them needs to know nothing about where the lines are.
List<StyledRun> runsOf(Note note) {
  final runs = <StyledRun>[];
  for (var index = 0; index < note.lines.length; index++) {
    final line = note.lines[index];
    runs.addAll(runsOfLine(line));
    if (index + 1 < note.lines.length) {
      runs.add(
        StyledRun(
          scalars: 1,
          bold: false,
          italic: false,
          underline: false,
          heading: line.heading,
        ),
      );
    }
  }
  return runs;
}

/// One line's runs and no separator: what paints a field holding that
/// line alone.
List<StyledRun> runsOfLine(Line line) => [
  for (final span in line.spans)
    if (span.text.isNotEmpty)
      StyledRun(
        scalars: scalarLength(span.text),
        bold: span.bold,
        italic: span.italic,
        underline: span.underline,
        heading: line.heading,
      ),
];

/// Which line of the body a unit offset falls in, counted by the `\n`s
/// before it. What `SetHeading` names, and a count over the text rather
/// than a rule about it.
int lineAtUnits(String bodyText, int units) {
  final upTo = units.clamp(0, bodyText.length);
  var lines = 0;
  for (var unit = 0; unit < upTo; unit++) {
    if (bodyText.codeUnitAt(unit) == 0x0A) {
      lines += 1;
    }
  }
  return lines;
}

/// The heading the line under `units` carries, for a toolbar that shows
/// which of its two heading controls is on.
Heading headingAtUnits(Note note, String bodyText, int units) {
  final line = lineAtUnits(bodyText, units);
  if (line >= note.lines.length) {
    return Heading.none;
  }
  return note.lines[line].heading;
}
