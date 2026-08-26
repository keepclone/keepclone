import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/checklist_view.dart';
import '../line_reorder_controller.dart';
import '../line_reorder_drag.dart';

/// What every line of a note is wrapped in, so that a drag of one of them
/// can move the rest aside.
///
/// Four states, and a line is in exactly one of them:
///
/// - **nothing is being dragged**, and this is the block itself;
/// - **another unit is**, and the line is drawn aside by the dragged unit's
///   height, in the direction that opens the gap the drop would land in;
/// - **this line is the row under the finger**, and it is lifted out of its
///   own slot and drawn there, with the slot left standing at its height;
/// - **this line is nested under that row**, and it draws nothing while
///   keeping its slot. Google Keep carries the parent row alone too, so that
///   row is what the drop is aimed with and the note below the family is
///   drawn up over the slots it kept — a fold in paint rather than in
///   layout (`line_reorder_drag.dart`, `foldedHeight`).
///
/// **It wraps the *builder's* output, not a `blockWrapper`.** The wrapper
/// `AppFlowyEditor` applies reaches top-level blocks only — `PageBlockComponent`
/// maps it over the page's own children and nested lines never see it — while
/// a builder produces every node at every depth
/// (`frontend/doc/architecture/editor-screen.md`).
///
/// **The lifted line is the same element, moved.** `Node.key` is a
/// `GlobalKey`, so a second copy of a block cannot exist: an [OverlayPortal]
/// keeps the block where it is in the *element* tree — providers,
/// `Scrollable.of` and the theme all still resolve — while re-parenting its
/// render object into the overlay, above every line it is dragged over.
///
/// **The shift is paint, never layout.** A real gap would re-lay-out the
/// note on every re-aim and feed its own input back into the answer, and the
/// dragged line's slot standing empty at its measured height is what keeps
/// the note's extent, and its scroll, unchanged for the whole drag
/// (`line_reorder_drag.dart`).
class ReorderingLine extends StatefulWidget with BlockComponentWidget {
  const ReorderingLine({
    super.key,
    required this.block,
    required this.controller,
    required this.noteColour,
  });

  /// The block this line would be without a drag running.
  final BlockComponentWidget block;

  /// The drag every line of the note is listening to.
  final LineReorderController controller;

  /// What the note is painted on, so the lifted line carries its own
  /// background over the lines it passes rather than showing them through.
  final Color noteColour;

  @override
  Node get node => block.node;

  @override
  BlockComponentConfiguration get configuration => block.configuration;

  @override
  BlockComponentActionBuilder? get actionBuilder => block.actionBuilder;

  @override
  BlockComponentActionTrailingBuilder? get actionTrailingBuilder =>
      block.actionTrailingBuilder;

  @override
  bool get showActions => block.showActions;

  @override
  State<ReorderingLine> createState() => _ReorderingLineState();
}

class _ReorderingLineState extends State<ReorderingLine> {
  /// The notes list's figure for the same question: short enough to keep up
  /// with a finger, long enough to read as a movement rather than a flicker
  /// (`notes_list/widgets/settling_card.dart`).
  static const _settle = Duration(milliseconds: 180);

  final OverlayPortalController _portal = OverlayPortalController();

  LineReorderDrag? _drag;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onDrag);
    _drag = widget.controller.value;
    if (_lifted) _portal.show();
  }

  @override
  void didUpdateWidget(covariant ReorderingLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) return;
    oldWidget.controller.removeListener(_onDrag);
    widget.controller.addListener(_onDrag);
    _onDrag();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onDrag);
    // The note builds only what is near the viewport, so a drag that
    // auto-scrolls far enough from the slot it started in can outlive the
    // line it is carrying. It ends here rather than hanging.
    if (_lifted) widget.controller.releaseLift(widget.node);
    super.dispose();
  }

  bool get _lifted => _drag?.lifts(widget.node) ?? false;

  bool get _carried => _drag?.hides(widget.node) ?? false;

  /// Where this line is drawn from its own slot, which is nowhere unless
  /// another unit is being dragged past it.
  double get _shift => _drag?.shiftFor(widget.node) ?? 0;

  void _onDrag() {
    if (!mounted) return;
    final wasLifted = _lifted;
    setState(() => _drag = widget.controller.value);
    if (_lifted == wasLifted) return;
    // Never from inside a build: showing and hiding both mark the portal
    // itself as needing one. Every caller here is a gesture or a listener.
    _lifted ? _portal.show() : _portal.hide();
  }

  @override
  Widget build(BuildContext context) {
    // A line the dragged row carries with it draws nothing and keeps its
    // slot, which is what makes the gap the family's full height and leaves
    // the note's extent — and its scroll — where it was.
    if (_carried) {
      return Visibility(
        visible: false,
        maintainSize: true,
        maintainState: true,
        maintainAnimation: true,
        child: widget.block,
      );
    }
    if (!_lifted) return _asideBy(_shift);
    final drag = _drag!;
    final surface = BoxDecoration(
      color: widget.noteColour,
      boxShadow: AppTheme.liftedLine(Theme.of(context).colorScheme),
    );
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) => ValueListenableBuilder<Offset>(
        valueListenable: widget.controller.liftedAt,
        child: _underTheFinger(),
        builder: (context, at, child) => _carriedAt(
          _inOverlay(context, at),
          // Read in the frame both are measured in, so no conversion has to
          // be trusted to keep the two axes independent.
          at.dx - drag.origin.dx,
          drag,
          surface,
          child!,
        ),
      ),
      child: SizedBox(width: double.infinity, height: drag.size.height),
    );
  }

  /// The lifted line, placed at [at] in the overlay's own coordinates.
  ///
  /// **Edge to edge.** What is being carried is a row of the note, not the
  /// column its words are set in, so the surface runs the note's full width
  /// while the line keeps the place on it that it had before it was picked
  /// up — which is [at]`.dx`, the note's own inset, read in the same frame
  /// the row is placed in.
  ///
  /// The line is held to the width it was measured at rather than stretched
  /// to the surface: a row re-wrapping to a different number of visual lines
  /// the moment it is grabbed is not the row the user took hold of.
  ///
  /// **[sideways] is paint and never layout**, the rule the shift the other
  /// lines take already follows. A sideways drag nudges the row towards the
  /// level it would take, and a row laid out that far in would be a row the
  /// note is one indent step too narrow for — which is an overflow rather
  /// than a nudge, and would re-wrap the very words it is carrying.
  Widget _carriedAt(
    Offset at,
    double sideways,
    LineReorderDrag drag,
    BoxDecoration surface,
    Widget line,
  ) => Positioned(
    left: 0,
    right: 0,
    top: at.dy,
    child: DecoratedBox(
      decoration: surface,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: at.dx - sideways),
          Transform.translate(
            offset: Offset(sideways, 0),
            child: SizedBox(width: drag.size.width, child: line),
          ),
        ],
      ),
    ),
  );

  /// [global] in the coordinates the overlay positions its children in.
  ///
  /// The drag is measured globally, because that is the one frame the note,
  /// the pointer and the scroll all agree in. The overlay it lands in is the
  /// note's own rather than the route's, and that one does not start at the
  /// screen's origin — the app bar sits above it and the note's inset beside
  /// it — so a global offset used raw displaces the line by exactly the
  /// distance between the two origins, and the row slides out from under the
  /// finger holding it (`note_editor_screen.dart`, `_UnderTheBars`).
  Offset _inOverlay(BuildContext context, Offset global) {
    final theatre = Overlay.of(context).context.findRenderObject();
    if (theatre is! RenderBox || !theatre.hasSize) return global;
    return theatre.globalToLocal(global);
  }

  /// The block, drawn [shift] from where it sits.
  ///
  /// Animated so that a re-aim reads as the lines moving aside — and *not*
  /// animated back at the end of a drag: by then the document has already
  /// been reordered, and tweening a stale offset home would drag every line
  /// through a position it no longer has.
  Widget _asideBy(double shift) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: shift),
    duration: _drag == null ? Duration.zero : _settle,
    curve: Curves.easeOut,
    // Built once and handed through: the child is a whole line of a note,
    // and rebuilding it per frame of a slide is the expensive way to move a
    // picture.
    child: widget.block,
    builder: (context, at, child) =>
        Transform.translate(offset: Offset(0, at), child: child),
  );

  /// The line itself, as it is drawn in the air — everything about it that
  /// does not depend on where the finger has got to.
  ///
  /// **It carries its own dim, and only over the content.** The `Opacity` a
  /// ticked line is faded by is applied around the block *in the note*, and
  /// the overlay does not hang under it, so a ticked line lifted out would
  /// come back to full strength in the user's hand
  /// (`note_editor_style.dart`, `noteLineWrapper`). It goes inside the
  /// surface [_carriedAt] draws rather than around it, which is also where it
  /// is in the note: what fades is the words and the box, never what they sit
  /// on.
  ///
  /// Pointerless: the recognizer that is moving it holds the pointer already,
  /// and nothing else on the line is meant to answer while it is in the air.
  Widget _underTheFinger() => IgnorePointer(
    child: Opacity(
      opacity: ChecklistView.isChecked(widget.node)
          ? AppTheme.checkedLineOpacity
          : 1.0,
      child: widget.block,
    ),
  );
}
