import 'package:flutter/material.dart';

/// What the plus button offers to add to a note.
///
/// The first four are somebody else's task — attachments (`F015`) — so the
/// sheet reports the choice and the caller decides what a choice can do
/// today. [checkboxes] is the one that does something: it turns the note's
/// checkbox mode on.
enum NoteAddition {
  takePhoto('Take photo', Icons.photo_camera_outlined),
  addImage('Add image', Icons.image_outlined),
  drawing('Drawing', Icons.draw_outlined),
  recording('Recording', Icons.mic_none_outlined),
  checkboxes('Checkboxes', Icons.check_box_outlined, writes: true);

  const NoteAddition(this.label, this.icon, {this.writes = false});

  /// Shown in the sheet, and used as the title of the placeholder dialog a
  /// choice opens while its feature is unbuilt.
  final String label;

  final IconData icon;

  /// Whether choosing this changes the note.
  ///
  /// The addition's own property rather than a list the sheet keeps, exactly
  /// as `NoteAction.writes` is: the sheet's rule is "read-only disables what
  /// would write", and which entries that applies to changes as each feature
  /// lands. The four placeholders write nothing on any note.
  final bool writes;
}

/// Bottom sheet behind the bar's plus button.
///
/// Returns the chosen entry, or null when dismissed without choosing.
///
/// [readOnly] greys the entries that write, the way `showNoteActionsSheet`
/// does. [omit] leaves entries out altogether. The two answer different
/// questions and are not interchangeable: `Checkboxes` is *absent* on a note
/// that already shows them — there is nothing left to turn on — and *greyed*
/// on a note this device may not write.
Future<NoteAddition?> showAddToNoteSheet(
  BuildContext context, {
  required bool readOnly,
  Set<NoteAddition> omit = const {},
}) {
  return showModalBottomSheet<NoteAddition>(
    context: context,
    builder: (context) => _AddToNoteSheet(readOnly: readOnly, omit: omit),
  );
}

class _AddToNoteSheet extends StatelessWidget {
  const _AddToNoteSheet({required this.readOnly, required this.omit});

  final bool readOnly;
  final Set<NoteAddition> omit;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final addition in NoteAddition.values)
            if (!omit.contains(addition))
              ListTile(
                key: ValueKey(addition),
                leading: Icon(addition.icon),
                title: Text(addition.label),
                enabled: !readOnly || !addition.writes,
                onTap: () => Navigator.of(context).pop(addition),
              ),
        ],
      ),
    );
  }
}
