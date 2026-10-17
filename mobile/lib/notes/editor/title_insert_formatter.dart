import 'package:flutter/services.dart';
import 'package:keepclone/core/core_bindings.dart';

import 'input/scalar_offsets.dart';
import 'input/text_delta.dart';

/// The core's answer to a title insert: what it writes into a title of
/// `titleLength` scalars, counted without the range the same edit
/// deletes ([TitleInsertion]).
typedef AskTitleInsertion =
    TitleInsertion Function(int titleLength, String text);

/// Draws a title insert as the core will write it, before the frame.
///
/// The core holds a title to Keep's limit and folds a line break into a
/// space (`TitleInsert`, `core/doc/architecture/document.md`). The
/// field asks it about every value that inserts text and draws its
/// answer in place of the keyboard's, so no frame shows a character
/// past the limit or a line break the note never holds. The rule and
/// the number are the core's: this asks and knows neither.
///
/// [onCut] runs when the core cut the insert, for the screen to say so.
/// A delete is let through unasked: it never takes a title past the
/// limit, and a title already past it may always shrink.
///
/// It sits beside the field and not under `input/`, whose files hold no
/// Flutter: a formatter is the framework's own hook.
final class TitleInsertFormatter extends TextInputFormatter {
  TitleInsertFormatter({required this.ask, required this.onCut});

  final AskTitleInsertion ask;
  final void Function() onCut;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final selection = newValue.selection;
    final delta = diffTexts(
      oldValue.text,
      newValue.text,
      caret: selection.isCollapsed ? selection.baseOffset : null,
    );
    if (delta.inserted.isEmpty) {
      return newValue;
    }
    final answer = ask(_lengthLeft(oldValue.text, delta), delta.inserted);
    if (answer.cut) {
      onCut();
    }
    if (answer.text == delta.inserted) {
      return newValue;
    }
    return _withInsert(oldValue.text, newValue, delta, answer.text);
  }

  /// The title's scalars once the delta's removed range is gone.
  static int _lengthLeft(String before, TextDelta delta) {
    final removed =
        scalarsBefore(before, delta.removedEnd) -
        scalarsBefore(before, delta.start);
    return scalarLength(before) - removed;
  }

  /// [reported] with the core's [written] in place of what the keyboard
  /// inserted, and the caret, the selection and the composing region
  /// carried into the text drawn.
  static TextEditingValue _withInsert(
    String before,
    TextEditingValue reported,
    TextDelta delta,
    String written,
  ) {
    int carried(int offset) =>
        _carried(offset, delta.start, delta.inserted.length, written.length);
    final selection = reported.selection;
    final composing = reported.composing;
    final region = composing.isValid
        ? TextRange(
            start: carried(composing.start),
            end: carried(composing.end),
          )
        : TextRange.empty;
    return TextEditingValue(
      text:
          before.substring(0, delta.start) +
          written +
          before.substring(delta.removedEnd),
      selection: selection.isValid
          ? selection.copyWith(
              baseOffset: carried(selection.baseOffset),
              extentOffset: carried(selection.extentOffset),
            )
          : selection,
      composing: region.isCollapsed ? TextRange.empty : region,
    );
  }

  /// Where [offset], in the keyboard's value, stands in the value drawn:
  /// ahead of the insert unmoved, after it moved by the difference in
  /// length, and inside it held inside what was written.
  static int _carried(int offset, int start, int inserted, int written) {
    if (offset <= start) {
      return offset;
    }
    if (offset >= start + inserted) {
      return offset - inserted + written;
    }
    final inside = offset - start;
    return start + (inside < written ? inside : written);
  }
}
