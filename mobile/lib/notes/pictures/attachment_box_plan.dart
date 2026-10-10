import 'dart:math' as math;
import 'dart:ui' show Size;

import '../../core/core_bindings.dart';

/// The collage's own two numbers: how many pictures share a row, and the
/// hairline between two boxes.
///
/// One [gap] for both axes, because the collage reads as one picture cut
/// up rather than as a set of framed thumbnails, which is what Keep
/// draws.
abstract final class AttachmentBoxGeometry {
  static const maxPerRow = 3;
  static const gap = 2.0;
}

/// One box of a collage: which blob belongs in it, and the exact space
/// it fills.
class AttachmentBox {
  const AttachmentBox({required this.attachment, required this.size});

  final CardAttachment attachment;

  /// The space this box occupies, worked out by
  /// [AttachmentBoxPlan.measure].
  ///
  /// **Not a hint.** What is drawn here is a `SizedBox` at exactly this
  /// size and derives nothing of its own, which is the whole reason a
  /// card holding pictures can still be measured before it is built.
  final Size size;
}

/// One row of a collage: the boxes across it, at the one height they
/// share.
class AttachmentBoxRow {
  const AttachmentBoxRow({required this.boxes, required this.height});

  final List<AttachmentBox> boxes;

  /// What every box in this row is tall, which is the row's own height:
  /// a row is fitted to the width it was given, so its height falls out
  /// of the aspects in it and is not chosen.
  final double height;
}

/// Which of a note's pictures are drawn, how they pack into rows, and
/// how tall the whole of it comes to.
///
/// **The one description of the collage**, exactly as `CardPreviewPlan`
/// is the one description of the preview: `NoteCardMetrics` adds
/// [height] into a card's before the card exists, and the card draws
/// these boxes and measures nothing.
///
/// **It lays out from the record and never from a byte.** The dimensions
/// are on the core's own `CardAttachment`, which is what lets a card
/// reserve the space before anything is fetched (ADR-0034); a box whose
/// bytes have not arrived is exactly the box the picture will fill, so
/// the space is known before the bytes and a tile only fills it.
///
/// The order is Keep's: **newest first**, a picture joining the current
/// row from the right and a full row pushing a new row in above it. Four
/// pictures added in order draw as `[[4], [3, 2, 1]]`. It is the
/// record's own order read backwards in rows of
/// [AttachmentBoxGeometry.maxPerRow], and the record's order itself is
/// untouched.
class AttachmentBoxPlan {
  const AttachmentBoxPlan._({
    required this.rows,
    required this.height,
    required this.holdsSomethingToPlay,
  });

  /// A note that draws no collage at all.
  static const empty = AttachmentBoxPlan._(
    rows: [],
    height: 0,
    holdsSomethingToPlay: false,
  );

  /// What [attachments] reserve inside [width], packing at most the
  /// newest `maxRows × maxPerRow` of the pictures it can draw.
  ///
  /// **The bound keeps pictures, not rows.** The newest pictures are
  /// chosen first and only then packed, so every row below the top one is
  /// full, and the top one is short only when fewer pictures than the
  /// bound can be drawn. A card bounded at two rows draws six of seven
  /// pictures as `[[7, 6, 5], [4, 3, 2]]`, where keeping the first two
  /// packed rows would draw `[[7], [6, 5, 4]]`: four pictures, on a card
  /// taller than one of six. The bound is taken after the undrawable
  /// entries are dropped, so a picture with no usable shape costs no
  /// box. A caller passing a [maxRows] that cannot bind, as the editor
  /// does, gets every row.
  ///
  /// **Nothing is clamped and nothing is cropped.** A row is exactly
  /// what its aspects make it: one tall screenshot spans the width at
  /// its full height and makes a very tall card, and three panoramas
  /// make a hairline. A bound at either end would make two surfaces
  /// disagree about the same note.
  factory AttachmentBoxPlan.measure(
    List<CardAttachment> attachments, {
    required double width,
    required int maxRows,
  }) {
    if (attachments.isEmpty) return empty;
    final plays = attachments.any((each) => !each.isImage);
    final drawable = [
      for (final attachment in attachments)
        if (_aspectOf(attachment) != null) attachment,
    ];
    if (drawable.isEmpty || width <= 0) {
      return AttachmentBoxPlan._(
        rows: const [],
        height: 0,
        holdsSomethingToPlay: plays,
      );
    }
    final room = maxRows * AttachmentBoxGeometry.maxPerRow;
    final newest = drawable.sublist(math.max(0, drawable.length - room));
    final rows = [
      for (final row in _newestFirst(newest)) _rowOf(row, width: width),
    ];
    return AttachmentBoxPlan._(
      rows: List.unmodifiable(rows),
      height: _stacked(rows),
      holdsSomethingToPlay: plays,
    );
  }

  /// The rows this card draws, in the order it draws them: newest at the
  /// top.
  final List<AttachmentBoxRow> rows;

  /// What the drawn rows come to, gaps included — the number a card's
  /// height is made of, and zero for a note that draws no collage.
  final double height;

  /// Whether the note holds an entry the collage does not draw, which is
  /// every entry that is not a picture.
  ///
  /// A card answers it with one round play icon at the head of its label
  /// strip, whatever the count. It is the note's whole set that is
  /// asked, never the drawn rows: a card says nothing about the pictures
  /// it had no room for, but a voice memo is not a picture that ran out
  /// of room.
  final bool holdsSomethingToPlay;
}

/// The pictures of [attachments] as rows, newest first.
///
/// Chunk from the start, reverse each chunk, reverse the chunks — that
/// is the whole of "joining the current row from the right, with a full
/// row pushing a new one in above it":
///
/// ```text
/// record order   1 2 3 4 5 6 7
/// chunked        [1 2 3] [4 5 6] [7]
/// each reversed  [3 2 1] [6 5 4] [7]
/// rows reversed  [7] [6 5 4] [3 2 1]
/// ```
List<List<CardAttachment>> _newestFirst(List<CardAttachment> attachments) {
  const perRow = AttachmentBoxGeometry.maxPerRow;
  final rows = <List<CardAttachment>>[];
  for (var start = 0; start < attachments.length; start += perRow) {
    final end = math.min(start + perRow, attachments.length);
    rows.add(attachments.sublist(start, end).reversed.toList(growable: false));
  }
  return rows.reversed.toList(growable: false);
}

/// One row, fitted to [width].
///
/// Every picture in a row is drawn at one common height, and the row is
/// then fitted to the width available to it. The common height cancels
/// in that fit, which is why it is never computed: for aspects
/// `a_1..a_n`,
///
/// ```text
/// available = width - gap * (n - 1)
/// h         = available / sum(a)
/// w_i       = available * a_i / sum(a)
/// ```
///
/// **The last box takes what is left of the row rather than its own
/// share.** The shares are doubles and a row that summed past the width
/// it was given would overflow by a fraction of a pixel — visible as a
/// stripe, and nothing a reader would connect to a division. Taking the
/// remainder makes the boxes and the gaps add up to exactly the row, in
/// the order a `Row` adds them up.
AttachmentBoxRow _rowOf(List<CardAttachment> row, {required double width}) {
  const gap = AttachmentBoxGeometry.gap;
  final aspects = [for (final each in row) _aspectOf(each)!];
  final available = math.max(0.0, width - gap * (row.length - 1));
  final total = aspects.fold(0.0, (sum, aspect) => sum + aspect);
  final height = available / total;
  final boxes = <AttachmentBox>[];
  var spent = 0.0;
  for (var index = 0; index < row.length; index++) {
    if (index > 0) spent += gap;
    final last = index == row.length - 1;
    final boxWidth = last
        ? math.max(0.0, width - spent)
        : available * aspects[index] / total;
    spent += boxWidth;
    boxes.add(
      AttachmentBox(attachment: row[index], size: Size(boxWidth, height)),
    );
  }
  return AttachmentBoxRow(boxes: List.unmodifiable(boxes), height: height);
}

/// The rows stacked, in the order a `Column` stacks them.
///
/// Accumulated left to right rather than summed and then offset by
/// `gap * (rows - 1)`: the two group the same doubles differently, and
/// the prediction is asserted against the laid-out height exactly.
double _stacked(List<AttachmentBoxRow> rows) {
  var height = 0.0;
  for (var index = 0; index < rows.length; index++) {
    if (index > 0) height += AttachmentBoxGeometry.gap;
    height += rows[index].height;
  }
  return height;
}

/// What this entry's box is shaped like, or null for one the collage
/// does not draw.
///
/// Null for everything that is not a picture, and for a picture whose
/// declared dimensions cannot make a shape. The second is a record
/// another device wrote: a zero would divide the row into `NaN`, which
/// is not a wrong layout but a crash in one (ADR-0034). Such an entry is
/// drawn nowhere, exactly as the pictures a card had no room for are.
double? _aspectOf(CardAttachment attachment) {
  if (!attachment.isImage) return null;
  final width = attachment.width;
  final height = attachment.height;
  if (width == null || height == null) return null;
  if (width <= 0 || height <= 0) return null;
  return width / height;
}
