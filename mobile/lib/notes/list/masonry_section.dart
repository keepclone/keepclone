import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/core_bindings.dart' as core;
import 'drag/card_drag.dart';
import 'drag/floating_card.dart';
import 'drag/settling_card.dart';
import 'layout/masonry_grid_delegate.dart';
import 'layout/masonry_layout.dart';
import 'layout/note_card_metrics.dart';
import 'selection.dart';
import 'widgets/note_card.dart';

/// What the screen answers a drag in a section with.
///
/// A section handed none offers none: its cards keep the long press that
/// selects and nothing else, which is how every sort but the manual one,
/// the archive and a label view have no drag.
@immutable
final class SectionDrag {
  const SectionDrag({required this.onLift, required this.onDrop});

  /// The press has turned into a drag: the selection it made ends, and
  /// the view stops redrawing under the finger.
  final VoidCallback onLift;

  /// The finger has lifted. A null [CardMove] is a drop that moves
  /// nothing. The section holds the dropped order until this completes,
  /// which is once the core's answer has been drawn or refused.
  final Future<void> Function(CardMove? move) onDrop;
}

/// One section's cards — the pinned ones or the others — packed from
/// heights worked out before any card is built, and the drag of one of
/// them to a new place among the rest.
///
/// The metrics instance is kept across rebuilds by a
/// [NoteCardMetricsCache], so a column toggle one way and back measures
/// nothing twice, and a changed range that replaced one card measures
/// that card and not the account.
///
/// **A drag stays in its section.** It works on this section's cards
/// alone, its pointer is read against this section's layout alone, and
/// the neighbours a drop names are two of these cards or `null` at their
/// ends (`mobile/doc/architecture/notes-list.md`).
class MasonrySection extends StatefulWidget {
  const MasonrySection({
    required this.cards,
    required this.selection,
    required this.columnCount,
    required this.onTap,
    required this.onPress,
    this.drag,
    super.key,
  });

  final List<core.Card> cards;

  /// Read only for each card's border. Selection is not a layout input:
  /// nothing about it reaches the heights the packer is given.
  final NotesSelection selection;
  final int columnCount;
  final void Function(core.Card card) onTap;
  final void Function(core.Card card) onPress;

  /// Null where no card may be dragged.
  final SectionDrag? drag;

  @override
  State<MasonrySection> createState() => _MasonrySectionState();
}

class _MasonrySectionState extends State<MasonrySection> {
  final _kept = NoteCardMetricsCache();

  /// The gap between two cards is the two margins meeting, so the
  /// spacings the packer is given are zero and the card's own margin is
  /// the whole of it.
  static const _spacing = 0.0;

  /// Pixels a second, as `EdgeDraggingAutoScroller` reads it.
  static const _autoScrollVelocity = 50.0;

  /// What the section was last drawn as: the order, the layout packed
  /// from it, the metrics that measured it, and the target a drag was
  /// aimed at then. A pointer is read against the layout on screen, and
  /// these are it until the next build.
  var _drawn = const <core.Card>[];
  MasonryLayout? _layout;
  NoteCardMetrics? _metrics;
  int? _drawnTarget;

  /// The drag in progress, or null when no card is in the hand.
  _Lifted? _lifted;

  /// The order a drop left, by id, held until the core's answer to it
  /// has been drawn. Without it the card would go back to its old slot
  /// when the finger lifts and move again when the answer lands.
  List<String>? _held;

  @override
  void dispose() {
    final lifted = _lifted;
    if (lifted != null) {
      lifted.release();
      // The pause the lift took is lifted with it.
      unawaited(lifted.handlers.onDrop(null));
    }
    super.dispose();
  }

  /// The order to draw: the preview mid-drag, the held order after a
  /// drop, and otherwise the core's.
  List<core.Card> get _order {
    final lifted = _lifted;
    if (lifted != null) return lifted.drag.previewOrder(lifted.base);
    return _heldOrder() ?? widget.cards;
  }

  /// [widget.cards] in the held order, or null when there is none or
  /// the cards are no longer the ones it was taken over.
  List<core.Card>? _heldOrder() {
    final held = _held;
    if (held == null || held.length != widget.cards.length) return null;
    final byId = {for (final card in widget.cards) card.id: card};
    final ordered = [for (final id in held) ?byId[id]];
    return ordered.length == held.length ? ordered : null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.cards.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverLayoutBuilder(
      builder: (context, constraints) =>
          _grid(context, constraints.crossAxisExtent),
    );
  }

  Widget _grid(BuildContext context, double width) {
    final metrics = _measure(context, width);
    final order = _order;
    final layout = MasonryLayout(
      heights: [for (final card in order) metrics.heightOf(card)],
      columnCount: widget.columnCount,
      width: width,
      crossAxisSpacing: _spacing,
      mainAxisSpacing: _spacing,
    );
    _drawn = order;
    _layout = layout;
    _metrics = metrics;
    _drawnTarget = _lifted?.drag.target;
    return SliverGrid(
      gridDelegate: MasonryGridDelegate(layout),
      delegate: SliverChildBuilderDelegate(
        (context, index) =>
            _slot(order[index], layout.rectOf(index).topLeft, metrics),
        childCount: order.length,
        // Without it a re-pack rebuilds each slot at its new index: the
        // slide has no state to start from, and the dragged card's
        // recognizer is disposed with its element, so the drop is never
        // heard.
        findChildIndexCallback: _indexOf,
      ),
    );
  }

  NoteCardMetrics _measure(BuildContext context, double width) {
    final columnWidth = MasonryLayout.columnWidthFor(
      width: width,
      columnCount: widget.columnCount,
      crossAxisSpacing: _spacing,
    );
    final metrics = _kept.take(
      NoteCardMetrics.of(context, columnWidth: columnWidth),
    );
    metrics.retain(widget.cards);
    return metrics;
  }

  /// Which slot a card is in now, so it keeps its element across a
  /// re-pack.
  int? _indexOf(Key key) {
    if (key is! ValueKey<String>) return null;
    final index = _drawn.indexWhere((card) => card.id == key.value);
    return index < 0 ? null : index;
  }

  Widget _slot(core.Card card, Offset placedAt, NoteCardMetrics metrics) {
    return _Slot(
      key: ValueKey(card.id),
      dragged: card.id == _lifted?.drag.noteId,
      placedAt: placedAt,
      child: _cardFor(card, metrics),
    );
  }

  NoteCard _cardFor(core.Card card, NoteCardMetrics metrics) {
    final drags = widget.drag != null || _lifted != null;
    return NoteCard(
      card: card,
      preview: metrics.planFor(card),
      attachments: metrics.attachmentsFor(card),
      onTap: () => widget.onTap(card),
      selected: widget.selection.contains(card.id),
      onLongPressStart: (_) => widget.onPress(card),
      onLongPressMoveUpdate: drags
          ? (details) => _pressMoved(card, details)
          : null,
      onLongPressEnd: drags ? (_) => _dropped() : null,
      onLongPressCancel: drags ? _cancelled : null,
    );
  }

  /// The finger moving on a held card: the start of a drag once it is
  /// past the slop, and the drag itself after that. Below the slop this
  /// is still the long press that selected the card.
  ///
  /// The lift is tried again on every move until it takes, so a press
  /// refused while an answer was out lifts the card late, in the same
  /// press, once the answer lands and the finger moves again.
  void _pressMoved(core.Card card, LongPressMoveUpdateDetails details) {
    final lifted = _lifted;
    if (lifted == null) {
      if (details.offsetFromOrigin.distance < kTouchSlop) return;
      _lift(card, details);
      return;
    }
    lifted.pointer = details.globalPosition;
    lifted.floating.moveTo(details.globalPosition - lifted.drag.grab);
    lifted.autoScroller.startAutoScrollIfNecessary(lifted.floating.globalRect);
    _aim();
  }

  /// Takes the card out of its slot and puts a copy of it under the
  /// finger.
  ///
  /// The card's own box is read here and never again: the detector's
  /// local position says where the card is before anything re-packs,
  /// and the layout says where its slot is, which fixes the origin.
  void _lift(core.Card card, LongPressMoveUpdateDetails details) {
    final handlers = widget.drag;
    final layout = _layout;
    final metrics = _metrics;
    final scrollable = Scrollable.maybeOf(context);
    final from = _drawn.indexWhere((drawn) => drawn.id == card.id);
    if (handlers == null || layout == null || metrics == null) return;
    if (scrollable == null || from < 0) return;
    // An answer is still out: the order drawn is the held one, which the
    // core has not confirmed, and neighbours read from it could be an
    // out-of-order pair. The press stays a selection until it lands.
    if (_held != null) return;
    final slot = layout.rectOf(from);
    final cardAt = details.globalPosition - details.localPosition;
    handlers.onLift();
    setState(() {
      _lifted = _Lifted(
        drag: CardDrag(
          noteId: card.id,
          from: from,
          target: from,
          grab: details.localPosition,
          origin: cardAt - slot.topLeft,
          startScrollOffset: scrollable.position.pixels,
        ),
        base: _drawn,
        handlers: handlers,
        floating: _float(card, metrics, at: cardAt, size: slot.size),
        autoScroller: EdgeDraggingAutoScroller(
          scrollable,
          onScrollViewScrolled: _scrolled,
          velocityScalar: _autoScrollVelocity,
        ),
        pointer: details.globalPosition,
      );
    });
  }

  /// The copy in the hand: the selected border, solid, lifted by a
  /// shadow off a list whose cards are all flat, and nothing to press
  /// on it.
  FloatingCard _float(
    core.Card card,
    NoteCardMetrics metrics, {
    required Offset at,
    required Size size,
  }) => FloatingCard.show(
    context,
    at: at,
    size: size,
    card: NoteCard(
      card: card,
      preview: metrics.planFor(card),
      attachments: metrics.attachmentsFor(card),
      onTap: () {},
      selected: true,
      inHand: true,
    ),
  );

  /// The list has moved under a finger that has not: aim again, and
  /// hand the auto-scroller the card where it now is, or it stops once
  /// the rect it last had is on screen.
  void _scrolled() {
    final lifted = _lifted;
    if (lifted == null) return;
    lifted.autoScroller.startAutoScrollIfNecessary(lifted.floating.globalRect);
    _aim();
  }

  /// Works out which slot the pointer is over and re-packs only when
  /// that changed.
  ///
  /// The pointer is read against the layout on screen, which was packed
  /// for [_drawnTarget]; two moves inside one frame would otherwise read
  /// the second against a preview that is not drawn yet.
  void _aim() {
    final lifted = _lifted;
    final layout = _layout;
    final scrollable = Scrollable.maybeOf(context);
    if (lifted == null || layout == null || scrollable == null) return;
    final drawn = lifted.drag.towards(_drawnTarget ?? lifted.drag.target);
    final point = drawn.pointerInLayout(
      lifted.pointer,
      scrollable.position.pixels,
    );
    final aimed = drawn.towardsPreviewIndex(layout.insertionIndexAt(point));
    if (aimed.target == lifted.drag.target) return;
    setState(() => lifted.drag = aimed);
  }

  /// The finger lifted: one move for a card that moved, nothing for one
  /// that ended where it began, and the dropped order held until the
  /// answer. A press that never became a drag has nothing to drop.
  ///
  /// The neighbours are the ones the person saw, kept only where they
  /// are still in the section as the view holds it now
  /// (`CardDrag.moveAcross`).
  void _dropped() {
    final lifted = _lifted;
    if (lifted == null) return;
    lifted.release();
    final ids = [for (final card in widget.cards) card.id];
    final move = lifted.drag.moveAcross(
      seen: [for (final card in lifted.base) card.id],
      now: ids,
    );
    final held = move?.appliedTo(ids);
    setState(() {
      _lifted = null;
      _held = held;
    });
    unawaited(_awaitAnswer(lifted.handlers, move, held));
  }

  /// The system took the pointer: a drop nowhere. The copy goes, the
  /// card is back in its slot, the scroll stops, the view resumes, and
  /// nothing is sent.
  void _cancelled() {
    final lifted = _lifted;
    if (lifted == null) return;
    lifted.release();
    setState(() => _lifted = null);
    unawaited(lifted.handlers.onDrop(null));
  }

  /// Lets go of [held] once the screen has the core's answer drawn: the
  /// core's order then, or the old one if the move was refused.
  Future<void> _awaitAnswer(
    SectionDrag handlers,
    CardMove? move,
    List<String>? held,
  ) async {
    try {
      await handlers.onDrop(move);
    } finally {
      if (mounted && held != null && identical(_held, held)) {
        setState(() => _held = null);
      }
    }
  }
}

/// The state of one drag, from the lift to the drop.
final class _Lifted {
  _Lifted({
    required this.drag,
    required this.base,
    required this.handlers,
    required this.floating,
    required this.autoScroller,
    required this.pointer,
  });

  /// Replaced each time the target changes.
  CardDrag drag;

  /// The section as it was drawn at the lift, which the preview is
  /// drawn from. The pause stops every redraw but one already in flight
  /// at the lift, so the drop reads the section afresh.
  final List<core.Card> base;

  /// Taken at the lift, so the drop reaches whoever the lift told.
  final SectionDrag handlers;
  final FloatingCard floating;
  final EdgeDraggingAutoScroller autoScroller;

  /// The last global pointer, kept because the auto-scroller moves the
  /// list under a finger that has not moved.
  Offset pointer;

  void release() {
    autoScroller.stopAutoScroll();
    floating.remove();
  }
}

/// A card in its slot: sliding when a re-pack moves it, and painting
/// nothing while it is the one in the hand.
///
/// **The dragged card stays in the tree.** Its slot draws nothing — the
/// copy on the overlay is what the finger holds, and the gap is the
/// preview of where it lands — but the gesture is running on *this*
/// card's recognizer. A slot emptied to a box, or an element the sliver
/// drops once it is scrolled out of its cache, disposes that recognizer
/// and the drop is never heard; so it is kept alive while it is dragged.
class _Slot extends StatefulWidget {
  const _Slot({
    required this.dragged,
    required this.placedAt,
    required this.child,
    super.key,
  });

  final bool dragged;
  final Offset placedAt;
  final Widget child;

  @override
  State<_Slot> createState() => _SlotState();
}

class _SlotState extends State<_Slot> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.dragged;

  @override
  void didUpdateWidget(covariant _Slot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dragged != widget.dragged) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Opacity(
      opacity: widget.dragged ? 0 : 1,
      child: SettlingCard(placedAt: widget.placedAt, child: widget.child),
    );
  }
}
