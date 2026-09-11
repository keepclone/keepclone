import 'dart:math' as math;
import 'dart:ui' show Size;

import '../../domain/note_attachment.dart';

/// The collage's own two numbers: how many images share a row, and the
/// hairline between two tiles.
///
/// One [gap] for both axes, because the collage reads as one picture cut up
/// rather than as a set of framed thumbnails, which is what Keep draws.
abstract final class AttachmentGridGeometry {
  static const maxPerRow = 3;
  static const gap = 2.0;
}

/// One tile of a drawn collage: which blob it is, and the exact box it fills.
class AttachmentTilePlan {
  const AttachmentTilePlan({required this.attachment, required this.size});

  final NoteAttachment attachment;

  /// The box this tile occupies, worked out by [AttachmentGridPlan.measure].
  ///
  /// **Not a hint.** The widget is a `SizedBox` at exactly this size and
  /// derives nothing of its own, which is the whole reason a card holding
  /// pictures can still be measured before it is built
  /// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
  final Size size;
}

/// One row of a collage: the tiles across it, at the one height they share.
class AttachmentGridRow {
  const AttachmentGridRow({required this.tiles, required this.height});

  final List<AttachmentTilePlan> tiles;

  /// What every tile in this row is tall, which is the row's own height: a
  /// row is fitted to the width it was given, so its height falls out of the
  /// aspects in it and is not chosen.
  final double height;
}

/// How a note's images pack into rows, which rows are drawn, and how tall
/// the whole of it comes to.
///
/// **The one description of the collage**, exactly as `NotePreviewPlan` is
/// the one description of the preview. `NoteCardMetrics` adds [height] into a
/// card's before the card exists, and `AttachmentGridView` draws these boxes
/// and measures nothing — so the grid the list packed and the grid the card
/// drew cannot be two different grids
/// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
///
/// **It lays out from the record and never from a byte.** The dimensions are
/// on the note's own attachment list, which is what lets a card reserve the
/// space before anything is fetched
/// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`); a tile
/// whose bytes have not arrived occupies the same box the picture will.
///
/// The order is Keep's: **newest first**, an image joining the current row
/// from the right and a full row pushing a new row in above it. Four images
/// added in order draw as `[[4], [3, 2, 1]]`. It is the record's own order
/// read backwards in rows of [AttachmentGridGeometry.maxPerRow], and the
/// record's order itself is untouched.
class AttachmentGridPlan {
  const AttachmentGridPlan._({
    required this.rows,
    required this.tiles,
    required this.height,
    required this.holdsSomethingToPlay,
  });

  /// A note that draws no collage at all.
  static const empty = AttachmentGridPlan._(
    rows: [],
    tiles: [],
    height: 0,
    holdsSomethingToPlay: false,
  );

  /// What [attachments] draw as inside [width], taking at most [maxRows] of
  /// the packed rows.
  ///
  /// [maxRows] null is every row, which is what the editor draws; a card
  /// passes [NoteCardGeometry.attachmentGridRows] and says nothing at all
  /// about the images past them — no "+n", which is Keep's own answer.
  ///
  /// **Nothing is clamped and nothing is cropped.** A row is exactly what its
  /// aspects make it, on both surfaces: one tall screenshot spans the width
  /// at its full height and makes a very tall card, and three panoramas make
  /// a hairline. A bound at either end would make the two surfaces disagree
  /// about the same note.
  factory AttachmentGridPlan.measure(
    List<NoteAttachment> attachments, {
    required double width,
    int? maxRows,
  }) {
    if (attachments.isEmpty) return empty;
    final plays = attachments.any((each) => !each.isImage);
    final drawable = [
      for (final attachment in attachments)
        if (_aspectOf(attachment) != null) attachment,
    ];
    if (drawable.isEmpty || width <= 0) {
      return AttachmentGridPlan._(
        rows: const [],
        tiles: const [],
        height: 0,
        holdsSomethingToPlay: plays,
      );
    }
    final packed = _newestFirst(drawable);
    final drawn = maxRows == null ? packed : packed.take(maxRows);
    final rows = [for (final row in drawn) _rowOf(row, width: width)];
    return AttachmentGridPlan._(
      rows: List.unmodifiable(rows),
      tiles: List.unmodifiable([for (final row in rows) ...row.tiles]),
      height: _stacked(rows),
      holdsSomethingToPlay: plays,
    );
  }

  /// The rows this surface draws, in the order they are drawn: newest at the
  /// top.
  final List<AttachmentGridRow> rows;

  /// What the drawn rows come to, gaps included — the number a card's height
  /// is made of, and zero for a note that draws no collage.
  final double height;

  /// Whether the note holds an entry the collage does not draw, which is
  /// every entry that is not a picture.
  ///
  /// A card answers it with one round play icon at the head of its label
  /// strip, whatever the count. It is the note's whole set that is asked,
  /// never the drawn rows: a card says nothing about the images it had no
  /// room for, but a voice memo is not a picture that ran out of room
  /// (`F073` decides what playing one looks like).
  final bool holdsSomethingToPlay;

  /// Every tile this plan draws, in the order it draws them.
  ///
  /// The rows flattened, which is what a tap is indexed by and what the
  /// viewer swipes across — so the screen a tile opens runs in the order the
  /// user was just looking at.
  ///
  /// Stored rather than flattened on demand: it is indexed once per tile on
  /// every build of the grid, and a getter would allocate the whole list
  /// each time.
  final List<AttachmentTilePlan> tiles;
}

/// The pictures of [attachments] in the order a collage draws them: newest
/// first, in rows of [AttachmentGridGeometry.maxPerRow], flattened.
///
/// What the viewer swipes across. It comes out of the same packing
/// [AttachmentGridPlan.tiles] does, so the screen a tile opens runs in the
/// order the user was just looking at — and it asks for no width, which a
/// pushed route has no business knowing.
List<NoteAttachment> attachmentsInCollageOrder(
  List<NoteAttachment> attachments,
) {
  final drawable = [
    for (final attachment in attachments)
      if (_aspectOf(attachment) != null) attachment,
  ];
  return [for (final row in _newestFirst(drawable)) ...row];
}

/// The record's order as rows, newest first.
///
/// Chunk from the start, reverse each chunk, reverse the chunks — that is
/// the whole of "joining the current row from the right, with a full row
/// pushing a new one in above it":
///
/// ```text
/// record order   1 2 3 4 5 6 7
/// chunked        [1 2 3] [4 5 6] [7]
/// each reversed  [3 2 1] [6 5 4] [7]
/// rows reversed  [7] [6 5 4] [3 2 1]
/// ```
List<List<NoteAttachment>> _newestFirst(List<NoteAttachment> attachments) {
  const perRow = AttachmentGridGeometry.maxPerRow;
  final rows = <List<NoteAttachment>>[];
  for (var start = 0; start < attachments.length; start += perRow) {
    final end = math.min(start + perRow, attachments.length);
    rows.add(attachments.sublist(start, end).reversed.toList(growable: false));
  }
  return rows.reversed.toList(growable: false);
}

/// One row, fitted to [width].
///
/// Every image in a row is drawn at one common height, and the row is then
/// fitted to the width available to it. The common height cancels in that
/// fit, which is why it is never computed: for aspects `a_1..a_n`,
///
/// ```text
/// available = width - gap * (n - 1)
/// h         = available / sum(a)
/// w_i       = available * a_i / sum(a)
/// ```
///
/// **The last tile takes what is left of the row rather than its own share.**
/// The shares are doubles and a row that summed past the width it was given
/// would overflow by a fraction of a pixel — visible as a stripe, and
/// nothing a reader would connect to a division. Taking the remainder makes
/// the tiles and the gaps add up to exactly the row, in the order a `Row`
/// adds them up.
AttachmentGridRow _rowOf(List<NoteAttachment> row, {required double width}) {
  const gap = AttachmentGridGeometry.gap;
  final aspects = [for (final each in row) _aspectOf(each)!];
  final available = math.max(0.0, width - gap * (row.length - 1));
  final total = aspects.fold(0.0, (sum, aspect) => sum + aspect);
  final height = available / total;
  final tiles = <AttachmentTilePlan>[];
  var spent = 0.0;
  for (var index = 0; index < row.length; index++) {
    if (index > 0) spent += gap;
    final last = index == row.length - 1;
    final tileWidth = last
        ? math.max(0.0, width - spent)
        : available * aspects[index] / total;
    spent += tileWidth;
    tiles.add(
      AttachmentTilePlan(attachment: row[index], size: Size(tileWidth, height)),
    );
  }
  return AttachmentGridRow(tiles: List.unmodifiable(tiles), height: height);
}

/// The rows stacked, in the order a `Column` stacks them.
///
/// Accumulated left to right rather than summed and then offset by
/// `gap * (rows - 1)`: the two group the same doubles differently, and
/// `ADR-0031` asserts the prediction against the laid-out height exactly.
double _stacked(List<AttachmentGridRow> rows) {
  var height = 0.0;
  for (var index = 0; index < rows.length; index++) {
    if (index > 0) height += AttachmentGridGeometry.gap;
    height += rows[index].height;
  }
  return height;
}

/// What this entry's box is shaped like, or null for one the collage does
/// not draw.
///
/// Null for everything that is not a picture, and for a picture whose
/// declared dimensions cannot make a shape. The second is a record another
/// device wrote: `NoteAttachment` requires both dimensions on an `image/`
/// entry and does not require them to be positive, and a zero would divide
/// the row into `NaN` — which is not a wrong layout but a crash in one
/// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`). Such an
/// entry is drawn nowhere, exactly as the images a card had no room for are.
double? _aspectOf(NoteAttachment attachment) {
  if (!attachment.isImage) return null;
  final width = attachment.width;
  final height = attachment.height;
  if (width == null || height == null) return null;
  if (width <= 0 || height <= 0) return null;
  return width / height;
}
