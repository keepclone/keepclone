import 'package:flutter/material.dart';

import 'attachment_grid_plan.dart';
import 'attachment_tile.dart';
import 'attachment_watch.dart';

/// A note's pictures, as the plan packed them.
///
/// **It measures nothing and stretches nothing.** Every tile is a `SizedBox`
/// at the exact box [AttachmentGridPlan] worked out, so the grid the list
/// packed and the grid the card drew are the same grid. Anything that lets
/// the framework divide the row instead — a flexible child, an aspect box, a
/// fitted box — would compute its own numbers and miss the prediction by
/// fractions, and `ADR-0031` refused a tolerance for exactly that reason.
///
/// The same widget on both surfaces. What differs is the plan it is handed:
/// a card's is bounded at `NoteCardGeometry.attachmentGridRows` and the
/// editor's is not, and only the editor passes [onOpen].
class AttachmentGridView extends StatelessWidget {
  const AttachmentGridView({
    super.key,
    required this.plan,
    required this.imageFor,
    this.watch,
    this.onOpen,
  });

  final AttachmentGridPlan plan;

  /// Where a tile's bytes come from, by its place in
  /// [AttachmentGridPlan.tiles].
  ///
  /// Handed in for the reason the tile takes its provider rather than
  /// building one: this widget draws boxes, and which pipeline fills them is
  /// the screen's business.
  final ImageProvider<Object> Function(int index) imageFor;

  /// What every tile watches about its blob, or null where no tile wears a
  /// mark or waits for bytes ([AttachmentTile.watch]).
  final AttachmentWatch? watch;

  /// Opens the viewer on the tile at that place in
  /// [AttachmentGridPlan.tiles], or null where a tile answers no tap of its
  /// own.
  final void Function(int index)? onOpen;

  @override
  Widget build(BuildContext context) {
    final open = onOpen;
    var index = 0;
    final rows = <Widget>[];
    for (final row in plan.rows) {
      if (rows.isNotEmpty) {
        rows.add(const SizedBox(height: AttachmentGridGeometry.gap));
      }
      final tiles = <Widget>[];
      for (final tile in row.tiles) {
        if (tiles.isNotEmpty) {
          tiles.add(const SizedBox(width: AttachmentGridGeometry.gap));
        }
        final at = index++;
        tiles.add(
          AttachmentTile(
            plan: tile,
            image: imageFor(at),
            watch: watch,
            onTap: open == null ? null : () => open(at),
          ),
        );
      }
      rows.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: tiles,
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: rows,
    );
  }
}
