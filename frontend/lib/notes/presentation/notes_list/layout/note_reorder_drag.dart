import 'dart:ui' show Offset;

import '../../../domain/note_list_item.dart';

/// One drag of one card, as a value: where it started, where it is heading,
/// and the frame the pointer is read in.
///
/// No widget and no geometry of its own -- it turns a global pointer
/// position into the packed area's coordinates, and a target index into the
/// order the section would be in. [MasonryLayout] answers where the cards
/// are; this answers what the drag means (`masonry_layout.dart`).
///
/// **The anchor is captured once, at drag start, and never derived again.**
/// The card's own render box gives the packed area's origin exactly once --
/// before anything re-packs -- as `cardGlobalTopLeft - rectOf(from).topLeft`.
/// After that the only thing that moves it is the scroll, and the scroll
/// offset is a number anybody can read. Re-deriving it per frame would mean
/// walking to a render object whose children are, by then, in the preview
/// order rather than the real one.
class NoteReorderDrag {
  const NoteReorderDrag({
    required this.noteId,
    required this.from,
    required this.target,
    required this.grab,
    required this.origin,
    required this.startScrollOffset,
  });

  /// The note under the finger.
  final String noteId;

  /// Where that note sits in the section's own index space, as the list
  /// stood when the drag began.
  final int from;

  /// Where it would land, as an insertion index in `0..items.length`.
  final int target;

  /// Where inside the card the finger took hold of it, so the card can keep
  /// the same point under the pointer for the whole drag.
  final Offset grab;

  /// The packed area's top-left in global coordinates, as it was when the
  /// drag began.
  final Offset origin;

  /// What the list was scrolled to at the same moment.
  final double startScrollOffset;

  NoteReorderDrag towards(int target) => NoteReorderDrag(
    noteId: noteId,
    from: from,
    target: target,
    grab: grab,
    origin: origin,
    startScrollOffset: startScrollOffset,
  );

  /// The same drag, aimed at [previewIndex] -- an insertion index read off
  /// the layout the *preview* is packed into.
  ///
  /// The two index spaces differ by one slot, and only on one side of the
  /// note: the preview already has it out of [from] and in at its target, so
  /// an index read there has to be put back into the order [previewOrder]
  /// expects. Doing it here rather than in the widget is what makes it
  /// something a test can drive.
  ///
  /// It is also what makes the target stable. A pointer over the dragged
  /// card's own slot resolves to either side of it, and both come back as
  /// the target it already has, so the preview does not flicker between two
  /// orders under a finger that is not moving.
  NoteReorderDrag towardsPreviewIndex(int previewIndex) {
    final here = target > from ? target - 1 : target;
    final gap = previewIndex > here ? previewIndex - 1 : previewIndex;
    return towards(gap >= from ? gap + 1 : gap);
  }

  /// Whether a drop now would move the note at all.
  ///
  /// An insertion index either side of the note's own position leaves it
  /// exactly where it is, and a drop there writes nothing rather than
  /// queueing a version for a note that did not move.
  bool get moves => target != from && target != from + 1;

  /// [globalPosition] in the packed area's own coordinates, at the moment
  /// the list is scrolled to [scrollOffset].
  ///
  /// The scroll term is what makes an auto-scrolling drag honest: the
  /// content slides under a finger that has not moved, and the index beneath
  /// it changes because of that.
  Offset pointerInLayout(Offset globalPosition, double scrollOffset) =>
      globalPosition - origin + Offset(0, scrollOffset - startScrollOffset);

  /// [items] as they would read with the drag dropped where it is now.
  ///
  /// The preview *is* this list: the section packs its heights and every
  /// card is drawn in its new tile, so the gap the packing opens is what
  /// shows the user where the note would go
  /// (`frontend/doc/architecture/notes-list.md`).
  List<NoteListItem> previewOrder(List<NoteListItem> items) {
    if (from < 0 || from >= items.length) return items;
    final reordered = [...items];
    final moved = reordered.removeAt(from);
    // An insertion index counts positions in the list the note is still in,
    // so every slot past its own has shifted down by one once it is out.
    reordered.insert(target > from ? target - 1 : target, moved);
    return reordered;
  }

  /// The ranks a drop would land between, in [preview].
  ///
  /// Null on either side means the end of the section, which is what
  /// `rankBetween` reads as "no bound there". The section is ordered by
  /// rank, so the pair is always in order -- including when the two are
  /// equal, which is a real state and which lands the note beside the pair
  /// rather than between them.
  ({String? previous, String? next}) neighboursIn(List<NoteListItem> preview) {
    final at = preview.indexWhere((item) => item.note.id == noteId);
    if (at < 0) return (previous: null, next: null);
    return (
      previous: at == 0 ? null : preview[at - 1].note.rank,
      next: at == preview.length - 1 ? null : preview[at + 1].note.rank,
    );
  }
}
