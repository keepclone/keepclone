import 'package:flutter/material.dart';

/// Asks one yes-or-no question before a step that cannot be taken back,
/// and answers whether the person said yes.
///
/// [title] is the question, [message] what the step makes or removes,
/// [action] the words on the button that takes it. Cancel, the barrier
/// and the back gesture all answer `false`: a question left without an
/// answer is a no. No button takes focus, so a hardware Enter answers
/// nothing either. The content scrolls, so a large font still reaches
/// both buttons.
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
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );
  return said ?? false;
}
