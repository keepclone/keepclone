import 'dart:ui' show Offset;

/// Where one unchecked row stands on screen, measured on the **row** —
/// handle, box, field and the air around them — and never on its field.
///
/// A field is shorter than the row it stands in, and a drag aimed with
/// fields runs away from the finger (`mobile/doc/architecture/
/// editor.md`, "A drag measures the row, not the field").
typedef RowBox = ({double top, double height});

/// Which way a gesture on a handle turned out to go. Decided once, by
/// the first movement past the slop, and kept (V8).
enum DragAxis { undecided, vertical, sideways }

/// What a sideways release asks the core for.
enum SideStep { none, indent, outdent }

/// One drag on a row's handle, as a value: the rows as measured when it
/// started, which of them are lifted, and how far the pointer has gone.
///
/// **It answers geometry and nothing else.** Which gap the lifted rows
/// are over, how far every other row is drawn aside to open it, and
/// whether a drop there would ask for anything at all — all from the
/// rectangles and the pointer, with no core call. What the drop *means*
/// — where the rows land among their siblings, at what level — is the
/// core's answer to the one `Drag { line, gap }` it becomes.
final class ChecklistDrag {
  const ChecklistDrag({
    required this.boxes,
    required this.lifted,
    this.carried = 0,
    this.moved = Offset.zero,
    this.axis = DragAxis.undecided,
    this.slop = 18,
  });

  /// Every unchecked row, in the order the answer drew them.
  final List<RowBox> boxes;

  /// The index among [boxes] of the row whose handle was taken.
  final int lifted;

  /// How many rows right after it go with it: the rows the answer drew
  /// under a flat row. A nested row carries none.
  final int carried;

  /// The pointer's travel since the handle was taken.
  final Offset moved;

  final DragAxis axis;

  /// How far the pointer travels before the axis is decided.
  final double slop;

  /// The same drag, the pointer gone `delta` further.
  ChecklistDrag movedBy(Offset delta) {
    final next = moved + delta;
    return ChecklistDrag(
      boxes: boxes,
      lifted: lifted,
      carried: carried,
      moved: next,
      axis: axis == DragAxis.undecided ? _axisOf(next) : axis,
      slop: slop,
    );
  }

  DragAxis _axisOf(Offset travel) {
    if (travel.distance < slop) {
      return DragAxis.undecided;
    }
    return travel.dy.abs() >= travel.dx.abs()
        ? DragAxis.vertical
        : DragAxis.sideways;
  }

  int get _last => lifted + carried;

  bool _isLifted(int index) => index >= lifted && index <= _last;

  /// The height of what is lifted, the air between its rows included.
  double get liftedHeight =>
      boxes[_last].top + boxes[_last].height - boxes[lifted].top;

  /// How many rows not lifted stand above the lifted block's middle.
  int get _passed {
    final middle = boxes[lifted].top + moved.dy + liftedHeight / 2;
    var above = 0;
    for (var index = 0; index < boxes.length; index++) {
      final box = boxes[index];
      if (!_isLifted(index) && box.top + box.height / 2 < middle) {
        above += 1;
      }
    }
    return above;
  }

  /// The gap the lifted rows are over, counted as `Drag` counts it: in
  /// every unchecked row, 0 above the first and n below the last.
  int get gap {
    final passed = _passed;
    return passed <= lifted ? passed : passed + carried + 1;
  }

  /// Whether dropping here would ask for anything. The gaps above,
  /// between and below the lifted rows are their own, and a drop on one
  /// of them sends nothing (V2).
  bool get writes {
    if (axis != DragAxis.vertical) {
      return false;
    }
    final at = gap;
    return at < lifted || at > _last + 1;
  }

  /// How far down row `index` is drawn from where it stands: the lifted
  /// rows follow the pointer, and the rows between where they were and
  /// the gap step aside by the lifted block's height to open it.
  double shiftOf(int index) {
    if (axis != DragAxis.vertical) {
      return 0;
    }
    if (_isLifted(index)) {
      return moved.dy;
    }
    final passed = _passed;
    if (passed < lifted && index >= passed && index < lifted) {
      return liftedHeight;
    }
    if (passed > lifted && index > _last && index <= passed + carried) {
      return -liftedHeight;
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
