import 'package:flutter/material.dart';

/// What hiding a checklist that still has ticks in it asks first.
///
/// Ticks do not survive hiding, so the lines the user has been ticking off
/// are about to become ordinary text again — and the whole point of having
/// ticked them was usually to be rid of them. Google Keep asks the same
/// question at the same moment, and this is the one place in the editor where
/// a control's own name does not say what it is about to do.
///
/// Three answers, not two:
///
/// - `true` — delete the ticked lines
/// - `false` — keep their text, unticked
/// - `null` — the dialog was dismissed, and the hide is cancelled with it
///
/// Dismissing therefore changes nothing at all, which is what makes tapping
/// outside it safe: neither of the two outcomes is one to fall into.
Future<bool?> askAboutCheckedItems(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete checked items?'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
}
