import 'dart:async';

import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart';

import 'drag/checklist_drag.dart';
import 'drag/dragging_row.dart';
import 'input/note_text.dart';
import 'open_note_editor.dart';
import 'widgets/checked_section.dart';
import 'widgets/checklist_row.dart';

/// The body while the note shows its checkboxes: the unchecked rows,
/// `List item`, and — when something is ticked — the checked section.
///
/// **It draws the answer and nothing else.** The rows are the core's
/// `uncheckedRows` and `checkedRows`, in the order they come, each
/// naming its line, the flat line it hangs under, and whether it is a
/// greyed parent. Nothing here decides which section a row is in,
/// which order they read in, or what a tick carries with it.
///
/// **A column, not a lazy list.** A row's field has to stay built while
/// it holds the focus: a lazy list disposes a row that scrolls out of
/// its cache, and the keyboard goes with it. A note is a handful of
/// items, and the one field this replaces was never lazy either.
class NoteChecklistBody extends StatefulWidget {
  const NoteChecklistBody({
    required this.editor,
    required this.readOnly,
    super.key,
  });

  final OpenNoteEditor editor;
  final bool readOnly;

  @override
  State<NoteChecklistBody> createState() => _NoteChecklistBodyState();
}

class _NoteChecklistBodyState extends State<NoteChecklistBody> {
  var _folded = false;
  ChecklistDrag? _drag;

  /// The view the rows were drawn from when the drag was lifted.
  int? _liftedIn;

  /// The row each line stands in, so a row keeps its element — and its
  /// field keeps the focus — when a tick sends it to the other section,
  /// and so a drag can measure the rows it passes.
  final _rowKeys = <int, GlobalKey>{};

  OpenNoteEditor get _editor => widget.editor;

  GlobalKey _keyOf(int line) => _rowKeys.putIfAbsent(line, GlobalKey.new);

  @override
  Widget build(BuildContext context) {
    final note = _editor.note;
    if (note == null) {
      return const SizedBox.shrink();
    }
    final ticked = note.checkedRows.where((row) => !row.context).length;
    // The fold belongs to a section on screen (V5): once the section is
    // gone, the next one opens unfolded, as it does when the note opens.
    if (ticked == 0) {
      _folded = false;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, row) in note.uncheckedRows.indexed)
          _unchecked(note, index, row),
        if (!widget.readOnly)
          AddListItemRow(onTap: () => unawaited(_editor.appendItem())),
        if (ticked > 0)
          CheckedSectionHeader(
            count: ticked,
            folded: _folded,
            onToggle: () => setState(() => _folded = !_folded),
          ),
        if (ticked > 0 && !_folded)
          for (final row in note.checkedRows) _checked(note, row),
      ],
    );
  }

  Widget _unchecked(Note note, int index, ChecklistRow row) {
    final field = _editor.rows.drawing(row.line);
    if (field == null) {
      return const SizedBox.shrink();
    }
    final drag = _drag;
    final lifted =
        drag != null &&
        index >= drag.lifted &&
        index <= drag.lifted + drag.carried;
    return DraggingRow(
      key: ValueKey(('unchecked', row.line)),
      offset: drag == null
          ? Offset.zero
          : Offset(
              index == drag.lifted
                  ? drag.sidewaysBy(ChecklistColumns.indent)
                  : 0,
              drag.shiftOf(index),
            ),
      lifted: lifted,
      child: KeyedSubtree(
        key: _keyOf(row.line),
        child: ChecklistRowView(
          field: field,
          checked: false,
          nested: row.parent != null,
          readOnly: widget.readOnly,
          handle: widget.readOnly ? null : _handle(note, index, row),
          onTick: () =>
              unawaited(_editor.setChecked(field.line, checked: true)),
          onClear: () => unawaited(_editor.deleteLine(field.line)),
        ),
      ),
    );
  }

  Widget _checked(Note note, ChecklistRow row) {
    if (row.context) {
      return ContextRowView(
        key: ValueKey(('context', row.line)),
        text: textOfLine(note.lines[row.line]),
      );
    }
    final field = _editor.rows.drawing(row.line);
    if (field == null) {
      return const SizedBox.shrink();
    }
    return KeyedSubtree(
      key: _keyOf(row.line),
      child: ChecklistRowView(
        field: field,
        checked: true,
        nested: row.parent != null,
        readOnly: widget.readOnly,
        onTick: () => unawaited(_editor.setChecked(field.line, checked: false)),
        onClear: () => unawaited(_editor.deleteLine(field.line)),
      ),
    );
  }

  Widget _handle(Note note, int index, ChecklistRow row) {
    final drawn = _drawn(note);
    final flat = row.parent == null;
    final view = _editor.shownView;
    final above = gapAbove(drawn, index);
    final below = gapBelow(drawn, index);
    return RowHandle(
      onStart: () => _lift(note, index),
      onMove: (delta) => setState(() => _drag = _drag?.movedBy(delta)),
      onEnd: ({required dropped}) => _dropped(row.line, dropped: dropped),
      onMoveUp: above == null
          ? null
          : () => _moving(() => _editor.drag(row.line, gap: above, view: view)),
      onMoveDown: below == null
          ? null
          : () => _moving(() => _editor.drag(row.line, gap: below, view: view)),
      // The first row has no row above to nest under, so it is not
      // offered: a screen reader reads out what it is given.
      onIndent: flat && index > 0
          ? () => _moving(() => _editor.indent(row.line, view: view))
          : null,
      onOutdent: flat
          ? null
          : () => _moving(() => _editor.outdent(row.line, view: view)),
    );
  }

  /// Sends a move only while the rows on screen are the answer's.
  ///
  /// A move names a line and a gap as the last answer drew them. A
  /// return typed since moves every line below it before the answer
  /// comes back, and that write is this device's own, so the view is
  /// still current and nothing would refuse the stale numbers: the core
  /// would move the row that now stands there. Until the answer redraws
  /// the rows — one round trip — the move is not taken, as a refused one
  /// is not (V9).
  void _moving(Future<void> Function() send) {
    if (_editor.rows.inStep) {
      unawaited(send());
    }
  }

  static List<DrawnRow> _drawn(Note note) => [
    for (final row in note.uncheckedRows) (line: row.line, parent: row.parent),
  ];

  /// Takes the drag: the unchecked rows measured as they stand, the row
  /// lifted, the rows the answer drew under it lifted with it, and the
  /// view those rows were drawn from — which the drop names.
  bool _lift(Note note, int index) {
    if (_drag != null || !_editor.rows.inStep) {
      return false;
    }
    final rows = note.uncheckedRows;
    final boxes = <RowBox>[];
    for (final row in rows) {
      final box = _keyOf(row.line).currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) {
        return false;
      }
      boxes.add((
        top: box.localToGlobal(Offset.zero).dy,
        height: box.size.height,
      ));
    }
    setState(() {
      _liftedIn = _editor.shownView;
      _drag = ChecklistDrag(
        boxes: boxes,
        lifted: index,
        carried: carriedBy(_drawn(note), index),
      );
    });
    return true;
  }

  /// The release: one `Drag` for a drop on a gap that is not the row's
  /// own, one `Indent` or `Outdent` for half a step sideways, and
  /// nothing for anything else.
  void _dropped(int line, {required bool dropped}) {
    final drag = _drag;
    setState(() => _drag = null);
    if (drag == null || !dropped) {
      return;
    }
    final view = _liftedIn;
    if (drag.writes) {
      unawaited(_editor.drag(line, gap: drag.gap, view: view));
      return;
    }
    switch (drag.sideStep(ChecklistColumns.indent)) {
      case SideStep.indent:
        unawaited(_editor.indent(line, view: view));
      case SideStep.outdent:
        unawaited(_editor.outdent(line, view: view));
      case SideStep.none:
        break;
    }
  }
}
