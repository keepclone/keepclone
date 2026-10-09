import 'package:flutter/material.dart';

/// Asks one yes-or-no question before a step that cannot be taken back,
/// or one worth a second look, and answers whether the person said yes.
///
/// [title] is the question, [message] what the step makes or removes,
/// [action] the words on the button that takes it. Cancel, the barrier
/// and the back gesture all answer `false`: a question left without an
/// answer is a no, which is what makes tapping outside it safe. No
/// button takes focus, so a hardware Enter answers nothing either.
///
/// Both answers are flat text buttons, as Keep asks and as Material 3's
/// dialog does: every question in the app looks alike, so none reads as
/// an error. The content scrolls, because an `AlertDialog` does not by
/// default and at a large font the sentence would be cut off with
/// nothing to drag.
Future<bool> confirmStep(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  final said = await showDialog<bool>(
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
  return said ?? false;
}
