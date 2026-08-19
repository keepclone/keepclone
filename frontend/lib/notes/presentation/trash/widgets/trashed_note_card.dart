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
    required this.onTap,
    required this.onRestore,
    required this.onDeleteForever,
  });

  final NoteListItem item;

  /// Opens the note read-only. Tapping a trashed note in Keep opens it; it
  /// simply refuses the edit.
  final VoidCallback onTap;

  final VoidCallback onRestore;
  final VoidCallback onDeleteForever;

  @override
  Widget build(BuildContext context) {
    final title = item.note.title;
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
                title.isEmpty ? 'Untitled note' : title,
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
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Restore',
                    icon: const Icon(Icons.restore_from_trash_outlined),
                    onPressed: onRestore,
                  ),
                  IconButton(
                    tooltip: 'Delete forever',
                    icon: const Icon(Icons.delete_forever_outlined),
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
