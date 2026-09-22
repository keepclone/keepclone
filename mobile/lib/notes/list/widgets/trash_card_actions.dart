import 'package:flutter/material.dart';

import 'note_card.dart';

/// A trashed card's two actions — restore it, or delete it for good —
/// in a row of its own beneath the card.
///
/// **Packed, not predicted.** The trash hands the masonry
/// `metrics.heightOf(card) + TrashCardActions.height`, and this row is
/// a box of exactly [height], so the cell is exact by construction and
/// nothing about the row is a term inside the card's own metric
/// (`mobile/doc/architecture/notes-list.md`, "The trash is the same
/// view under another filter").
///
/// Neither icon grows with the system font scale — [Icon] leaves
/// `applyTextScaling` off — and there is no text in the row, which is
/// what lets one constant hold at every scale.
class TrashCardActions extends StatelessWidget {
  const TrashCardActions({
    super.key,
    required this.title,
    required this.onRestore,
    required this.onDeleteForever,
  });

  /// The whole of the row's height: one button's tap target.
  static const height = kMinInteractiveDimension;

  /// The note's title as the core answered it, or empty. Only a name
  /// for each button to say which note it acts on.
  final String title;

  /// Null while another action on the trash is out, which draws the
  /// button off.
  final VoidCallback? onRestore;
  final VoidCallback? onDeleteForever;

  @override
  Widget build(BuildContext context) {
    final shown = title.isEmpty ? NoteCardGeometry.untitled : title;
    return SizedBox(
      height: height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          IconButton(
            tooltip: 'Restore',
            onPressed: onRestore,
            icon: Icon(
              Icons.restore_from_trash_outlined,
              semanticLabel: 'Restore $shown',
            ),
          ),
          IconButton(
            tooltip: 'Delete forever',
            onPressed: onDeleteForever,
            icon: Icon(
              Icons.delete_forever_outlined,
              semanticLabel: 'Delete $shown forever',
            ),
          ),
        ],
      ),
    );
  }
}
