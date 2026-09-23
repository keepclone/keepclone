import 'package:flutter/material.dart';

/// Whether the person confirmed deleting one trashed note for good.
///
/// A delete forever is the one act on a note that destroys something,
/// on every device, with no way back (ADR-0013), so it is asked about
/// every time. It says nothing about copies made of the note: a copy
/// owns its text, its pictures and its history, so a delete takes
/// nothing from one (`core/doc/architecture/sync.md`).
Future<bool> confirmDeleteForever(BuildContext context) => _confirm(
  context,
  title: 'Delete forever?',
  message:
      'This note is deleted from every device, with its history. This '
      'cannot be undone.',
  action: 'Delete forever',
);

/// Whether the person confirmed deleting all [count] notes in the
/// trash.
///
/// [count] is named because "empty trash" says nothing about how much
/// is in it, and the number is the difference between a tidy-up and a
/// mistake.
Future<bool> confirmEmptyTrash(BuildContext context, {required int count}) =>
    _confirm(
      context,
      title: 'Empty trash?',
      message:
          '$count ${count == 1 ? 'note' : 'notes'} will be deleted from '
          'every device, with their history. This cannot be undone.',
      action: 'Empty trash',
    );

/// Dismissed without choosing reads as "no", which is what makes
/// tapping outside the dialog safe.
///
/// Scrollable because an `AlertDialog` does not scroll its content by
/// default, and at a large text scale the sentence would be cut off
/// with nothing to drag.
Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  final choice = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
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
