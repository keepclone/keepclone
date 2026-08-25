import 'package:flutter/material.dart';

/// What the overflow menu offers, which is everything that is not a button.
///
/// Archive and delete and nothing else: both take the notes out of the list,
/// which is why neither is a button beside the three that leave them there.
enum _SelectionAction { archive, delete }

/// The app bar the notes list wears while notes are selected.
///
/// It replaces the search bar rather than sitting under it, because every
/// control on it acts on the selection and a search field over a selection
/// offers two subjects at once. Close, the count, then pin, colour and
/// label, then the overflow.
///
/// **Facts and callbacks, no cubit.** The bar is a function of the selection
/// and says nothing about how the notes are written, so a widget test builds
/// it directly (`notes_list_screen.dart` is what wires it to the state).
class SelectionAppBar extends StatelessWidget implements PreferredSizeWidget {
  const SelectionAppBar({
    super.key,
    required this.count,
    required this.allPinned,
    required this.archived,
    required this.onClose,
    required this.onPin,
    required this.onColour,
    required this.onLabel,
    required this.onArchive,
    required this.onDelete,
  });

  /// How many notes are selected, which is the bar's title.
  final int count;

  /// Whether every selected note is already pinned, which is the whole of
  /// what turns the pin control into an unpin: the action sets a value over
  /// the selection rather than toggling each note in it.
  final bool allPinned;

  /// Whether the list behind the bar is the archive, which is what makes the
  /// overflow's first entry Unarchive. One control reading the view it is
  /// in, rather than a second entry that is wrong in one of them.
  final bool archived;

  final VoidCallback onClose;
  final VoidCallback onPin;
  final VoidCallback onColour;
  final VoidCallback onLabel;
  final VoidCallback onArchive;
  final VoidCallback onDelete;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final notes = count == 1 ? 'note' : 'notes';
    return AppBar(
      leading: IconButton(
        tooltip: 'Cancel selection',
        icon: const Icon(Icons.close, semanticLabel: 'Cancel selection'),
        onPressed: onClose,
      ),
      // The number alone, as Keep has it, and the sentence for anyone who
      // cannot see that it is a count of selected notes.
      title: Text('$count', semanticsLabel: '$count $notes selected'),
      actions: [
        IconButton(
          tooltip: allPinned ? 'Unpin' : 'Pin',
          icon: Icon(
            allPinned ? Icons.push_pin : Icons.push_pin_outlined,
            semanticLabel: allPinned ? 'Unpin' : 'Pin',
          ),
          onPressed: onPin,
        ),
        IconButton(
          tooltip: 'Colour',
          icon: const Icon(Icons.palette_outlined, semanticLabel: 'Colour'),
          onPressed: onColour,
        ),
        IconButton(
          tooltip: 'Label',
          icon: const Icon(Icons.label_outline, semanticLabel: 'Label'),
          onPressed: onLabel,
        ),
        // A menu rather than the editor's bottom sheet: an app bar's
        // overflow is a menu everywhere else in Material, and the sheet is a
        // bottom-bar idiom.
        PopupMenuButton<_SelectionAction>(
          tooltip: 'More options',
          // The glyph `PopupMenuButton` would have built for itself, stated
          // here so that it can carry a name.
          icon: Icon(Icons.adaptive.more, semanticLabel: 'More options'),
          onSelected: (action) => switch (action) {
            _SelectionAction.archive => onArchive(),
            _SelectionAction.delete => onDelete(),
          },
          itemBuilder: (context) => [
            PopupMenuItem(
              value: _SelectionAction.archive,
              child: ListTile(
                leading: Icon(
                  archived ? Icons.unarchive_outlined : Icons.archive_outlined,
                ),
                title: Text(archived ? 'Unarchive' : 'Archive'),
              ),
            ),
            const PopupMenuItem(
              value: _SelectionAction.delete,
              child: ListTile(
                leading: Icon(Icons.delete_outline),
                title: Text('Delete'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
