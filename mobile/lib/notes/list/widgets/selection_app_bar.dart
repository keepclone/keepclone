import 'package:flutter/material.dart';

/// What the overflow offers: the actions that take the notes out of the
/// view, which is why none is a button beside the ones that leave them
/// there. In a label's view archiving does not take a note out of it;
/// the actions stay where they are in every view all the same.
enum _SelectionAction { archive, unarchive, delete }

/// The app bar the list wears while notes are selected.
///
/// It replaces the list's own bar rather than sitting under it, because
/// every control on it acts on the selection. Close, the count, then
/// pin, colour and label, then the overflow — the frontend's order and
/// Keep's.
///
/// **Facts and callbacks, no notifier and no core.** The bar is a
/// function of the selection and says nothing about how notes are
/// written, so a widget test builds it directly and
/// `notes_list_screen.dart` is what wires it.
class SelectionAppBar extends StatelessWidget implements PreferredSizeWidget {
  const SelectionAppBar({
    super.key,
    required this.count,
    required this.allPinned,
    required this.onClose,
    required this.onPin,
    required this.onColour,
    required this.onLabel,
    required this.onArchive,
    required this.onUnarchive,
    required this.onDelete,
  });

  /// How many notes are selected, which is the bar's title.
  final int count;

  /// Whether every selected note is already pinned, which is the whole
  /// of what turns pin into unpin: the action sets a value over the
  /// selection rather than toggling each note in it.
  final bool allPinned;

  final VoidCallback onClose;
  final VoidCallback onPin;
  final VoidCallback onColour;

  /// Null when the label sheet cannot be offered, and then there is no
  /// label control at all rather than one that does nothing.
  final VoidCallback? onLabel;

  /// Archives the selected live notes; null, and not offered, when the
  /// selection holds none — in the archive, or in a label's view over
  /// archived notes only.
  final VoidCallback? onArchive;

  /// Takes the selected archived notes out of the archive; null, and not
  /// offered, when the selection holds none. Pin stays offered beside it:
  /// a pinned note stays archived.
  final VoidCallback? onUnarchive;

  final VoidCallback onDelete;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final notes = count == 1 ? 'note' : 'notes';
    final pin = allPinned ? 'Unpin' : 'Pin';
    final label = onLabel;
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
          tooltip: pin,
          icon: Icon(
            allPinned ? Icons.push_pin : Icons.push_pin_outlined,
            semanticLabel: pin,
          ),
          onPressed: onPin,
        ),
        IconButton(
          tooltip: 'Colour',
          icon: const Icon(Icons.palette_outlined, semanticLabel: 'Colour'),
          onPressed: onColour,
        ),
        if (label != null)
          IconButton(
            tooltip: 'Label',
            icon: const Icon(Icons.label_outline, semanticLabel: 'Label'),
            onPressed: label,
          ),
        _Overflow(
          onArchive: onArchive,
          onUnarchive: onUnarchive,
          onDelete: onDelete,
        ),
      ],
    );
  }
}

/// A menu rather than a sheet: an app bar's overflow is a menu
/// everywhere else in Material.
class _Overflow extends StatelessWidget {
  const _Overflow({
    required this.onArchive,
    required this.onUnarchive,
    required this.onDelete,
  });

  final VoidCallback? onArchive;
  final VoidCallback? onUnarchive;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final archive = onArchive;
    final unarchive = onUnarchive;
    return PopupMenuButton<_SelectionAction>(
      tooltip: 'More options',
      // The glyph `PopupMenuButton` would have built for itself, stated
      // here so that it can carry a name.
      icon: Icon(Icons.adaptive.more, semanticLabel: 'More options'),
      onSelected: (action) => switch (action) {
        _SelectionAction.archive => archive?.call(),
        _SelectionAction.unarchive => unarchive?.call(),
        _SelectionAction.delete => onDelete(),
      },
      itemBuilder: (context) => [
        if (archive != null)
          const PopupMenuItem(
            value: _SelectionAction.archive,
            child: ListTile(
              leading: Icon(Icons.archive_outlined),
              title: Text('Archive'),
            ),
          ),
        if (unarchive != null)
          const PopupMenuItem(
            value: _SelectionAction.unarchive,
            child: ListTile(
              leading: Icon(Icons.unarchive_outlined),
              title: Text('Unarchive'),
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
    );
  }
}
