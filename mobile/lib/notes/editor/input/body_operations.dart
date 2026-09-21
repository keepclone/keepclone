import 'package:keepclone/core/core_bindings.dart';

import 'scalar_offsets.dart';
import 'text_delta.dart';

/// The operations one body delta becomes, in the order they are sent.
///
/// The conversion from units to scalars happens here and **exactly
/// once**: everything above this file speaks units, everything below it
/// speaks scalars, and a second conversion anywhere is how an emoji
/// moves the caret by one.
///
/// The rules, each with the thing that forces it:
///
/// * A deletion of exactly one scalar under a collapsed caret at the
///   delta's start is a **backspace**, not a range delete, because only
///   a backspace takes back the marker the core just made automatically
///   and only a backspace joins at a line's start
///   (`core/doc/architecture/document.md`, "Markers, and the backspace
///   that takes an automatic edit back"). Which of the two it is cannot
///   be read from the new value — a backspace and a forward delete both
///   leave the caret at the delta's start — so it is read from where
///   the caret **was**: a range after it is a forward delete, a range
///   before it is a backspace. Without that the two are one operation
///   and a forward delete takes back a marker it never made.
/// * A replacement is a delete and then an insert. The core has no
///   replace, and autocorrect is a replacement.
/// * A `\n` is a **split**, never an inserted character: the core's
///   newline carries the line's attributes and is not a character a
///   shell writes. The split adds one scalar to the body, so what
///   follows it in the same paste is inserted one further along.
///
/// [caretCollapsedAtStart] is whether the value the platform reported
/// has a collapsed selection sitting on `delta.start` — which is what a
/// backspace leaves behind and a range delete with a selection does not.
///
/// [caretWasAt] is where the collapsed caret sat in the text *before*
/// this change, in units, or null when it was a range or is not known.
///
/// [baseScalars] is added to every offset this emits. The body's own
/// field leaves it at 0; a per-line field passes the scalar its line
/// starts at, which is the whole of what makes a checklist send the
/// same operations as the running text.
List<Operation> bodyOperations(
  TextDelta delta, {
  required String before,
  required bool caretCollapsedAtStart,
  int? caretWasAt,
  int baseScalars = 0,
}) {
  if (delta.isEmpty) {
    return const [];
  }
  final startScalar = baseScalars + scalarsBefore(before, delta.start);
  final endScalar = baseScalars + scalarsBefore(before, delta.removedEnd);
  final operations = <Operation>[];

  if (endScalar > startScalar) {
    final oneScalar = endScalar - startScalar == 1;
    final underACaret =
        oneScalar && delta.inserted.isEmpty && caretCollapsedAtStart;
    if (underACaret && caretWasAt == delta.start) {
      operations.add(Operation.deleteForward(caret: startScalar));
    } else if (underACaret) {
      operations.add(Operation.backspace(caret: endScalar));
    } else {
      operations.add(Operation.deleteText(at: startScalar, end: endScalar));
    }
  }

  var at = startScalar;
  for (final piece in splitKeepingLineBreaks(delta.inserted)) {
    if (piece == '\n') {
      operations.add(Operation.splitLine(at: at));
      at += 1;
      continue;
    }
    operations.add(Operation.insertText(at: at, text: piece));
    at += scalarLength(piece);
  }
  return operations;
}

/// `"a\nb"` as `["a", "\n", "b"]`, so a return inside pasted text is an
/// operation of its own.
List<String> splitKeepingLineBreaks(String text) {
  final pieces = <String>[];
  final run = StringBuffer();
  for (final rune in text.runes) {
    if (rune == 0x0A) {
      if (run.isNotEmpty) {
        pieces.add(run.toString());
        run.clear();
      }
      pieces.add('\n');
      continue;
    }
    run.writeCharCode(rune);
  }
  if (run.isNotEmpty) {
    pieces.add(run.toString());
  }
  return pieces;
}
