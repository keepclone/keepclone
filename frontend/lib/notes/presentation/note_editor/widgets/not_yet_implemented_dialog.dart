import 'package:flutter/material.dart';

/// Says that [feature] is part of the editor's shape but is not built.
///
/// The bottom bar deliberately offers entries whose features do not exist
/// yet, so that the shape of the editor is visible before they land. This
/// dialog is what every one of them opens: one plain answer, so a user who
/// taps two of them learns the same thing both times rather than guessing
/// whether the second one silently failed.
Future<void> showNotYetImplementedDialog(
  BuildContext context, {
  required String feature,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(feature),
      content: const Text('This is not built yet.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
