import 'package:flutter/material.dart';

/// What the plus button offers to add to a note.
///
/// Every one of these is somebody else's task — attachments (`F015`) for the
/// first two, and checkboxes (`F008`) for the last — so the sheet reports the
/// choice and the caller decides what a choice can do today.
enum NoteAddition {
  takePhoto('Take photo', Icons.photo_camera_outlined),
  addImage('Add image', Icons.image_outlined),
  drawing('Drawing', Icons.draw_outlined),
  recording('Recording', Icons.mic_none_outlined),
  checkboxes('Checkboxes', Icons.check_box_outlined);

  const NoteAddition(this.label, this.icon);

  /// Shown in the sheet, and used as the title of the placeholder dialog a
  /// choice opens while its feature is unbuilt.
  final String label;

  final IconData icon;
}

/// Bottom sheet behind the bar's plus button.
///
/// Returns the chosen entry, or null when dismissed without choosing.
Future<NoteAddition?> showAddToNoteSheet(BuildContext context) {
  return showModalBottomSheet<NoteAddition>(
    context: context,
    builder: (context) => const _AddToNoteSheet(),
  );
}

class _AddToNoteSheet extends StatelessWidget {
  const _AddToNoteSheet();

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final addition in NoteAddition.values)
            ListTile(
              key: ValueKey(addition),
              leading: Icon(addition.icon),
              title: Text(addition.label),
              onTap: () => Navigator.of(context).pop(addition),
            ),
        ],
      ),
    );
  }
}
