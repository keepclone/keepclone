import 'dart:ui' show Offset, Rect, Size;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/painting.dart' show Axis;

import 'widgets/note_line_gutter.dart';

/// One drag of one line, as a value: the geometry it was taken hold of with,
/// which way it turned out to run, and what it is currently aimed at.
///
/// No widget and no render object — it turns a pointer position into either
/// a slot among the note's units or a level of nesting, and that answer into
/// how far each line is drawn aside. `line_reorder_controller.dart` measures
/// the note and applies the drop; this says what the drag means.
///
/// **A unit is not always one line.** A line heading a family takes the run
/// nested under it, so that drag moves the whole family — while what is
/// drawn under the finger is the head row alone, which is what Google Keep
/// carries too. **The family folds to match it**: the rows under the head
/// draw nothing and the note below them is drawn up over their slots, so the
/// space the family left, the gap the preview opens and the row in the
/// reader's hand are one and the same size, and the drop unfolds it
/// ([foldedHeight]). A line heading no family moves among units of one,
/// which is what lets it be dropped inside a family. Which of the two this
/// drag got was decided at the grab (`notes/domain/checklist_order.dart`).
///
/// **The first movement decides the axis, and it is held for the rest of the
/// gesture.** Sideways means one level of nesting and downwards means a new
/// place in the note; a drag that could change its mind halfway would answer
/// a slow diagonal grab with whichever meaning the finger last leaned into.
///
/// **The geometry is captured once, at the grab, and re-anchored only by the
/// scroll.** Every position here is measured before the preview exists,
/// because the preview translates the lines it is measuring: a rect read
/// through a `Transform` is the rect that transform put there, so reading
/// live would feed the answer back into its own input and the gap would
/// flicker between two slots under a finger that is not moving. What moves
/// the captured frame afterwards is the scroll, and that is a number anybody
/// can read (`frontend/doc/architecture/editor-screen.md`).
class LineReorderDrag {
  LineReorderDrag({
    required this.line,
    required this.units,
    required this.from,
    required this.target,
    required this.centres,
    required this.size,
    required this.unitHeight,
    required this.foldedHeight,
    required this.grab,
    required this.origin,
    required this.startScrollOffset,
    required this.mayIndent,
    required this.mayOutdent,
    this.axis,
  }) : _unitOf = _placesIn(units);

  /// The line under the finger, which is the head of the unit it moves.
  final Node line;

  /// The units the drag moves among, in the order the note reads them
  /// (`ChecklistOrder.unitsFor`).
  final List<List<Node>> units;

  /// Where the dragged unit sits among them, as the note stood at the grab.
  final int from;

  /// Where it would land, counted among **the units it is not in** — so
  /// [from] is the drop that writes nothing, in either direction
  /// (`notes/domain/checklist_view.dart`).
  final int target;

  /// Each unit's centre, measured down from the dragged unit's own top, in
  /// the note as it stood at the grab — and as the preview draws it, which
  /// is the same note with the dragged family folded into its head.
  ///
  /// **Rows stacked from an anchor on the block.** What is stacked is the
  /// slot each unit occupies, while the anchor the stack starts at is
  /// [origin] — the top of the block, which stands centred in a taller row.
  /// So every centre here is half that difference low, and so is the centre
  /// [targetAt] compares them against: the two are read in one frame and the
  /// anchor cancels.
  ///
  /// Null for a unit the note had not built: a line far outside the viewport
  /// has no height to aim at until auto-scroll brings it in.
  final List<double?> centres;

  /// How big the block under the finger is — the unit's head alone, as it is
  /// painted, which is what the drag carries.
  ///
  /// Not the row it stood in: a checklist line is centred in one at least
  /// `noteBoxedLineMinHeight` tall, and what the drop has to make room for is
  /// [unitHeight].
  final Size size;

  /// How tall the unit stands while it is in the air: the head's own row,
  /// whatever the unit holds. It is the slot the unit leaves behind, the gap
  /// the drop lands in, and how far the lines it passes are drawn aside.
  final double unitHeight;

  /// How much of the unit is folded away while it is in the air — the rows
  /// nested under the head, and nothing at all for a unit of one.
  ///
  /// **The fold is paint, like every other movement here.** The rows keep
  /// their slots and draw nothing, and the whole note *below* the unit is
  /// drawn this far up instead ([shiftFor]) — so what the reader sees is a
  /// family collapsed into the row in their hand, while the note's extent,
  /// and its scroll, have not moved. Folding it in layout would shorten the
  /// note, and a note already scrolled to its end answers that by sliding
  /// out from under the finger holding it.
  final double foldedHeight;

  /// Where inside that row the finger took hold, so the same point stays
  /// under the pointer for the whole drag.
  final Offset grab;

  /// The dragged block's top-left in global coordinates, at the grab, which
  /// is the anchor [centres] are stacked from.
  final Offset origin;

  /// What the note was scrolled to at the same moment.
  final double startScrollOffset;

  /// Whether dragging right, or left, means anything for this line
  /// (`ChecklistOrder.canIndent`).
  final bool mayIndent;
  final bool mayOutdent;

  /// Which way this drag runs, or null until its first movement says.
  final Axis? axis;

  final Map<Node, int> _unitOf;

  /// The same drag, aimed at [target] — and, when a unit has been laid out
  /// since the grab, re-placed against [centres] that now know about it.
  LineReorderDrag towards(int target, {List<double?>? centres}) =>
      _sameBut(target: target, centres: centres);

  /// The same drag, with its axis decided — if the finger has gone far
  /// enough from where it took hold to say which axis that is.
  ///
  /// Whichever of the two the movement is longer in wins, so a diagonal grab
  /// comes out as the gesture it leans into rather than as whichever axis
  /// was tested first.
  LineReorderDrag decidedAt(Offset globalPosition) {
    if (axis != null) return this;
    final moved = globalPosition - origin - grab;
    if (moved.distance < kTouchSlop) return this;
    return _sameBut(
      axis: moved.dx.abs() > moved.dy.abs() ? Axis.horizontal : Axis.vertical,
    );
  }

  /// Whether a drop now would move the unit at all.
  bool get moves => target != from;

  /// Whether [node] is the row under the finger.
  bool lifts(Node node) => identical(node, line);

  /// Whether [node] rides along with the row under the finger and so draws
  /// nothing: a line nested under it, which Keep does not carry visibly
  /// either.
  ///
  /// Its slot stays, which is what keeps the note's extent unchanged — and
  /// the note below is drawn over it, so what the reader sees is the family
  /// folded away ([foldedHeight]).
  bool hides(Node node) => !lifts(node) && _unitOf[node] == from;

  /// Whether [node] is one of the lines this drag moves aside.
  bool shifts(Node node) {
    final unit = _unitOf[node];
    return unit != null && unit != from;
  }

  /// Which slot the unit is aimed at, with the pointer at [globalPosition]
  /// and the note scrolled to [scrollOffset].
  ///
  /// A unit counts as passed once the dragged one's centre is below its
  /// centre, both read in the layout the note had at the grab — which is why
  /// the answer is the same whether the finger moved down or the note
  /// scrolled up under it.
  int targetAt(Offset globalPosition, double scrollOffset) {
    final centre = _topAt(globalPosition, scrollOffset) + unitHeight / 2;
    var slot = 0;
    for (var unit = 0; unit < centres.length; unit++) {
      if (unit == from) continue;
      final other = centres[unit];
      // A unit the note never built has no centre to compare against. It is
      // still on one side of this one or the other, and its index is what
      // says which — an unmeasured unit is always outside the run of
      // measured ones around [from].
      if (other == null ? unit < from : other < centre) slot++;
    }
    return slot;
  }

  /// How far the line [node] is drawn from where it sits, while this drag
  /// runs.
  ///
  /// The dragged unit's own slot does not move: it renders nothing, and the
  /// units between it and the target pass through it. Everything either side
  /// stays put, so the note's total extent — and its scroll — is the same for
  /// the whole drag, and the gap that opens is the slot the unit would land
  /// in.
  ///
  /// **Everything below the unit is also drawn up by [foldedHeight]**, which
  /// is what closes the empty rows a folded family leaves. A line above it
  /// takes no part of that: the fold is under the head and nothing above it
  /// has moved.
  ///
  /// Nothing moves at all until the drag is known to run downwards — the
  /// fold included, so a press that turns out to be a sideways one never
  /// folds a family it is not going to carry anywhere.
  double shiftFor(Node node) {
    final unit = _unitOf[node];
    if (unit == null || unit == from || axis != Axis.vertical) return 0;
    final folded = unit > from ? -foldedHeight : 0.0;
    final without = unit < from ? unit : unit - 1;
    if (without >= from && without < target) return folded - unitHeight;
    if (without >= target && without < from) return folded + unitHeight;
    return folded;
  }

  /// How far sideways the row is drawn, with the pointer at [globalPosition].
  ///
  /// One level of nesting and no further, and nothing at all in a direction
  /// this line cannot go: a row that followed the finger somewhere it cannot
  /// be dropped would be promising a gesture with no answer.
  double sidewaysAt(Offset globalPosition) {
    if (axis != Axis.horizontal) return 0;
    final moved = globalPosition.dx - origin.dx - grab.dx;
    return moved.clamp(
      mayOutdent ? -NoteLineGutter.indentStep : 0.0,
      mayIndent ? NoteLineGutter.indentStep : 0.0,
    );
  }

  /// The level the line takes when the finger lifts at [globalPosition], or
  /// null when the row did not travel far enough to mean anything.
  ///
  /// Half a step is the line between the two: the row snaps to whichever
  /// side of it the gesture ended on.
  int? indentAfter(Offset globalPosition) {
    final sideways = sidewaysAt(globalPosition);
    if (sideways >= NoteLineGutter.indentStep / 2) return 1;
    if (sideways <= -NoteLineGutter.indentStep / 2) return 0;
    return null;
  }

  /// Where the lifted row is drawn, with the pointer at [globalPosition].
  ///
  /// A vertical drag keeps the column it started in, and a horizontal one
  /// keeps the row: each axis moves the row in its own and holds it in the
  /// other, which is what makes the locked axis visible rather than merely
  /// true. Before the first movement has decided, the row has not moved at
  /// all.
  Offset topLeftAt(Offset globalPosition) => switch (axis) {
    Axis.vertical => Offset(origin.dx, globalPosition.dy - grab.dy),
    Axis.horizontal => Offset(
      origin.dx + sidewaysAt(globalPosition),
      origin.dy,
    ),
    null => origin,
  };

  /// What the lifted row covers there, which is what the auto-scroller is
  /// asked to keep inside the note.
  Rect boundsAt(Offset globalPosition) => topLeftAt(globalPosition) & size;

  /// The dragged unit's current top, measured in the frame [centres] are in.
  double _topAt(Offset globalPosition, double scrollOffset) =>
      globalPosition.dy -
      grab.dy -
      origin.dy +
      (scrollOffset - startScrollOffset);

  LineReorderDrag _sameBut({int? target, List<double?>? centres, Axis? axis}) =>
      LineReorderDrag(
        line: line,
        units: units,
        from: from,
        target: target ?? this.target,
        centres: centres ?? this.centres,
        size: size,
        unitHeight: unitHeight,
        foldedHeight: foldedHeight,
        grab: grab,
        origin: origin,
        startScrollOffset: startScrollOffset,
        mayIndent: mayIndent,
        mayOutdent: mayOutdent,
        axis: axis ?? this.axis,
      );

  /// Which unit each line belongs to, by identity: a `Node` carries no
  /// equality of its own, and every line of the note asks this on every
  /// frame of a drag.
  static Map<Node, int> _placesIn(List<List<Node>> units) {
    final places = Map<Node, int>.identity();
    for (var unit = 0; unit < units.length; unit++) {
      for (final line in units[unit]) {
        places[line] = unit;
      }
    }
    return places;
  }
}
