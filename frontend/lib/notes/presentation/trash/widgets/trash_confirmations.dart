/// The questions asked before a note leaves, wherever they are asked from.
///
/// A purge is confirmed because it is the one action in this app that
/// destroys something, on every device, for good
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`), and the question is
/// shared by the trash screen and the editor's trash mode rather than written
/// twice. The label trash asks it in the same shape
/// (`notes/presentation/labels/labels_screen.dart`).
///
/// Trashing is confirmed for a different reason: it is reversible, but only
/// here and only for as long as the account's window lasts, and the note is
/// gone from every device in the meantime. What the two have in common is
/// that the user is told what happens before it does, which is why they live
/// in one file.
library;

import 'package:flutter/material.dart';

/// Whether the user confirmed moving one note to the trash.
///
/// [window] is the account's retention window rather than a literal seven
/// days, for the reason `TrashBanner` renders the same number from settings:
/// a device that has pulled a longer window has to say the longer one. It is
/// always plural — 7, 14 or 30 (`settings/domain/client_settings.dart`).
Future<bool> confirmTrashNote(
  BuildContext context, {
  required Duration window,
}) => _confirm(
  context,
  title: 'Delete note?',
  message:
      'This note will be moved to the trash and permanently deleted from '
      'all your devices after ${window.inDays} days.',
  action: 'Delete',
);

/// Whether the user confirmed moving [count] notes to the trash.
///
/// A selection of one asks the singular question, word for word: what the
/// user is deleting is one note, and a sentence counting it would read as a
/// different act from the same press in the editor.
Future<bool> confirmTrashNotes(
  BuildContext context, {
  required int count,
  required Duration window,
}) {
  if (count == 1) return confirmTrashNote(context, window: window);
  return _confirm(
    context,
    title: 'Delete $count notes?',
    message:
        'These $count notes will be moved to the trash and permanently '
        'deleted from all your devices after ${window.inDays} days.',
    action: 'Delete',
  );
}

/// Whether the user confirmed dropping one note for good.
Future<bool> confirmDeleteForever(BuildContext context) => _confirm(
  context,
  title: 'Delete forever?',
  message:
      'This note is deleted from every device, with its history. This '
      'cannot be undone.',
  action: 'Delete forever',
);

/// Whether the user confirmed dropping everything in the trash.
///
/// [count] is named because "empty trash" says nothing about how much is in
/// it, and the number is the difference between a tidy-up and a mistake.
Future<bool> confirmEmptyTrash(BuildContext context, {required int count}) {
  final notes = count == 1 ? 'note' : 'notes';
  return _confirm(
    context,
    title: 'Empty trash?',
    message:
        '$count $notes will be deleted from every device, with their '
        'history. This cannot be undone.',
    action: 'Empty trash',
  );
}

/// Dismissed without choosing reads as "no", which is what makes tapping
/// outside the dialog safe.
Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  final choice = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );
  return choice ?? false;
}
