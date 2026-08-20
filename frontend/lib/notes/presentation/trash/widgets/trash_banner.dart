import 'package:flutter/material.dart';

/// The rule the trash runs on, stated once at the top of the screen.
///
/// **Once, and not per note.** Keep states it here and puts no countdown on
/// any card, which is the honest shape: the rule is the same for every note
/// in the trash, and a per-note deadline would be a number nobody reads
/// changing on a screen nobody is watching.
///
/// The number is the account's window rather than a hard-coded seven days, so
/// a device that has pulled a longer one says the longer one.
class TrashBanner extends StatelessWidget {
  const TrashBanner({super.key, required this.window, required this.onDismiss});

  final Duration window;

  /// Records that this installation has read it. A device preference and not
  /// the account's: the other devices have not been told anything
  /// (`settings/domain/device_preferences_service.dart`).
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return MaterialBanner(
      content: Text('Notes in Trash are deleted after ${window.inDays} days.'),
      actions: [TextButton(onPressed: onDismiss, child: const Text('Got it'))],
    );
  }
}
