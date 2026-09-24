import 'dart:async';

import 'package:flutter/material.dart';

import '../../notes/editor/note_editor_screen.dart';
import '../sync_presence.dart';

/// One entry of the sync screen: a record or a note named by its id
/// head, one sentence about it, and the one thing there may be to do.
/// Every card on that screen has this look, whichever section it is in.
class RowCard extends StatelessWidget {
  const RowCard({
    required this.title,
    required this.sentence,
    required this.action,
    super.key,
  });

  final String title;
  final String sentence;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(sentence),
            if (action != null)
              Align(alignment: Alignment.centerRight, child: action),
          ],
        ),
      ),
    );
  }
}

/// "Open note": pushes the editor on [noteId], where the picture a card
/// speaks of shows with its mark.
///
/// The editor is handed [presence] because a route pushed from the sync
/// screen is not under `SyncRunning`.
class OpenNoteButton extends StatelessWidget {
  const OpenNoteButton({
    required this.noteId,
    required this.presence,
    super.key,
  });

  final String noteId;
  final SyncPresence presence;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => unawaited(_open(context)),
    child: const Text('Open note'),
  );

  Future<void> _open(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NoteEditorScreen(
        core: presence.core,
        noteId: noteId,
        presence: presence,
      ),
    ),
  );
}
