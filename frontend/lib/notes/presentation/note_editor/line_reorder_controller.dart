import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../domain/checklist_view.dart';
import 'line_reorder_drag.dart';

/// How fast a drag held against an edge of the note scrolls it.
///
/// Material's own figure for a reorderable list, which is also what the
/// notes list drags cards at (`notes_list/notes_list_screen.dart`).
const _autoScrollVelocity = 50.0;

/// One drag of one line, from the grab to the drop.
///
/// Owned by the editor screen for its lifetime and handed to the block
/// builders, so every line of the note can listen to it: a line either draws
/// itself aside or lifts itself into the overlay
/// (`widgets/reordering_line.dart`), and the handle in front of it is what
/// starts the whole thing (`widgets/note_drag_handle.dart`).
///
/// **The pointer's position is a second listenable.** Following a finger
/// changes only where the lifted line is drawn, and rebuilding every line of
/// the note sixty times a second to move one of them is the expensive way to
/// do it.
///
/// **The drag ends rather than surviving a new [EditorState].** A version
/// arriving from the account replaces the whole state and the document with
/// it, and everything held here is a `Node` out of the old one
/// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
class LineReorderController extends ChangeNotifier
    implements ValueListenable<LineReorderDrag?> {
  /// The drag in progress, or null while no line is held.
  @override
  LineReorderDrag? get value => _drag;
  LineReorderDrag? _drag;

  /// Where the lifted line is drawn, in global coordinates.
  ValueListenable<Offset> get liftedAt => _liftedAt;
  final ValueNotifier<Offset> _liftedAt = ValueNotifier(Offset.zero);

  EditorState? _editorState;
  ScrollableState? _scrollable;
  EdgeDraggingAutoScroller? _autoScroller;

  /// The siblings the drag moves [_drag] among, and how tall each one is —
  /// null for one the note has not built yet.
  List<Node> _siblings = const [];
  List<double?> _heights = const [];

  /// The last pointer position, kept because auto-scroll moves the note
  /// under a finger that has not moved and the answer has to be worked out
  /// again from where it still is.
  Offset? _pointer;

  bool _disposed = false;

  /// Takes hold of [line] at [globalPosition], and answers the [Drag] the
  /// handle's recognizer drives — or null when the note cannot be measured,
  /// which is the one case where nothing should happen at all.
  ///
  /// Everything the drag needs is read here and never again: the geometry is
  /// honest exactly while no preview is translating the lines it is measured
  /// from (`line_reorder_drag.dart`).
  ///
  /// **One line at a time.** A second finger on a second handle is declined
  /// rather than taking over: the geometry the first drag was measured with
  /// describes a note that is already showing a preview.
  Drag? grab({
    required Node line,
    required EditorState editorState,
    required BuildContext context,
    required Offset globalPosition,
  }) {
    if (_drag != null) return null;
    final siblings = line.parent?.children;
    final box = _boxOf(line);
    final scrollable = Scrollable.maybeOf(context);
    if (siblings == null || box == null || scrollable == null) return null;
    final from = siblings.indexOf(line);
    if (from < 0) return null;
    final origin = box.localToGlobal(Offset.zero);
    _editorState = editorState;
    _scrollable = scrollable;
    _siblings = siblings;
    _heights = [for (final sibling in siblings) _boxOf(sibling)?.size.height];
    _pointer = globalPosition;
    _autoScroller = EdgeDraggingAutoScroller(
      scrollable,
      onScrollViewScrolled: _reaim,
      velocityScalar: _autoScrollVelocity,
    );
    _liftedAt.value = origin;
    _show(
      LineReorderDrag(
        line: line,
        from: from,
        target: from,
        centres: _centresFrom(_heights, from),
        size: box.size,
        grab: globalPosition - origin,
        origin: origin,
        startScrollOffset: scrollable.position.pixels,
      ),
    );
    return _LineDrag(this);
  }

  /// Ends the drag because the lifted line has left the widget tree.
  ///
  /// The note is a `ScrollablePositionedList` and builds only what is near
  /// the viewport, so a drag auto-scrolling far enough away from the slot it
  /// started in eventually takes that slot — and the line drawn out of it —
  /// with it. Nothing is written: an abandoned drag leaves the note exactly
  /// as it was, which is what a version arriving mid-drag does too.
  ///
  /// Deferred by a frame because this arrives while the tree is locked: the
  /// element is being unmounted, and telling the other lines to settle back
  /// now would be a `setState` the framework refuses.
  void releaseLift(Node line) {
    if (_drag == null || !_drag!.lifts(line)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => cancel());
  }

  /// Ends a drag that began on a document the note no longer shows.
  ///
  /// The preview goes, the lifted line goes, and nothing is written: the
  /// nodes it was about belong to a state that has been replaced.
  void endUnlessOn(EditorState editorState) {
    if (_drag == null || identical(_editorState, editorState)) return;
    cancel();
  }

  /// Ends the drag without applying it.
  void cancel() {
    _autoScroller?.stopAutoScroll();
    _autoScroller = null;
    _scrollable = null;
    _editorState = null;
    _siblings = const [];
    _heights = const [];
    _pointer = null;
    _show(null);
  }

  @override
  void dispose() {
    _disposed = true;
    _autoScroller?.stopAutoScroll();
    _liftedAt.dispose();
    super.dispose();
  }

  /// The finger has moved: the lifted line follows it, the note scrolls if
  /// the finger is against an edge, and the drag re-aims.
  void _moveTo(Offset globalPosition) {
    final drag = _drag;
    if (drag == null) return;
    _pointer = globalPosition;
    _liftedAt.value = drag.topLeftAt(globalPosition);
    _autoScroller?.startAutoScrollIfNecessary(drag.boundsAt(globalPosition));
    _reaim();
  }

  /// Which slot the line is over now, and the preview that says so.
  ///
  /// Also the auto-scroller's callback: the note moving under a stationary
  /// finger changes the answer exactly as the finger moving does.
  void _reaim() {
    final pointer = _pointer;
    final scrollable = _scrollable;
    if (_drag == null || pointer == null || scrollable == null) return;
    if (_measureWhatIsNewlyBuilt()) {
      final placed = _drag!;
      _show(
        placed.towards(
          placed.target,
          centres: _centresFrom(_heights, placed.from),
        ),
      );
    }
    final drag = _drag!;
    final aimed = drag.targetAt(pointer, scrollable.position.pixels);
    if (aimed != drag.target) _show(drag.towards(aimed));
  }

  /// The drop: one move for a line that would land somewhere else, and
  /// nothing at all for a drag that ended where it began.
  void _drop() {
    final drag = _drag;
    final editorState = _editorState;
    cancel();
    if (drag == null || editorState == null || !drag.moves) return;
    unawaited(ChecklistView(editorState).moveLine(drag.line, drag.target));
  }

  /// Measures the siblings the note has built since the grab.
  ///
  /// A line far outside the viewport is not laid out, so it has no height to
  /// aim at until auto-scroll brings it in. A *size* read mid-drag is honest
  /// where a position is not, which is why this fills in heights and
  /// [_centresFrom] turns them back into places.
  bool _measureWhatIsNewlyBuilt() {
    var measured = false;
    for (var index = 0; index < _heights.length; index++) {
      if (_heights[index] != null) continue;
      final height = _boxOf(_siblings[index])?.size.height;
      if (height == null) continue;
      _heights[index] = height;
      measured = true;
    }
    return measured;
  }

  void _show(LineReorderDrag? drag) {
    // A drag can outlive this controller by one frame: [releaseLift] defers
    // its end past a tree the framework had locked, and the screen it belongs
    // to may be the thing that locked it.
    if (_disposed || identical(_drag, drag)) return;
    _drag = drag;
    notifyListeners();
  }

  /// Each sibling's centre, measured down from the dragged line's own top.
  ///
  /// Stacked outwards from that line rather than read off the screen one by
  /// one: the preview translates the very lines this measures, so only the
  /// first reading is trustworthy and everything after it is arithmetic. A
  /// sibling whose height is still unknown ends the run in its direction —
  /// there is nothing to stack the next one onto.
  static List<double?> _centresFrom(List<double?> heights, int from) {
    final centres = List<double?>.filled(heights.length, null);
    centres[from] = heights[from]! / 2;
    var top = 0.0;
    for (var index = from + 1; index < heights.length; index++) {
      final own = heights[index];
      if (own == null) break;
      top += heights[index - 1]!;
      centres[index] = top + own / 2;
    }
    top = 0;
    for (var index = from - 1; index >= 0; index--) {
      final own = heights[index];
      if (own == null) break;
      top -= own;
      centres[index] = top + own / 2;
    }
    return centres;
  }

  /// What [node] is rendered as, or null while the note has not built it.
  ///
  /// `Node.key` sits on the block's own widget, so the box this answers
  /// covers the line and everything nested under it — which is exactly what
  /// a move takes along.
  static RenderBox? _boxOf(Node node) {
    final render = node.key.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.hasSize || !render.attached) {
      return null;
    }
    return render;
  }
}

/// What the recognizer on a handle drives once it has claimed the pointer.
class _LineDrag implements Drag {
  const _LineDrag(this._controller);

  final LineReorderController _controller;

  @override
  void update(DragUpdateDetails details) =>
      _controller._moveTo(details.globalPosition);

  @override
  void end(DragEndDetails details) => _controller._drop();

  @override
  void cancel() => _controller.cancel();
}
