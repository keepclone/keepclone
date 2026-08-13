import 'package:flutter/material.dart';

import '../../../../core/util/relative_time.dart';

/// What the bar's more button offers to do to the note as a whole.
///
/// [delete] and [labels] lead somewhere; the rest name their own tasks —
/// `F022` for [searchInNote], `F013` for [copy]. The sheet reports the
/// choice and the caller decides what a choice can do, which is what keeps
/// "which of these is built" in one place.
enum NoteAction {
  searchInNote('Search in note', Icons.search),
  delete('Delete', Icons.delete_outline, writes: true),
  copy('Copy', Icons.copy_outlined),
  send('Send', Icons.send_outlined),
  labels('Labels', Icons.label_outline, writes: true);

  const NoteAction(this.label, this.icon, {this.writes = false});

  /// Shown in the sheet, and used as the title of the placeholder dialog a
  /// choice opens while its feature is unbuilt.
  final String label;

  final IconData icon;

  /// Whether choosing this changes the note.
  ///
  /// The action's own property rather than a list the sheet keeps, because
  /// the sheet's rule is "read-only disables what would write" and the
  /// entries it applies to change as each feature lands. Trashing counts:
  /// it queues the same snapshot a pin does.
  final bool writes;
}

/// What the more button offers on a note in the trash.
///
/// Its own two entries rather than [NoteAction] with most of it greyed out.
/// In the trash there is nothing to search, colour or label -- there is
/// putting the note back, and being rid of it -- and a sheet of five disabled
/// rows would say the opposite of what the trash is for.
enum TrashedNoteAction {
  restore('Restore', Icons.restore_from_trash_outlined),
  deleteForever('Delete forever', Icons.delete_forever_outlined);

  const TrashedNoteAction(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Bottom sheet behind the bar's more button, titled with when the note was
/// last edited.
///
/// Returns the chosen action, or null when dismissed without choosing.
///
/// [readOnly] disables the entries that would write — [NoteAction.delete]
/// and [NoteAction.labels]. The rest stay offered: they are placeholders
/// that write nothing whatever the note's state.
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

/// The same sheet for a note in the trash, titled with when it went there.
///
/// [trashedAt] rather than the note's last edit, because in the trash that is
/// the timestamp with something to say: how long the note has been here is
/// what decides whether it is about to go on its own.
Future<TrashedNoteAction?> showTrashedNoteActionsSheet(
  BuildContext context, {
  required DateTime trashedAt,
}) {
  return showModalBottomSheet<TrashedNoteAction>(
    context: context,
    builder: (context) => _TrashedNoteActionsSheet(trashedAt: trashedAt),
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
              enabled: !readOnly || !action.writes,
              onTap: () => Navigator.of(context).pop(action),
            ),
        ],
      ),
    );
  }
}

class _TrashedNoteActionsSheet extends StatelessWidget {
  const _TrashedNoteActionsSheet({required this.trashedAt});

  final DateTime trashedAt;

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
              'Deleted ${relativeTime(trashedAt, DateTime.now())}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          for (final action in TrashedNoteAction.values)
            ListTile(
              key: ValueKey(action),
              leading: Icon(action.icon),
              title: Text(action.label),
              onTap: () => Navigator.of(context).pop(action),
            ),
        ],
      ),
    );
  }
}
