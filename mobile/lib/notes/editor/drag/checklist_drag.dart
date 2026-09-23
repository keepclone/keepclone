import 'dart:ui' show Offset;

/// Where one unchecked row stands on screen, measured on the **row** —
/// handle, box, field and the air around them — and never on its field.
///
/// A field is shorter than the row it stands in, and a drag aimed with
/// fields runs away from the finger (`mobile/doc/architecture/
/// editor.md`, "A drag measures the row, not the field").
typedef RowBox = ({double top, double height});

/// The part of the screen the note scrolls in, in global coordinates:
/// what the row in the hand is held inside.
typedef NoteViewport = ({double top, double bottom});

/// Which way a gesture on a handle turned out to go. Decided once, by
/// the first movement past the slop, and kept (V8).
enum DragAxis { undecided, vertical, sideways }

/// What a sideways release asks the core for.
enum SideStep { none, indent, outdent }

/// One drag on a row's handle, as a value: the rows as measured when it
/// started, which of them are lifted, how far the pointer has gone and
/// how far the note has scrolled under it.
///
/// **It answers geometry and nothing else.** Which gap the row in the
/// hand is over, how far every other row is drawn aside to open it, and
/// whether a drop there would ask for anything at all — all from the
/// rectangles, the pointer and the scroll, with no core call. What the
/// drop *means* — where the rows land among their siblings, at what
/// level — is the core's answer to the one `Drag { line, gap }` it
/// becomes.
///
/// **A family is folded into its head, in paint.** Once the drag runs
/// vertically the rows under the lifted one draw nothing and keep their
/// slots, and every row below them is drawn up by their height
/// ([foldedHeight]). The row in the hand is the head alone, and so is
/// the gap it opens; the note's extent, and its scroll, do not move.
final class ChecklistDrag {
  const ChecklistDrag({
    required this.boxes,
    required this.lifted,
    this.carried = 0,
    this.moved = Offset.zero,
    this.scrolled = 0,
    this.axis = DragAxis.undecided,
    this.slop = 18,
    this.viewport,
  });

  /// Every unchecked row, in the order the answer drew them, measured
  /// in global coordinates when the drag was lifted.
  final List<RowBox> boxes;

  /// The index among [boxes] of the row whose handle was taken.
  final int lifted;

  /// How many rows right after it go with it: the rows the answer drew
  /// under a flat row. A nested row carries none.
  final int carried;

  /// The pointer's travel since the handle was taken.
  final Offset moved;

  /// How far the note has scrolled since the lift, down positive.
  final double scrolled;

  final DragAxis axis;

  /// How far the pointer travels before the axis is decided.
  final double slop;

  /// What the row in the hand is held inside, or null for nowhere.
  final NoteViewport? viewport;

  /// The same drag, the pointer gone `delta` further.
  ChecklistDrag movedBy(Offset delta) {
    final next = moved + delta;
    return _with(
      moved: next,
      axis: axis == DragAxis.undecided ? _axisOf(next) : axis,
    );
  }

  /// The same drag, the note scrolled `by` since the lift.
  ChecklistDrag scrolledBy(double by) => _with(scrolled: by);

  ChecklistDrag _with({Offset? moved, double? scrolled, DragAxis? axis}) =>
      ChecklistDrag(
        boxes: boxes,
        lifted: lifted,
        carried: carried,
        moved: moved ?? this.moved,
        scrolled: scrolled ?? this.scrolled,
        axis: axis ?? this.axis,
        slop: slop,
        viewport: viewport,
      );

  DragAxis _axisOf(Offset travel) {
    if (travel.distance < slop) {
      return DragAxis.undecided;
    }
    return travel.dy.abs() >= travel.dx.abs()
        ? DragAxis.vertical
        : DragAxis.sideways;
  }

  bool get _vertical => axis == DragAxis.vertical;

  int get _last => lifted + carried;

  bool _inFamily(int index) => index >= lifted && index <= _last;

  /// The height of the row in the hand, and of the gap it opens.
  double get headHeight => boxes[lifted].height;

  /// How far the rows below the family are drawn up while it is folded:
  /// the rows it carries, the air between them included.
  double get foldedHeight {
    final last = boxes[_last];
    return last.top + last.height - boxes[lifted].top - headHeight;
  }

  /// Whether row `index` is folded into the row in the hand: one the
  /// head carries, once the drag runs vertically.
  bool hides(int index) => _vertical && index > lifted && index <= _last;

  /// Where the top of the row in the hand is drawn, in global
  /// coordinates: under the finger, held inside the [viewport].
  double get handTop {
    final top = boxes[lifted].top + (_vertical ? moved.dy : 0);
    final within = viewport;
    if (within == null) {
      return top;
    }
    final lowest = within.bottom - headHeight;
    return lowest < within.top ? within.top : top.clamp(within.top, lowest);
  }

  /// How many rows outside the family stand above the middle of the row
  /// in the hand: the rows below the family counted where the fold
  /// draws them, and the scroll since the lift added back.
  int get _passed {
    final middle = handTop + scrolled + headHeight / 2;
    var above = 0;
    for (var index = 0; index < boxes.length; index++) {
      if (_inFamily(index)) {
        continue;
      }
      final box = boxes[index];
      final top = box.top - (index > _last && _vertical ? foldedHeight : 0);
      if (top + box.height / 2 < middle) {
        above += 1;
      }
    }
    return above;
  }

  /// The gap the row in the hand is over, counted as `Drag` counts it:
  /// in every unchecked row, 0 above the first and n below the last.
  int get gap {
    final passed = _passed;
    return passed <= lifted ? passed : passed + carried + 1;
  }

  /// Whether dropping here would ask for anything. The gaps above,
  /// between and below the lifted rows are their own, and a drop on one
  /// of them sends nothing (V2).
  bool get writes {
    if (!_vertical) {
      return false;
    }
    final at = gap;
    return at < lifted || at > _last + 1;
  }

  /// How far down row `index` is drawn from where it stands: the rows
  /// below the family drawn up by the fold, and the rows between the
  /// family's place and the gap stepped aside by the head's height to
  /// open it. The family's own rows are not drawn aside.
  double shiftOf(int index) {
    if (!_vertical || _inFamily(index)) {
      return 0;
    }
    final folded = index > _last ? -foldedHeight : 0.0;
    final passed = _passed;
    if (passed < lifted && index >= passed && index < lifted) {
      return folded + headHeight;
    }
    if (passed > lifted && index > _last && index <= passed + carried) {
      return folded - headHeight;
    }
    return folded;
  }

  /// How far down everything drawn after the unchecked rows is drawn:
  /// up by the fold, once the drag runs vertically.
  double get tailShift => _vertical ? -foldedHeight : 0;

  /// How far down from its own slot the lifted row stands in the gap it
  /// is over: where the drop's picture draws it until the answer.
  double get restingShift {
    if (!_vertical) {
      return 0;
    }
    final passed = _passed;
    final top = boxes[lifted].top;
    if (passed < lifted) {
      return boxes[passed].top - top;
    }
    if (passed > lifted) {
      final above = boxes[passed + carried];
      return above.top + above.height - foldedHeight - headHeight - top;
    }
    return 0;
  }

  /// How far sideways the lifted row is drawn, held to one step either
  /// way: one level is all a checklist has.
  double sidewaysBy(double step) =>
      axis == DragAxis.sideways ? moved.dx.clamp(-step, step) : 0;

  /// What a release asks for. Half a step is the line between the two
  /// levels: the row snaps to whichever it is nearer, as `frontend/`'s
  /// does. Whether the row can take it is the core's to say.
  SideStep sideStep(double step) {
    if (axis != DragAxis.sideways) {
      return SideStep.none;
    }
    if (moved.dx >= step / 2) {
      return SideStep.indent;
    }
    if (moved.dx <= -step / 2) {
      return SideStep.outdent;
    }
    return SideStep.none;
  }

  /// Where the drop's picture draws the lifted row sideways: one step
  /// in or out for the level it asked for, and nowhere for none.
  double restingSideways(double step) => switch (sideStep(step)) {
    SideStep.indent => step,
    SideStep.outdent => -step,
    SideStep.none => 0,
  };
}

/// One unchecked row as drawn: its line, and the flat line it hangs
/// under — the two fields of the answer a move reads.
typedef DrawnRow = ({int line, int? parent});

/// How many rows right after row `index` the answer drew under it: the
/// rows a flat row takes with it. A nested row takes none.
int carriedBy(List<DrawnRow> rows, int index) {
  final row = rows[index];
  if (row.parent != null) {
    return 0;
  }
  var carried = 0;
  while (index + carried + 1 < rows.length &&
      rows[index + carried + 1].parent == row.line) {
    carried += 1;
  }
  return carried;
}

/// The gap a screen reader's `Move up` drops row `index` into, or null
/// where there is nothing to pass: a flat row goes above the flat row
/// before it, a nested row above the sibling before it — the same drop
/// a finger would make, one family at a time.
int? gapAbove(List<DrawnRow> rows, int index) {
  final parent = rows[index].parent;
  for (var above = index - 1; above >= 0; above--) {
    if (rows[above].parent == parent) {
      return above;
    }
    if (parent != null) {
      return null;
    }
  }
  return null;
}

/// The gap `Move down` drops row `index` into, or null at the end of its
/// run: past the whole of the next flat family for a flat row, past the
/// next sibling for a nested one. A nested row is not moved past its
/// last sibling, where the drop would make it flat.
int? gapBelow(List<DrawnRow> rows, int index) {
  final row = rows[index];
  final next = index + carriedBy(rows, index) + 1;
  if (next >= rows.length || rows[next].parent != row.parent) {
    return null;
  }
  final after = next + carriedBy(rows, next) + 1;
  if (row.parent != null &&
      (after >= rows.length || rows[after].parent != row.parent)) {
    return null;
  }
  return after;
}
