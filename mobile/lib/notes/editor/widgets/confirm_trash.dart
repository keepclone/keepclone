import 'package:flutter/material.dart';

/// Whether the person confirmed moving [count] notes to the trash.
///
/// Trashing is reversible, but only from the trash and only for as long
/// as the account's window lasts, and the notes are gone from every
/// device meanwhile — so the person is told before it happens. The undo
/// offered beside the notice afterwards, by the list and by the editor,
/// catches a different mistake: a decision that changes once the notes
/// have left the list.
///
/// [windowDays] is the account's own window as `TrashWindow` answered
/// it, never a literal: a device that has pulled a longer window has to
/// say the longer one. How long a note is kept is the core's to say.
///
/// A selection of one asks the singular question, word for word, so the
/// same press reads as the same act wherever it is made.
///
/// Dismissed without choosing reads as "no", which is what makes
/// tapping outside the dialog safe.
Future<bool> confirmTrashNotes(
  BuildContext context, {
  required int count,
  required int windowDays,
}) async {
  final one = count == 1;
  final choice = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      // An `AlertDialog` does not scroll its content by default, and at a
      // large text scale the sentence would be cut off with nothing to
      // drag.
      scrollable: true,
      title: Text(one ? 'Delete note?' : 'Delete $count notes?'),
      content: Text(
        '${one ? 'This note' : 'These $count notes'} will be moved to the '
        'trash and permanently deleted from all your devices after '
        '$windowDays days.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return choice ?? false;
}
