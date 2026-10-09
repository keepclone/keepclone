import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart' show CopyNotice, NoticeCause;

/// What the editor says about a kept copy, by its cause (ADR-0027).
///
/// Kept in the editor and not taken from the review's words: the editor
/// may not reach `sync/`, and this is one line under a title where the
/// review has a page. Keep has no kept copies, so none of it is Keep's
/// wording. A sentence true of one cause is false of the other.
String copyNoticeLine(NoticeCause cause) => switch (cause) {
  NoticeCause.horizon =>
    'A copy kept because this device was away too long to merge its edit.',
  NoticeCause.deletedElsewhere =>
    'Kept because the note was deleted on another device while this one '
        'had changes.',
};

/// Opens the note the copy was made from. "The note" is the review's
/// own name for it.
const String openTheNoteLabel = 'Open the note';

/// One line under the title of a kept copy, while its notice stands, and
/// a way to the note it was made from while this device holds it.
///
/// **Drawn on every copy the core marks**, in the trash and on a locked
/// note too: reading the other note is not writing either, so the button
/// stays live where the fields do not. Quiet, as a label chip is: nothing
/// is wrong, and both notes are safe.
class CopyNoticeLine extends StatelessWidget {
  const CopyNoticeLine({
    required this.notice,
    required this.onOpenTheNote,
    super.key,
  });

  final CopyNotice notice;

  /// Opens the note [CopyNotice.noteId] names; not drawn without one.
  final void Function(String noteId) onOpenTheNote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final noteId = notice.noteId;
    // At a button's height with or without the button, so the body sits
    // as far below the line whichever cause it says.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: Row(
        children: [
          Expanded(
            child: Text(
              copyNoticeLine(notice.cause),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (noteId != null)
            TextButton(
              onPressed: () => onOpenTheNote(noteId),
              child: const Text(openTheNoteLabel),
            ),
        ],
      ),
    );
  }
}
