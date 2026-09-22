import 'package:flutter/material.dart';

/// What hiding the boxes asks first while something is ticked (V1).
///
/// Ticks do not survive hiding, and ticking an item off was usually the
/// point of being rid of it, so Keep asks at this moment and so does
/// this. Three answers, not two:
///
/// - `true` — delete the ticked items
/// - `false` — keep their text, unticked
/// - `null` — dismissed; the hide is cancelled and nothing changes
///
/// Dismissing is what makes a tap outside the dialog safe: neither of
/// the other two is an outcome to fall into.
Future<bool?> askAboutCheckedItems(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('Delete checked items?'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(false),
          child: const Text('Keep'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
}
