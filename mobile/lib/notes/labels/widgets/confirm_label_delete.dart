import 'package:flutter/material.dart';

/// Whether the person confirmed moving the label called [name] to the
/// label trash.
///
/// Honest about what happens, which is little: `TrashLabel` hides the
/// label and touches no note. The notes keep it until it is deleted from
/// the trash, which is why it can come back.
Future<bool> confirmTrashLabel(BuildContext context, {required String name}) =>
    _confirm(
      context,
      title: 'Delete "$name"?',
      message:
          'This hides it from all your notes. They keep it until you delete '
          'the label from the trash, so you can put it back.',
      action: 'Delete',
    );

/// Whether the person confirmed deleting the trashed label called
/// [name] for good.
///
/// Says what `PurgeLabel` does, because the core does it: the label
/// comes off every note that carried it and out of their history
/// (ADR-0018). Nothing in this shell strips it.
Future<bool> confirmPurgeLabel(BuildContext context, {required String name}) =>
    _confirm(
      context,
      title: 'Delete "$name" forever?',
      message:
          'The name is removed from every note, on every device, and from '
          'their history. This cannot be undone.',
      action: 'Delete forever',
    );

/// Dismissed without choosing reads as "no", which is what makes
/// tapping outside the dialog safe. Scrollable, because an
/// `AlertDialog` does not scroll its content by default and a large
/// text scale would cut the sentence off.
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
