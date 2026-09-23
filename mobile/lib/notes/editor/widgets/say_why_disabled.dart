import 'package:flutter/material.dart';

/// Answers a tap on a control that is greyed out.
///
/// A disabled `IconButton` swallows the pointer and says nothing, so a
/// person tapping it learns only that nothing happened. This sits over
/// the control and gives the reason.
///
/// It is excluded from semantics: the control underneath already
/// carries its name and its disabled state, and a second node over it
/// would be read twice.
class SayWhyDisabled extends StatelessWidget {
  const SayWhyDisabled({
    required this.when,
    required this.say,
    required this.child,
    super.key,
  });

  /// Whether to answer at all. False leaves the child untouched, so a
  /// control disabled for a reason nobody needs stated stays silent.
  final bool when;
  final VoidCallback say;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!when) {
      return child;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: say,
      child: IgnorePointer(child: child),
    );
  }
}

/// What a trashed note answers a tap with, and the way out of it.
void sayItCannotBeEdited(
  BuildContext context, {
  required VoidCallback restore,
}) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: const Text('Notes in Trash cannot be edited.'),
        action: SnackBarAction(label: 'Restore', onPressed: restore),
      ),
    );
}

/// What an open note says once, when a trash made elsewhere reaches
/// it, and the way back out.
void sayItWasMovedToTrash(
  BuildContext context, {
  required VoidCallback restore,
}) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: const Text('This note was moved to Trash.'),
        action: SnackBarAction(label: 'Restore', onPressed: restore),
      ),
    );
}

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
