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
///
/// **A drop is drawn where it was let go until the answer is.** The
/// release sends one `Drag`, `Indent` or `Outdent` and keeps the drag's
/// last picture — the row in its gap, at its level — until the first
/// note drawn after the send completes, which replaces it whatever it
/// says, or a note whose rows are not the ones it was lifted over.
/// Nothing is lifted meanwhile.
///
/// **A row is keyed by its id, never by its line.** A line another
/// device adds above moves every line below it, and a row keyed by line
/// would be drawn by its neighbour's element and field. For the same
/// reason a drag, or a held drop, that sees the rows change under it is
/// let go: it measured the rows it was lifted over, by index.
class NoteChecklistBody extends StatefulWidget {
  const NoteChecklistBody({
    required this.editor,
    required this.readOnly,
    this.surface,
    super.key,
  });

  final OpenNoteEditor editor;
  final bool readOnly;

  /// The note's colour as the screen paints it, which the row in the
  /// hand is carried on and every quiet reader picks its ink by; null
  /// on Default.
  final Color? surface;

  @override
  State<NoteChecklistBody> createState() => _NoteChecklistBodyState();
}

class _NoteChecklistBodyState extends State<NoteChecklistBody> {
  /// `frontend/`'s figure for a note scrolled under a held drag.
  static const _autoScrollVelocity = 50.0;

  var _folded = false;
  ChecklistDrag? _drag;

  /// The id of the row in the hand, and the view the rows were drawn
  /// from when it was lifted.
  String? _liftedId;
  int? _liftedIn;

  /// The unchecked rows the drag was lifted over, as (id, parent): an
  /// answer drawing others ends the drag.
  List<(String, int?)>? _liftedOver;

  /// Where the lifted row stood when it was taken, and the portal that
  /// carries it above the others; one per drag.
  Rect? _slot;
  OverlayPortalController? _portal;

  /// Whether the lifted row's `X` was drawn when it was taken.
  var _clearAtLift = false;

  ScrollableState? _scrollable;
  EdgeDraggingAutoScroller? _autoScroller;
  var _scrollAtLift = 0.0;

  /// Whether the drag has been dropped and its picture is being held.
  var _held = false;

  /// The editor's note when the drop's send completed; the next one
  /// drawn is the answer, and lets the picture go.
  Note? _noteWhenSent;

  /// The element each row stands in, by the row's id, so a row keeps
  /// its element — and its field keeps the focus — when a tick sends it
  /// to the other section or a line comes or goes above it, and so a
  /// drag can measure the rows it passes.
  final _rowKeys = <String, GlobalKey>{};

  OpenNoteEditor get _editor => widget.editor;

  GlobalKey _keyOf(String id) => _rowKeys.putIfAbsent(id, GlobalKey.new);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollable = Scrollable.maybeOf(context);
  }

  @override
  void dispose() {
    _autoScroller?.stopAutoScroll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final note = _editor.note;
    if (note == null) {
      return const SizedBox.shrink();
    }
    _letGoOnceAnswered(note);
    _forgetRowsGone(note);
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
        ShiftedBy(
          shift: _drag?.tailShift ?? 0,
          slides: _sliding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.readOnly)
                AddListItemRow(
                  onTap: () => unawaited(_editor.appendItem()),
                  surface: widget.surface,
                ),
              if (ticked > 0)
                CheckedSectionHeader(
                  count: ticked,
                  folded: _folded,
                  onToggle: () => setState(() => _folded = !_folded),
                  surface: widget.surface,
                ),
              if (ticked > 0 && !_folded)
                for (final row in note.checkedRows) _checked(note, row),
            ],
          ),
        ),
      ],
    );
  }

  /// Ends the drag in the build that draws what replaces it: the answer
  /// to the drop, a note that no longer takes edits — whose handles are
  /// gone, and with them the gesture that would have ended it — or a
  /// note whose unchecked rows are not the ones the drag was lifted
  /// over. Before the drop that last one is a cancel: nothing is sent,
  /// and the drop would be refused anyway, its view having moved. After
  /// it, it is a note read before the drop reached the core, and its
  /// row drawn back at its old place for a round trip is the lesser
  /// wrong than a held picture painted on other rows.
  void _letGoOnceAnswered(Note note) {
    if (_drag == null) {
      return;
    }
    final sent = _noteWhenSent;
    if (widget.readOnly ||
        (sent != null && !identical(note, sent)) ||
        !_liftedOverRows(note)) {
      _letGo();
    }
  }

  bool _liftedOverRows(Note note) {
    final over = _liftedOver;
    return over != null && _sameRows(over, _rowsOf(note));
  }

  static List<(String, int?)> _rowsOf(Note note) => [
    for (final row in note.uncheckedRows) (row.id, row.parent),
  ];

  static bool _sameRows(List<(String, int?)> one, List<(String, int?)> two) {
    if (one.length != two.length) {
      return false;
    }
    for (var index = 0; index < one.length; index++) {
      if (one[index] != two[index]) {
        return false;
      }
    }
    return true;
  }

  /// Drops the element keys of rows the answer no longer draws, so a
  /// long session does not keep one for every row it ever drew.
  void _forgetRowsGone(Note note) {
    final drawn = {
      for (final row in [...note.uncheckedRows, ...note.checkedRows]) row.id,
    };
    _rowKeys.removeWhere((id, _) => !drawn.contains(id));
  }

  bool get _sliding => _drag != null && !_held;

  Widget _unchecked(Note note, int index, ChecklistRow row) {
    final field = _editor.rows.drawing(row.id);
    if (field == null) {
      return const SizedBox.shrink();
    }
    final drag = _drag;
    final lifted = drag != null && row.id == _liftedId;
    return DraggingRow(
      key: ValueKey(('unchecked', row.id)),
      shift: _shiftOf(drag, index, lifted: lifted),
      slides: _sliding,
      hidden: drag?.hides(index) ?? false,
      hand: lifted && !_held ? _inHand(drag) : null,
      surface: widget.surface,
      child: KeyedSubtree(
        key: _keyOf(row.id),
        child: ChecklistRowView(
          field: field,
          checked: false,
          nested: row.parent != null,
          readOnly: widget.readOnly,
          handle: widget.readOnly ? null : _handle(note, index, row),
          sideways: lifted ? _sidewaysOf(drag) : 0,
          showsClear: _clearShown(drag, lifted: lifted),
          surface: widget.surface,
          onTick: () =>
              unawaited(_editor.setChecked(field.line, checked: true)),
          onClear: () => unawaited(_editor.deleteLine(field.line)),
        ),
      ),
    );
  }

  double _shiftOf(ChecklistDrag? drag, int index, {required bool lifted}) {
    if (drag == null) {
      return 0;
    }
    return lifted ? drag.restingShift : drag.shiftOf(index);
  }

  double _sidewaysOf(ChecklistDrag drag) => _held
      ? drag.restingSideways(ChecklistColumns.indent)
      : drag.sidewaysBy(ChecklistColumns.indent);

  InHand _inHand(ChecklistDrag drag) =>
      InHand(portal: _portal!, slot: _slot!, top: drag.handTop);

  /// The drag never draws an `X`: none while it runs vertically, and
  /// otherwise only the one the row in the hand had when it was taken.
  bool? _clearShown(ChecklistDrag? drag, {required bool lifted}) {
    if (drag == null) {
      return null;
    }
    return lifted && drag.axis != DragAxis.vertical && _clearAtLift;
  }

  Widget _checked(Note note, ChecklistRow row) {
    if (row.context) {
      return ContextRowView(
        key: ValueKey(('context', row.id)),
        text: textOfLine(note.lines[row.line]),
      );
    }
    final field = _editor.rows.drawing(row.id);
    if (field == null) {
      return const SizedBox.shrink();
    }
    return KeyedSubtree(
      key: _keyOf(row.id),
      child: ChecklistRowView(
        field: field,
        checked: true,
        nested: row.parent != null,
        readOnly: widget.readOnly,
        onTick: () => unawaited(_editor.setChecked(field.line, checked: false)),
        onClear: () => unawaited(_editor.deleteLine(field.line)),
        surface: widget.surface,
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
      onMove: _moved,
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
      surface: widget.surface,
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
  /// lifted into the hand, the rows the answer drew under it carried
  /// with it, and the view those rows were drawn from — which the drop
  /// names.
  bool _lift(Note note, int index) {
    if (_drag != null || !_editor.rows.inStep) {
      return false;
    }
    final rows = note.uncheckedRows;
    final boxes = <Rect>[];
    for (final row in rows) {
      final box = _boxOf(row.id);
      if (box == null) {
        return false;
      }
      boxes.add(box);
    }
    final id = rows[index].id;
    setState(() {
      _liftedId = id;
      _liftedIn = _editor.shownView;
      _liftedOver = _rowsOf(note);
      _slot = boxes[index];
      _portal = OverlayPortalController()..show();
      _clearAtLift = _editor.rows.drawing(id)?.focusNode.hasFocus ?? false;
      _drag = ChecklistDrag(
        boxes: [for (final box in boxes) (top: box.top, height: box.height)],
        lifted: index,
        carried: carriedBy(_drawn(note), index),
        viewport: _viewport(),
      );
    });
    _followTheScroll();
    _hideSelectionControls(note);
    return true;
  }

  /// The caret's handles and its menu are drawn in the overlay above the
  /// route, so the row in the hand would pass under them. They are
  /// hidden at the lift; the caret, the focus and the keyboard stay.
  void _hideSelectionControls(Note note) {
    for (final row in [...note.uncheckedRows, ...note.checkedRows]) {
      final focus = _editor.rows.drawing(row.id)?.focusNode;
      if (focus != null && focus.hasFocus) {
        focus.context
            ?.findAncestorStateOfType<EditableTextState>()
            ?.hideToolbar();
      }
    }
  }

  Rect? _boxOf(String id) {
    final box = _keyOf(id).currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero) & box.size;
  }

  NoteViewport? _viewport() {
    final box = _scrollable?.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      return null;
    }
    final top = box.localToGlobal(Offset.zero).dy;
    return (top: top, bottom: top + box.size.height);
  }

  void _followTheScroll() {
    final scrollable = _scrollable;
    if (scrollable == null) {
      return;
    }
    _scrollAtLift = scrollable.position.pixels;
    _autoScroller = EdgeDraggingAutoScroller(
      scrollable,
      onScrollViewScrolled: _scrolled,
      velocityScalar: _autoScrollVelocity,
    );
  }

  void _moved(Offset delta) {
    final drag = _drag;
    if (drag == null || _held) {
      return;
    }
    setState(() => _drag = drag.movedBy(delta));
    _scrollAtTheEdge();
  }

  /// The note moved under a finger held at its edge: the gap is aimed
  /// again, as a moving finger aims it, and the scroll carries on.
  void _scrolled() {
    final drag = _drag;
    final scrollable = _scrollable;
    if (!mounted || drag == null || _held || scrollable == null) {
      return;
    }
    final by = scrollable.position.pixels - _scrollAtLift;
    setState(() => _drag = drag.scrolledBy(by));
    _scrollAtTheEdge();
  }

  /// Scrolls the note while the row under the finger — where the finger
  /// has it, not where the viewport holds it — is past an edge.
  void _scrollAtTheEdge() {
    final drag = _drag;
    final slot = _slot;
    if (drag == null || slot == null || drag.axis != DragAxis.vertical) {
      return;
    }
    final top = slot.top + drag.moved.dy;
    _autoScroller?.startAutoScrollIfNecessary(
      Rect.fromLTWH(slot.left, top, slot.width, slot.height),
    );
  }

  /// The release: one `Drag` for a drop on a gap that is not the row's
  /// own, one `Indent` or `Outdent` for half a step sideways, and
  /// nothing for anything else — which lets the drag go at once.
  void _dropped(int line, {required bool dropped}) {
    final drag = _drag;
    _autoScroller?.stopAutoScroll();
    if (drag == null || _held) {
      return;
    }
    final send = dropped ? _sendFor(line, drag) : null;
    if (send == null) {
      setState(_letGo);
      return;
    }
    setState(() => _held = true);
    _holdUntilAnswered(send());
  }

  Future<void> Function()? _sendFor(int line, ChecklistDrag drag) {
    final view = _liftedIn;
    if (drag.writes) {
      return () => _editor.drag(line, gap: drag.gap, view: view);
    }
    return switch (drag.sideStep(ChecklistColumns.indent)) {
      SideStep.indent => () => _editor.indent(line, view: view),
      SideStep.outdent => () => _editor.outdent(line, view: view),
      SideStep.none => null,
    };
  }

  /// Keeps the drop's picture until a note other than the editor's when
  /// the send completes is drawn, and lets it go in that build. The
  /// editor reads the note after every such send, so one comes. A note
  /// taken while the send was in flight is not the answer: nothing is
  /// read while an edit is in flight, so it was read before the drop
  /// reached the core, and letting go on it would put the row back at
  /// its old place for a round trip. A send that failed has no answer
  /// to wait for, and lets the picture go at once.
  void _holdUntilAnswered(Future<void> sent) {
    unawaited(
      sent.then(
        (_) {
          if (mounted && _held) {
            _noteWhenSent = _editor.note;
          }
        },
        onError: (Object error, StackTrace stack) {
          if (mounted) {
            setState(_letGo);
          }
          Error.throwWithStackTrace(error, stack);
        },
      ),
    );
  }

  void _letGo() {
    _autoScroller?.stopAutoScroll();
    _autoScroller = null;
    _drag = null;
    _liftedId = null;
    _liftedIn = null;
    _liftedOver = null;
    _slot = null;
    _portal = null;
    _held = false;
    _noteWhenSent = null;
  }
}
