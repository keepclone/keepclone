import 'package:flutter/material.dart';

import '../../../../core/util/relative_time.dart';

/// What the bar's more button offers to do to the note as a whole.
///
/// Only [labels] leads anywhere today; the rest name their own tasks —
/// `F022` for [searchInNote], `F007` for [delete], `F013` for [copy]. The
/// sheet reports the choice and the caller decides what a choice can do,
/// which is what keeps "which of these is built" in one place.
enum NoteAction {
  searchInNote('Search in note', Icons.search),
  delete('Delete', Icons.delete_outline),
  copy('Copy', Icons.copy_outlined),
  send('Send', Icons.send_outlined),
  labels('Labels', Icons.label_outline);

  const NoteAction(this.label, this.icon);

  /// Shown in the sheet, and used as the title of the placeholder dialog a
  /// choice opens while its feature is unbuilt.
  final String label;

  final IconData icon;
}

/// Bottom sheet behind the bar's more button, titled with when the note was
/// last edited.
///
/// Returns the chosen action, or null when dismissed without choosing.
///
/// [readOnly] disables the entries that would write — today that is
/// [NoteAction.labels] alone, since every other one is a placeholder that
/// writes nothing whatever the note's state.
Future<NoteAction?> showNoteActionsSheet(
  BuildContext context, {
  required DateTime lastEditedAt,
  required bool readOnly,
}) {
  return showModalBottomSheet<NoteAction>(
    context: context,
    builder: (context) =>
        _NoteActionsSheet(lastEditedAt: lastEditedAt, readOnly: readOnly),
  );
}

class _NoteActionsSheet extends StatelessWidget {
  const _NoteActionsSheet({required this.lastEditedAt, required this.readOnly});

  final DateTime lastEditedAt;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Edited ${relativeTime(lastEditedAt, DateTime.now())}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          for (final action in NoteAction.values)
            ListTile(
              key: ValueKey(action),
              leading: Icon(action.icon),
              title: Text(action.label),
              enabled: !readOnly || action != NoteAction.labels,
              onTap: () => Navigator.of(context).pop(action),
            ),
        ],
      ),
    );
  }
}
