import 'package:flutter/widgets.dart';

import 'note_body_controller.dart';

/// One checklist row's field: its controller, its focus, and what the
/// shell last accepted from it.
///
/// **[line] is the index of this row's line in the body the editor is
/// showing**, which is not always the note the core last answered: a
/// return typed in a row above adds a line before the answer comes
/// back, and every row below it moves down one. The editor keeps the
/// two in step, because an offset computed from a stale index lands in
/// somebody else's line.
final class RowField {
  RowField({
    required this.line,
    required KeyEventResult Function(RowField row, KeyEvent event) onKey,
  }) {
    focusNode = FocusNode(onKeyEvent: (_, event) => onKey(this, event));
  }

  int line;

  /// The row's line in the note the core last answered, which is what
  /// the drawn rows name. It parts from [line] between a return typed
  /// above and the answer that redraws the rows.
  late int answeredLine = line;
  final controller = NoteBodyController();
  late final FocusNode focusNode;

  /// The row's text as the shell last accepted it: the diff baseline,
  /// as `_shown` is for the body's one field.
  var shown = '';
  var shownSelection = const TextSelection.collapsed(offset: -1);

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}

/// The fields of the rows the checklist draws, keyed by line.
///
/// It holds no rule about which rows there are — the editor hands it
/// the lines the core's answer names. What it owns is the lifetime: a
/// row that goes is **retired, not disposed**, because the widget that
/// was drawing it is still in the tree until the next frame and a
/// disposed controller throws when that widget lets go of it. Retired
/// fields are disposed on the next change, by which time nothing draws
/// them.
final class ChecklistFields {
  ChecklistFields({
    required this.onKey,
    required this.onReported,
    required this.onFocus,
  });

  final KeyEventResult Function(RowField row, KeyEvent event) onKey;
  final void Function(RowField row) onReported;
  final void Function(RowField row) onFocus;

  var _rows = <int, RowField>{};
  var _retired = <RowField>[];

  RowField? operator [](int line) => _rows[line];

  /// The field drawing the row the last answer named `line`. A return
  /// typed above moves [RowField.line] on at once, and the rows on
  /// screen are still the answer's until the next one: looked up by
  /// the current index, every row below the return would draw its
  /// neighbour's field for that frame.
  RowField? drawing(int answeredLine) {
    for (final row in _rows.values) {
      if (row.answeredLine == answeredLine) {
        return row;
      }
    }
    return null;
  }

  /// Whether every row still stands on the line the last answer named
  /// it by — false between a line break typed and the answer to it.
  bool get inStep => _rows.values.every((row) => row.line == row.answeredLine);

  /// Whether `row` is still one this editor draws. A field the answer
  /// dropped can keep the focus for a frame, and what it reports then
  /// names a line that is now another row's.
  bool holds(RowField row) => identical(_rows[row.line], row);

  Iterable<RowField> get all => _rows.values;

  bool get isEmpty => _rows.isEmpty;

  /// Whether the input method holds a region in any row. While one
  /// does, nothing is written into any of them (V10, F113's rule).
  bool get anyComposing =>
      _rows.values.any((row) => row.controller.isComposing);

  /// The row holding the focus, or null when none does.
  RowField? get focused {
    for (final row in _rows.values) {
      if (row.focusNode.hasFocus) {
        return row;
      }
    }
    return null;
  }

  /// Makes the fields exactly `lines`: a field kept where the line
  /// already had one, made where it had none, retired where the line
  /// is no longer drawn.
  void keep(Iterable<int> lines) {
    _disposeRetired();
    final next = <int, RowField>{};
    for (final line in lines) {
      next[line] = (_rows.remove(line) ?? _made(line))..answeredLine = line;
    }
    _retired = [..._rows.values];
    _rows = next;
  }

  /// Every row after `line` moves down by `by` lines, which is what a
  /// line break typed into `line` does to the body before the core has
  /// answered it.
  void shiftAfter(int line, int by) {
    if (by == 0) {
      return;
    }
    for (final row in _rows.values) {
      if (row.line > line) {
        row.line += by;
      }
    }
    _rows = {for (final row in _rows.values) row.line: row};
  }

  RowField _made(int line) {
    final row = RowField(line: line, onKey: onKey);
    row.controller.addListener(() => onReported(row));
    row.focusNode.addListener(() => onFocus(row));
    return row;
  }

  void _disposeRetired() {
    for (final row in _retired) {
      row.dispose();
    }
    _retired = [];
  }

  void dispose() {
    _disposeRetired();
    for (final row in _rows.values) {
      row.dispose();
    }
    _rows = {};
  }
}
