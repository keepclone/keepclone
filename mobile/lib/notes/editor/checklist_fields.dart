import 'package:flutter/widgets.dart';

import 'note_body_controller.dart';
import 'widgets/caret_anchor.dart';

/// One checklist row's field: its controller, its focus, and what the
/// shell last accepted from it.
///
/// **[id] is what the row is, and [line] only where it stands.** The
/// field is kept by the id the core answers for the row, so a line added
/// or removed above hands this field no other row's text, and the
/// keyboard composing in it is not restarted.
///
/// **[line] is the index of this row's line in the body the editor is
/// showing**, which is not always the note the core last answered: a
/// return typed in a row above adds a line before the answer comes
/// back, and every row below it moves down one. The editor keeps the
/// two in step, because an offset computed from a stale index lands in
/// somebody else's line.
final class RowField {
  RowField({
    required this.id,
    required this.line,
    required KeyEventResult Function(RowField row, KeyEvent event) onKey,
  }) {
    focusNode = FocusNode(onKeyEvent: (_, event) => onKey(this, event));
  }

  /// The row's `ChecklistRow.id`: the same for as long as the core
  /// answers this row, wherever its line moves.
  final String id;

  int line;

  /// The row's line in the note the core last answered. It parts from
  /// [line] between a return typed above and the answer that redraws
  /// the rows.
  late int answeredLine = line;
  final controller = NoteBodyController();
  late final FocusNode focusNode;

  /// What the `#` picker reads this row's caret from and follows. It
  /// holds nothing to dispose, and goes with the row.
  final anchor = CaretAnchor();

  /// The row's text as the shell last accepted it: the diff baseline,
  /// as `_shown` is for the body's one field.
  var shown = '';
  var shownSelection = const TextSelection.collapsed(offset: -1);

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}

/// The fields of the rows the checklist draws, keyed by the row's id.
///
/// It holds no rule about which rows there are — the editor hands it
/// the rows the core's answer names. What it owns is the lifetime: a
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

  var _rows = <String, RowField>{};
  var _retired = <RowField>[];

  /// The field standing on `line` of the body the editor shows now,
  /// which a return typed above moves before the core answers.
  RowField? operator [](int line) {
    for (final row in _rows.values) {
      if (row.line == line) {
        return row;
      }
    }
    return null;
  }

  /// The field drawing the row the last answer named `id`. A drawn row
  /// is looked up by its id and never by its line: a return typed above
  /// moves [RowField.line] on at once, and a line another device added
  /// above moves the line the answer names, and either way the field on
  /// that line is another row's.
  RowField? drawing(String id) => _rows[id];

  /// Whether every row still stands on the line the last answer named
  /// it by — false between a line break typed and the answer to it.
  bool get inStep => _rows.values.every((row) => row.line == row.answeredLine);

  /// Whether `row` is still one this editor draws. A field the answer
  /// dropped can keep the focus for a frame, and what it reports then
  /// names a line that is now another row's.
  bool holds(RowField row) => identical(_rows[row.id], row);

  Iterable<RowField> get all => _rows.values;

  bool get isEmpty => _rows.isEmpty;

  /// The row holding the focus, or null when none does.
  RowField? get focused {
    for (final row in _rows.values) {
      if (row.focusNode.hasFocus) {
        return row;
      }
    }
    return null;
  }

  /// Makes the fields exactly `rows`: a field kept where the row
  /// already had one, made where it had none, retired where the row is
  /// no longer drawn. A kept field stands on the line the answer names.
  void keep(Iterable<({String id, int line})> rows) {
    _disposeRetired();
    final next = <String, RowField>{};
    for (final (:id, :line) in rows) {
      next[id] = (_rows.remove(id) ?? _made(id, line))
        ..line = line
        ..answeredLine = line;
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
  }

  RowField _made(String id, int line) {
    final row = RowField(id: id, line: line, onKey: onKey);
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
