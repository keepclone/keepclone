import 'package:flutter/material.dart';

/// What a control that belongs to a later unit answers.
Future<void> sayItIsNotBuiltYet(BuildContext context, String what) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(what),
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
