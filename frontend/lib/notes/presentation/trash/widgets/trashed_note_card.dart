import 'package:flutter/material.dart';

import '../../../../core/theme/note_palette.dart';
import '../../../domain/note_list_item.dart';

/// A trashed note's card: what it says, and the only two things left to do
/// with it.
///
/// Not `NoteCard` with its actions swapped. A card in the trash carries
/// neither pin nor archive -- both are edits, and a note here is not being
/// edited -- and it carries no label chips: a note in a holding pen is being
/// recognised, not filed. What the two share is the read model: everything
/// either card draws comes out of the query that listed it, so neither reads
/// a document (`frontend/doc/architecture/trash.md`).
///
/// **The flexible preview is what a fixed tile buys**, and it is the one
/// thing not to copy across. The trash grid gives every card the same 220
/// pixels, so a child that fills what is left is free here. On the notes list
/// a card's height is *predicted* before it is built, and anything flexible on
/// its vertical axis would make the prediction silently wrong -- cards drawn
/// on top of each other
/// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`). This card gives
/// the [Expanded] back on the day the trash gets a masonry of its own.
class TrashedNoteCard extends StatelessWidget {
  const TrashedNoteCard({
    super.key,
    required this.item,
    required this.historyDependents,
    required this.onTap,
    required this.onRestore,
    required this.onDeleteForever,
  });

  final NoteListItem item;

  /// How many live notes hold their past under this one, and zero for a note
  /// nothing forked off — which is nearly all of them.
  ///
  /// The line it draws is the answer to the purge nobody can be asked about:
  /// the retention window running out is unattended, so the dependency is
  /// stated here while the clock is still running
  /// (`frontend/doc/architecture/trash.md`).
  final int historyDependents;

  /// Opens the note read-only. Tapping a trashed note in Keep opens it; it
  /// simply refuses the edit.
  final VoidCallback onTap;

  final VoidCallback onRestore;
  final VoidCallback onDeleteForever;

  @override
  Widget build(BuildContext context) {
    final title = item.note.title;
    // The heading the card draws, so each row's two buttons say which note
    // they act on rather than repeating a bare verb down the list.
    final shown = title.isEmpty ? 'Untitled note' : title;
    return Card(
      color: NotePalette.surfaceOf(
        item.note.colour,
        Theme.of(context).colorScheme.brightness,
      ),
      // Cleared for the reason `NoteCard` states: a card that blends a tint
      // into the swatch paints something near the colour rather than it.
      surfaceTintColor: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                shown,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  item.preview,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              if (historyDependents > 0) _SharedHistoryLine(historyDependents),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Restore',
                    icon: Icon(
                      Icons.restore_from_trash_outlined,
                      semanticLabel: 'Restore $shown',
                    ),
                    onPressed: onRestore,
                  ),
                  IconButton(
                    tooltip: 'Delete forever',
                    icon: Icon(
                      Icons.delete_forever_outlined,
                      semanticLabel: 'Delete $shown forever',
                    ),
                    onPressed: onDeleteForever,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the account loses along with this note, said where there is still
/// time to act on it.
///
/// A statement, not a countdown. It is true until something changes it —
/// restoring the note, or the last copy going — and the trash deliberately
/// has nothing that re-renders on a timer
/// (`frontend/doc/architecture/trash.md`).
class _SharedHistoryLine extends StatelessWidget {
  const _SharedHistoryLine(this.count);

  final int count;

  @override
  Widget build(BuildContext context) {
    final notes = count == 1 ? 'note shares' : 'notes share';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Icon(
            Icons.account_tree_outlined,
            size: 14,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              "$count $notes this note's history",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
