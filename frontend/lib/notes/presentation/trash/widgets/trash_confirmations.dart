/// Asks before a purge, in the two places one can be asked for.
///
/// Shared by the trash screen and the editor's trash mode rather than written
/// twice, because what makes a purge worth confirming is the same in both: it
/// is the one action in this app that destroys something, on every device, for
/// good (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). The label trash
/// asks the same question in the same shape
/// (`notes/presentation/labels/labels_screen.dart`).
library;

import 'package:flutter/material.dart';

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
