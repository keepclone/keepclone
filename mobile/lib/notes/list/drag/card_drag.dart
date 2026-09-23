import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

/// What a drop asks the core to do: put [noteId] between two cards of
/// its own section, named by id, `null` at that section's ends.
///
/// The shell names neighbours and nothing else: the core reads what
/// the two carry and places the note between them (ADR-0015).
@immutable
final class CardMove {
  const CardMove({
    required this.noteId,
    required this.previousNoteId,
    required this.nextNoteId,
  });

  final String noteId;
  final String? previousNoteId;
  final String? nextNoteId;

  @override
  bool operator ==(Object other) =>
      other is CardMove &&
      other.noteId == noteId &&
      other.previousNoteId == previousNoteId &&
      other.nextNoteId == nextNoteId;

  @override
  int get hashCode => Object.hash(noteId, previousNoteId, nextNoteId);

  @override
  String toString() => 'CardMove($noteId, $previousNoteId, $nextNoteId)';

  /// [sectionIds] with the note put where this move puts it: after its
  /// previous neighbour, else before its next, else last.
  List<String> appliedTo(List<String> sectionIds) {
    final others = [
      for (final id in sectionIds)
        if (id != noteId) id,
    ];
    final previous = previousNoteId;
    final next = nextNoteId;
    final at = previous != null
        ? others.indexOf(previous) + 1
        : next != null
        ? others.indexOf(next)
        : others.length;
    return others..insert(at < 0 ? others.length : at, noteId);
  }
}

/// One drag of one card, as a value: where it started, where it is
/// heading, and the frame the pointer is read in.
///
/// No widget and no order key. It works on one section's ids — the pinned
/// cards or the others, never both — turns a global pointer into the
/// packed area's coordinates, and answers the order a drop would leave
/// and the two neighbours it would name. `MasonryLayout` answers where
/// the cards are; this answers what the drag means.
///
/// **The anchor is captured once, at the lift, and never derived
/// again.** The card's own box gives the packed area's origin exactly
/// once — before anything re-packs — as the card's top-left less the
/// rect the layout has it in. After that only the scroll moves it, and
/// the scroll offset is a number anybody can read.
@immutable
final class CardDrag {
  const CardDrag({
    required this.noteId,
    required this.from,
    required this.target,
    required this.grab,
    required this.origin,
    required this.startScrollOffset,
  });

  /// The note under the finger.
  final String noteId;

  /// Where that note sat in its section when the drag began.
  final int from;

  /// Where it would land, as an insertion index in `0..length`.
  final int target;

  /// Where inside the card the finger took hold of it, so the same point
  /// of the card stays under the finger for the whole drag.
  final Offset grab;

  /// The packed area's top-left in global coordinates, at the lift.
  final Offset origin;

  /// What the list was scrolled to at the same moment.
  final double startScrollOffset;

  CardDrag towards(int target) => CardDrag(
    noteId: noteId,
    from: from,
    target: target,
    grab: grab,
    origin: origin,
    startScrollOffset: startScrollOffset,
  );

  /// The same drag, aimed at [previewIndex] — an insertion index read
  /// off the layout the *preview* is packed into.
  ///
  /// The two index spaces differ by one slot, on one side of the note:
  /// the preview already has it out of [from] and in at its target, so
  /// an index read there is put back into the order [previewOrder]
  /// expects. It is also what keeps the target still under a finger
  /// that is not moving: a pointer over the card's own slot resolves to
  /// either side of it, and both come back as the target it has.
  CardDrag towardsPreviewIndex(int previewIndex) {
    final here = target > from ? target - 1 : target;
    final gap = previewIndex > here ? previewIndex - 1 : previewIndex;
    return towards(gap >= from ? gap + 1 : gap);
  }

  /// Whether a drop now would move the note at all. An insertion index
  /// either side of its own position leaves it where it is.
  bool get moves => target != from && target != from + 1;

  /// [globalPosition] in the packed area's own coordinates, with the
  /// list scrolled to [scrollOffset].
  ///
  /// The scroll term is what keeps an auto-scrolling drag honest: the
  /// cards slide under a finger that has not moved, and the index under
  /// it changes because of that.
  Offset pointerInLayout(Offset globalPosition, double scrollOffset) =>
      globalPosition - origin + Offset(0, scrollOffset - startScrollOffset);

  /// [section] as it would read with the card dropped where it is aimed.
  List<T> previewOrder<T>(List<T> section) {
    if (from < 0 || from >= section.length) return section;
    final reordered = [...section];
    final moved = reordered.removeAt(from);
    // An insertion index counts positions in the list the note is still
    // in, so every slot past its own has shifted down by one.
    reordered.insert(target > from ? target - 1 : target, moved);
    return reordered;
  }

  /// The move a drop now asks for, with the section drawn at the lift
  /// ([seen]) no longer the one the view holds ([now]).
  ///
  /// The pause stops every redraw but one already in flight at the
  /// lift, and that one can take a card out of the section mid-drag —
  /// pinned on another device, say. The neighbours are the ones the
  /// person saw either side of the gap, each replaced by the nearest
  /// card beyond it that is still in [now]: a card that left is
  /// skipped, never named. A drop on the card's own slot, as the person
  /// saw it, asks for nothing, and so does a note no longer in the
  /// section.
  CardMove? moveAcross({
    required List<String> seen,
    required List<String> now,
  }) {
    final wanted = moveIn(seen);
    if (wanted == null || !now.contains(noteId)) return null;
    final preview = previewOrder(seen);
    final at = preview.indexOf(noteId);
    final kept = {...now}..remove(noteId);
    final previous = _nearest(preview.take(at).toList().reversed, kept);
    final next = _nearest(preview.skip(at + 1), kept);
    return _inOrder(now, previous, next);
  }

  /// The first of [ids] still in [kept], or null when none is.
  static String? _nearest(Iterable<String> ids, Set<String> kept) {
    for (final id in ids) {
      if (kept.contains(id)) return id;
    }
    return null;
  }

  /// The move naming [previous] and [next], with the next taken from
  /// [now] after the previous when the two are no longer in that order
  /// there: the core does not check the order it is given.
  CardMove _inOrder(List<String> now, String? previous, String? next) {
    final others = [
      for (final id in now)
        if (id != noteId) id,
    ];
    final before = previous == null ? -1 : others.indexOf(previous);
    final after = next == null ? others.length : others.indexOf(next);
    return CardMove(
      noteId: noteId,
      previousNoteId: previous,
      nextNoteId: after > before ? next : others.elementAtOrNull(before + 1),
    );
  }

  /// The move a drop now asks for over [sectionIds], or null when the
  /// drop leaves the note where it was.
  ///
  /// The neighbours come from [sectionIds] and nowhere else, `null` at
  /// the section's ends. The core does not check that the two it is
  /// given are in order, so a neighbour from across the pinned boundary
  /// would place the note somewhere that is not between them
  /// (`mobile/doc/architecture/notes-list.md`).
  CardMove? moveIn(List<String> sectionIds) {
    if (!moves) return null;
    final preview = previewOrder(sectionIds);
    final at = preview.indexOf(noteId);
    if (at < 0) return null;
    return CardMove(
      noteId: noteId,
      previousNoteId: at == 0 ? null : preview[at - 1],
      nextNoteId: at == preview.length - 1 ? null : preview[at + 1],
    );
  }
}
